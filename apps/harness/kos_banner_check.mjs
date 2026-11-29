// KOS's POST banner (rom/kos/banner.zig, Matt 29 Nov): "KOS 1.0 - SYS 1.30" in the browser, plus the
// clock on the board ("KOS 1.0 SYS 1.30 111.1 MHZ"). The board firmware passes the clock it measured
// in bits 16-31 of kosPostStart's argument (fpga/cycles/bkos.c), so scene_hash.mjs --post-frames
// carries the same word here:
//   - with no clock (the browser's 180) and with 111.1 MHz (180 | 1111 << 16) the POST lasts exactly
//     180 frames: the clock's bits are not frames (the desktop's frames after it are the same)
//   - the two POSTs differ (the clock is drawn), and each equals apps/harness/kos_banner_pin.json
//     (re-bless a deliberate change: --bless; a table bump moves both)
//   node apps/harness/kos_banner_check.mjs [--bless] [--break bits]
// --break bits: a host that puts the clock in bits 8-15 (180 + 1111 * 256) must fail the POST length.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";

const PIN = "apps/harness/kos_banner_pin.json";
const BREAK = process.argv.includes("--break");
const POST = 180;
const CLOCK = 1111;
const FRAMES = 200;

function run(arg) {
    const out = execFileSync("node", ["apps/harness/scene_hash.mjs", "site/carts/demo-gem.wasm", String(FRAMES), "1", "--kos", "none", "--post-frames", String(arg)], { maxBuffer: 1 << 26 });
    return JSON.parse(out).samples.map((s) => s.hash.slice(0, 16));
}

let bad = 0;
const ok = (cond, what) => { if (!cond) bad++; console.log(`  ${cond ? "ok  " : "FAIL"} ${what}`); };
const plain = run(POST);
const clocked = run(BREAK ? POST + CLOCK * 256 : POST + (CLOCK << 16));

// The POST is over when the frames stop being the POST's: the desktop's frames after it are equal.
const firstSame = plain.findIndex((h, i) => i > 0 && h === clocked[i]);
console.log("kos_banner_check:");
ok(plain.slice(1, POST - 1).every((h, i) => h !== clocked[i + 1]), `the clock is drawn: frames 1..${POST - 2} differ`);
ok(firstSame >= POST - 1 && firstSame <= POST + 2 && plain.slice(POST + 2).join() === clocked.slice(POST + 2).join(),
    `the POST lasts ${POST} frames with the clock too (first equal frame ${firstSame}), the desktop after it the same`);
const pins = { plain: [plain[10], plain[POST - 10]], clocked: [clocked[10], clocked[POST - 10]] };
if (process.argv.includes("--bless") && !BREAK) {
    writeFileSync(PIN, JSON.stringify(pins, null, 1) + "\n");
    console.log(`kos_banner_check: blessed ${PIN}`);
} else {
    const want = JSON.parse(readFileSync(PIN, "utf8"));
    ok(pins.plain.join() === want.plain.join(), "no clock: the POST = the pin (KOS 1.0 - SYS 1.30)");
    ok(pins.clocked.join() === want.clocked.join(), "111.1 MHz: the POST = the pin (KOS 1.0 SYS 1.30 111.1 MHZ)");
}
if (BREAK) {
    console.log(bad ? `kos_banner_check --break bits: caught (${bad} checks failed)` : "kos_banner_check --break bits: NOT caught");
    process.exit(bad ? 0 : 1);
}
console.log(bad ? "kos_banner_check: FAIL" : "kos_banner_check: all pass");
process.exit(bad ? 1 : 0);
