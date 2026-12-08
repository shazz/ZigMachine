"""S99wifi's hub-port power cycle (overlay/etc/init.d/kwifi_port, roadmap R80 follow-up) against tests/s99wifi_fake.py.

7 Dec: after a SOFT reboot the BCM43143 never comes back (wlan0 absent); only a power cut fixes it. The hub
port's sysfs `disable` file is that cut (proven by hand on the board). The keyboard on the same hub is never touched.
"""

import shutil
from pathlib import Path

import pytest

from tests.s99wifi_fake import add_hub_port, calls, make_fake, run, syslog, uptime


@pytest.fixture
def fake(tmp_path: Path) -> Path:
    (tmp_path / "power_save").write_text("Power save: off\n")
    root = make_fake(tmp_path)
    (root / "dongle_port").write_text(str(add_hub_port(root, "1-1.1")))
    (root / "kbd_port").write_text(str(add_hub_port(root, "1-1.2", "untouched\n")))
    return root


def dongle_port(fake: Path) -> Path:
    return Path((fake / "dongle_port").read_text())


def kbd_port(fake: Path) -> Path:
    return Path((fake / "kbd_port").read_text())


def lose_wlan0(fake: Path) -> None:
    shutil.rmtree(fake / "sys/class/net/wlan0", ignore_errors=True)


def test_start_with_the_dongle_on_the_bus_but_no_wlan0_cycles_its_port_and_joins(fake: Path) -> None:
    lose_wlan0(fake)
    (fake / "port_brings_wlan0").write_text("")
    r = run(fake, "start")
    assert r.returncode == 0, r.stderr
    assert (fake / "port_was_off").exists()  # the port read 1 while the stub slept
    assert dongle_port(fake).read_text().strip() == "0"  # and was enabled again
    assert kbd_port(fake).read_text() == "untouched\n"
    log = syslog(fake)
    assert "port cycle: USB 1-1.1 (0a5c:bd1e), power off 4 s" in log
    assert "port cycle: wlan0 back, joining" in log
    assert any(c.startswith("wpa_supplicant") for c in calls(fake))


def test_start_with_no_broadcom_device_on_the_bus_touches_no_port_and_says_so(fake: Path) -> None:
    lose_wlan0(fake)
    shutil.rmtree(fake / "sys/bus/usb/devices/1-1.1")
    run(fake, "start")
    assert dongle_port(fake).read_text() == "0\n"
    assert kbd_port(fake).read_text() == "untouched\n"
    assert not (fake / "port_was_off").exists()
    assert "no Broadcom device on the USB bus at start" in syslog(fake)


def test_the_watchdog_cycles_the_port_before_any_reprobe(fake: Path) -> None:
    lose_wlan0(fake)
    (fake / "port_brings_wlan0").write_text("")
    run(fake, "tick")
    log = syslog(fake)
    assert "port cycle: wlan0 back, joining" in log
    assert "re-probe" not in log and "USB rebind" not in log
    assert not any(c.startswith("rmmod") for c in calls(fake))
    assert kbd_port(fake).read_text() == "untouched\n"


def test_a_port_that_refuses_to_power_off_falls_through_to_the_reprobe(fake: Path) -> None:
    lose_wlan0(fake)
    dongle_port(fake).unlink()
    dongle_port(fake).mkdir()  # a write to a directory fails, as a sysfs file that refuses would
    (fake / "insmod_brings_wlan0").write_text("")
    run(fake, "tick")
    log = syslog(fake)
    assert "did not take 1, the port is left as it was" in log
    assert "re-probe: no wlan0" in log
    assert not (fake / "port_was_off").exists()


def test_a_cycle_that_does_not_bring_wlan0_back_escalates_as_before(fake: Path) -> None:
    lose_wlan0(fake)
    (fake / "rebind_brings_wlan0").write_text("")
    run(fake, "tick")
    log = syslog(fake)
    assert log.index("port cycle: still no wlan0") < log.index("re-probe: no wlan0")
    assert "USB rebind 1/3: still no wlan0 after a re-probe" in log
    assert dongle_port(fake).read_text().strip() == "0"  # never left powered off


def test_port_cycles_are_rate_limited_and_counted_until_the_gateway_answers(fake: Path) -> None:
    lose_wlan0(fake)
    run(fake, "tick")
    run(fake, "tick")  # same uptime: inside PORT_GAP
    assert syslog(fake).count("port cycle: USB 1-1.1") == 1
    uptime(fake, 1400)
    run(fake, "tick")
    assert syslog(fake).count("port cycle: USB 1-1.1") == 2
    assert (fake / "run/portcycles").read_text().strip() == "2"


def test_a_device_with_no_port_power_control_is_logged_and_left_to_the_old_remedies(fake: Path) -> None:
    lose_wlan0(fake)
    shutil.rmtree(dongle_port(fake).parent)
    (fake / "insmod_brings_wlan0").write_text("")
    run(fake, "tick")
    assert "no port power control" in syslog(fake)
    assert "re-probe: no wlan0" in syslog(fake)


def test_a_nested_hub_port_is_found_from_the_device_name(fake: Path) -> None:
    # 1-1.3.2 hangs on port 2 of the hub 1-1.3 (interface 1-1.3:1.0, port dir 1-1.3-port2)
    shutil.rmtree(fake / "sys/bus/usb/devices/1-1.1")
    lose_wlan0(fake)
    dev = fake / "sys/bus/usb/devices/1-1.3.2"
    dev.mkdir()
    (dev / "idVendor").write_text("0a5c\n")
    (dev / "idProduct").write_text("bd1e\n")
    nested = add_hub_port(fake, "1-1.3.2")
    (fake / "port_brings_wlan0").write_text("")
    run(fake, "tick")
    assert (fake / "port_was_off").exists()
    assert nested.read_text().strip() == "0"
    assert "port cycle: wlan0 back" in syslog(fake)
