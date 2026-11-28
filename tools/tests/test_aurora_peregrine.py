"""The PEREGRINE bake (cart 169, `aurora_bake.py --bird peregrine`): the lab's stooping falcon, the name, and the
files no bird may change.

Needs numpy + pillow (the baker imports them): the gate runs it with test_aurora_bake through uv.
"""
import sys
import tempfile
import unittest
from pathlib import Path

try:
    import numpy  # noqa: F401
except ImportError as e:  # the bake gate line installs it; discovery without it must not turn red
    raise unittest.SkipTest(f"tools/tests/test_aurora_peregrine.py skipped: {e} (run it through uv, see the gate line)") from e

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "boot"))
import aurora_bake as bake  # noqa: E402
import aurora_common as common  # noqa: E402
import aurora_set as aset  # noqa: E402
import aurora_word as word  # noqa: E402
from aurora_falcon import pose, projected  # noqa: E402

SETTINGS = ROOT / "tools/boot/aurora_settings.json"


def settings(bird):
    return dict(common.load_settings(SETTINGS), edge=bake.EDGE, bird=bird)


def span(bird, t):
    p = settings(bird)
    v = projected(t, p, common.beats(p))
    return float(v[:, 0].max() - v[:, 0].min())


class PeregrineTest(unittest.TestCase):
    def setUp(self):
        common.set_screen(*common.FULL)

    def tearDown(self):
        common.set_screen(320, 200)

    def test_the_peregrine_stoops_from_far_and_flares_inside_the_raster(self):
        b = common.beats(settings("PEREGRINE"))
        self.assertLess(span("PEREGRINE", 0.0), 0.25 * span("KESTREL", 0.0))  # far away, wings tucked
        self.assertGreater(span("PEREGRINE", b.e1), span("PEREGRINE", b.m0) * 5)  # dived in and flared open
        for i in range(int(b.total * common.FPS) + 1):
            v = projected(i / common.FPS, settings("PEREGRINE"), b)
            self.assertTrue((v[:, 0] >= 0).all() and (v[:, 0] < common.W).all() and (v[:, 1] >= 0).all() and (v[:, 1] < common.H).all(), i)

    def test_the_wings_are_open_once_the_dive_ends(self):
        p = settings("PEREGRINE")
        b = common.beats(p)
        self.assertEqual(pose(b.m1 + 0.4, p, b)["dist"], 9 - 6.4)  # the lab's dive path, at its end

    def test_each_bird_has_its_name_and_an_unknown_one_is_refused(self):
        self.assertEqual(word.BIRD_NAMES, {"KESTREL": "Kestrel", "PEREGRINE": "Peregrine"})
        with self.assertRaises(SystemExit):
            bake.main(["--bird", "merlin"])

    def test_the_shared_files_are_kept_only_when_identical(self):
        files = {n: n.encode() for n in aset.SHARED} | {"overlay.bin": b"bird", "word.bin": b"name"}
        with tempfile.TemporaryDirectory() as d:
            for n in aset.SHARED:
                Path(d, n).write_bytes(n.encode())
            self.assertEqual(aset.keep_shared(files, d), {"overlay.bin": b"bird", "word.bin": b"name"})
            Path(d, "sky.zx0").write_bytes(b"another sky")
            with self.assertRaises(aset.SharedMismatch):
                aset.keep_shared(files, d)


if __name__ == "__main__":
    unittest.main()
