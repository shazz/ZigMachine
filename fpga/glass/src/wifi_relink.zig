// FORCE RECONNECT (the Wi-Fi page, wifi_job.zig's .reconnect): scan until one scan succeeds, then
// join the card's network again, and say how it went.
//
// Why (R95, PEREGRINE 28-29 Nov): a join can complete with BSSID 00:00:00:00:00:00 when
// wpa_supplicant's own scans fail (CTRL-EVENT-SCAN-FAILED ret=-52); cfg80211 then says "Not
// connected." while DHCP and traffic work, so the OSD shows no Wi-Fi. One `iw dev wlan0 scan` that
// SUCCEEDS (it fills cfg80211's BSS table), then the join, fixed it every time (Matt, by hand from
// the OSD's scan). S99wifi's watchdog does the same in its link check (kwifi_link: scan_ok, 5 tries
// 2 s apart, then join); this is the same steps on demand.
//
// It is the card's network, so it runs on S99wifi's files (run_dir/wpa.conf, wpa.log), not the OSD
// join's. While it owns the link it keeps osd.log fresh, the watchdog's "an OSD join under way"
// rule (S99wifi tick: osd.log newer than its last look skips the tick), and removes osd.log at the
// end: the network is the card's again, the watchdog's to keep up. No scan succeeding: nothing was
// stopped, the link is left as it was (a join without a scan is what gave the empty BSSID).
const std = @import("std");
const job = @import("wifi_job.zig");
const jn = @import("wifi_join.zig");

const Ctx = job.Context;
pub const SCAN_TRIES = 5; // kwifi_link's SCAN_TRIES
pub const SCAN_GAP_MS = 2000; // ... and its sleep 2

pub fn reconnect(c: *Ctx, res: *job.Result) void {
    defer jn.deleteRun(c, "osd.log"); // the watchdog's again (and no OSD join's network any more)
    jn.busyMark(c);
    if (!jn.writeSaved(c)) {
        res.fail = .no_saved;
        return;
    }
    _ = c.run(.up);
    if (!scanOk(c)) {
        res.fail = .scan_failed;
        return;
    }
    res.fail = rejoin(c);
}

/// True once a scan succeeds, false after SCAN_TRIES failures, SCAN_GAP_MS apart.
fn scanOk(c: *Ctx) bool {
    for (0..SCAN_TRIES) |i| {
        if (i != 0) c.env.nap(SCAN_GAP_MS);
        jn.busyMark(c);
        if (c.run(.scan).ok) return true;
    }
    return false;
}

/// S99wifi's join on its own files: stop whichever supplicant runs, start one on wpa.conf, wait for
/// its log, then DHCP in the foreground (the result shows the address).
fn rejoin(c: *Ctx) job.Fail {
    jn.deleteRun(c, "wpa.log"); // a fresh log: the outcome read is this join's
    _ = c.run(.stop);
    c.env.nap(500); // let it let go of the interface
    _ = c.run(.up);
    if (!c.runWith(.start, "wpa.conf", "wpa.log").ok) {
        c.env.nap(1000);
        if (!c.runWith(.start, "wpa.conf", "wpa.log").ok) return .supplicant;
    }
    const how = jn.wait(c, "wpa.log", true);
    if (how != .none) return how;
    jn.busyMark(c);
    if (!c.run(.dhcp).ok) return .no_address;
    return .none;
}
