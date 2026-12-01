// PLANES LAB (cart 170, R100): the cart sets up exactly the planes a configuration asks for, through
// the same exports the hosts call (key, setShadeMode, input). Every plane's raw output is hashed (scene_hash's
// default, NOT --composite: a true-colour plane has no colour key and would hide the planes under it).
//   - the hosts' three key paths: key 4, digit 4 (setShadeMode 3) and Right x3 (input) = 4 planes
//   - STATIC (HUD on and off): every frame after the first identical: no plane store a frame
//   - FULL and BAND: every sampled frame differs (the pattern's 64-line period is never a multiple
//     of the sampling); 0 planes, 1 plane and 4 planes of four kinds differ from one another
//   - the raster (HUD off: it names the mechanism): the COPPER list and the CPU HBL handler draw the same frames, on a normal and on an
//     overscan plane 0 (both real per-line writes of one table), and the bar moves
//   - a configuration over the 1 MiB VRAM pool (three TC FULL planes + an overscan one) is refused:
//     no trap, the planes the same as without the refused key
//   - the blend modes (HW 1.22.0, keys e t y j, k the true-colour key): hashed COMPOSITED
//     (composite_hash.mjs, the machine's own mixer), since a mode moves the picture and no plane's
//     pixels: ADD, SUB and MUL on an 8-bit plane and ADD on a true-colour one each differ from ALPHA
//     and from one another, the planes' own frames do not move; the key does move them (alpha 0)
//   - the PRESETS (F1-F4 = key:0xE001..0xE004, l the next one): ADD GLOW, SUB SHADOW, MUL TINT, TC KEY, hashed
//     composited and STATIC; four different pictures; each differs from itself with its effect plane cycled
//     back to ALPHA (t presses, k for the key: the effect is what the blend mode does); l = F1, l l = F2;
//     a blend key keeps the picture (planes' pixels unmoved), a layout key (u) drops it
//   - each configuration's frames equal apps/harness/planes_lab_pin.json (re-bless a deliberate
//     change with --bless)
//   node apps/harness/planes_lab_check.mjs [--bless] [--break static|raster]
// --break static: a STATIC plane redrawn every frame (key "), must fail the STATIC checks; --break
// raster: the HBL handler reads the next line's colour (key '), must fail COPPER = HBL.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";

const CART = "site/carts/demo-planes_lab.wasm";
const PIN = "apps/harness/planes_lab_pin.json";
const bi = process.argv.indexOf("--break");
const BREAK = bi > 0 ? process.argv[bi + 1] : null;
const BLESS = process.argv.includes("--bless");
const FRAMES = 45;

// Keys pressed before frame 2, in order (one frame apart, so each change is built before the next).
function run(keys, frames = FRAMES) {
    // the --break switch at frame 1, so the keys land on the same frames as in the real run
    const pre = BREAK === "static" ? ["--call", "1:key:34"] : BREAK === "raster" ? ["--call", "1:key:39"] : [];
    // a one-character string is key(its code); "export:arg" calls that export (setShadeMode, input)
    const call = (k) => (k.length === 1 ? `key:${k.charCodeAt(0)}` : k);
    const calls = [...pre, ...keys.flatMap((k, i) => ["--call", `${i + 2}:${call(k)}`])];
    const out = execFileSync("node", ["apps/harness/scene_hash.mjs", CART, String(frames), "1", ...calls], { maxBuffer: 1 << 26 });
    return JSON.parse(out).samples.map((s) => s.hash.slice(0, 16));
}

// The same, hashed composited (the picture the viewer sees: blend modes move only that).
function runc(keys, frames = FRAMES) {
    const call = (k) => (k.length === 1 ? `key:${k.charCodeAt(0)}` : k);
    const calls = keys.flatMap((k, i) => ["--call", `${i + 2}:${call(k)}`]);
    const out = execFileSync("node", ["apps/harness/composite_hash.mjs", CART, String(frames), "1", ...calls], { maxBuffer: 1 << 26 });
    return JSON.parse(out).samples.map((s) => s.hash.slice(0, 16));
}

let bad = 0;
const ok = (cond, what) => { if (!cond) bad++; console.log(`  ${cond ? "ok  " : "FAIL"} ${what}`); };
const tail = (h, from = 20) => h.slice(from);
const allSame = (h) => new Set(tail(h)).size === 1;
const allDiffer = (h) => new Set(tail(h)).size === tail(h).length;

const KINDS4 = ["4", "i", "o", "o", "p", "p", "p"]; // 4 planes: NORM, OVER, TC, TCF
const runs = {
    static: run([]),
    static_nohud: run(["h"]),
    full: run(["d"]),
    band: run(["d", "d"]),
    none: run(["0"]),
    four_plain: run(["4"]),
    four_digit: run(["setShadeMode:3"]), // the hosts' digit 4 (mode = digit - 1)
    four_arrows: run(["input:3", "input:3", "input:3"]), // Right x3 on the PLANES field: 1 -> 4
    four: run(KINDS4),
    four_full: run([...KINDS4, "d"]),
    copper: run(["h", "r"]),
    hbl: run(["h", "r", "r"]),
    copper_over: run(["h", "u", "r"]),
    hbl_over: run(["h", "u", "r", "r"]),
    refused: run(["h", "3", "u", "u", "u", "i", "i", "i", "o", "o", "o", "4", "p"]),
    refused_ref: run(["h", "3", "u", "u", "u", "i", "i", "i", "o", "o", "o", "4"]),
};
const B4 = [...KINDS4, "h"]; // four planes of four kinds, HUD off
const B2 = ["2", "i", "h"]; // NORM under OVER (the top plane: what it blends shows), HUD off
const blends = {
    c_alpha: runc(B2),
    c_add: runc([...B2, "t"]), // plane 1 (OVER) ADD
    c_sub: runc([...B2, "t", "t"]),
    c_mul: runc([...B2, "t", "t", "t"]),
    c_tc_add: runc([...B4, "j"]), // plane 3 (TCF) ADD over the three below
    c_key: runc([...B4, "k"]),
};
const F1 = "key:57345", F2 = "key:57346", F3 = "key:57347", F4 = "key:57348"; // the hosts' F1..F4 (0xE001..)
const presets = {
    p_glow: runc([F1]), p_shadow: runc([F2]), p_mul: runc([F3]), p_tckey: runc([F4]),
    p_glow_alpha: runc([F1, "t", "t", "t"]), // ADD -> SUB -> MUL -> ALPHA on plane 1
    p_shadow_alpha: runc([F2, "t", "t"]), p_mul_alpha: runc([F3, "t"]), p_tckey_nokey: runc([F4, "k"]),
};
const planesSub = run([...B2, "t", "t"]), planesAlpha = run(B2), planesKey = run([...B4, "k"]), planes4 = run(B4);

console.log("planes_lab_check:");
ok(allSame(runs.static), "STATIC, HUD on: every frame identical");
ok(allSame(runs.static_nohud), "STATIC, HUD off: every frame identical");
ok(allSame(runs.four), "STATIC, four planes of four kinds: every frame identical");
ok(allDiffer(runs.full), "FULL: every frame differs");
ok(allDiffer(runs.four_full), "FULL, four planes of four kinds: every frame differs");
ok(allDiffer(runs.band), "BAND 16: every frame differs");
ok(new Set([runs.none[30], runs.static[30], runs.four[30]]).size === 3, "0, 1 and 4 planes differ");
ok(runs.static[30] !== runs.static_nohud[30], "the HUD shows");
ok(runs.four_digit[30] === runs.four_plain[30] && runs.four_plain[30] !== runs.static[30], "digit 4 (setShadeMode 3) = key 4: four planes");
ok(runs.four_arrows[30] === runs.four_plain[30], "Right x3 on the PLANES field (input) = key 4");
ok(allDiffer(runs.copper), "COPPER raster: the bar moves");
ok(runs.copper.join() === runs.hbl.join(), "COPPER list = CPU HBL handler, a normal plane 0, every frame");
ok(runs.copper_over.join() === runs.hbl_over.join(), "COPPER list = CPU HBL handler, an overscan plane 0, every frame");
ok(runs.copper[30] !== runs.copper_over[30], "the overscan raster differs from the window's");
ok(runs.refused.join() === runs.refused_ref.join(), "three TC FULL + an overscan refused (no trap, the planes unchanged)");

const cb = Object.values(blends).map((h) => h[30]);
ok(new Set(cb).size === cb.length, "ALPHA, ADD, SUB, MUL, a TC plane's ADD and the key: six different pictures");
ok(planesSub.join() === planesAlpha.join(), "a blend mode moves no plane's pixels (only the picture)");
ok(planesKey[30] !== planes4[30], "the true-colour key does (its pixels go transparent)");
ok(allSame(blends.c_mul), "STATIC under MUL: every picture identical");

const pv = (h) => h[30];
ok(new Set(["p_glow", "p_shadow", "p_mul", "p_tckey"].map((k) => pv(presets[k]))).size === 4, "ADD GLOW, SUB SHADOW, MUL TINT and TC KEY: four different pictures");
for (const [k, alpha] of [["p_glow", "p_glow_alpha"], ["p_shadow", "p_shadow_alpha"], ["p_mul", "p_mul_alpha"], ["p_tckey", "p_tckey_nokey"]]) {
    ok(pv(presets[k]) !== pv(presets[alpha]), `${k}: differs from itself with the effect off (ALPHA / no key)`);
    ok(allSame(presets[k]), `${k}: STATIC, every picture identical`);
}
ok(pv(runc(["l"])) === pv(presets.p_glow) && pv(runc(["l", "l"])) === pv(presets.p_shadow), "l walks the presets: F1, then F2");
ok(pv(runc(["setShadeMode:0", F2])) === pv(presets.p_shadow), "a preset key from another configuration builds the same picture");
const presetPlanes = run([F1, "h"]), presetBlend = run([F1, "t"]), presetLayout = run([F1, "u"]);
ok(presetBlend[30] === run([F1])[30], "a blend key keeps the preset's picture (the planes' pixels do not move)");
ok(presetLayout[30] !== run([F1])[30] && presetPlanes[30] !== run([F1])[30], "a layout key (u kind, h HUD) drops the picture for the stripes");

const pins = Object.fromEntries(Object.entries({ ...runs, ...blends, ...presets }).map(([k, h]) => [k, [h[10], h[30], h[44]]]));
if (BLESS && !BREAK) {
    writeFileSync(PIN, JSON.stringify(pins, null, 1) + "\n");
    console.log(`planes_lab_check: blessed ${PIN}`);
} else {
    const want = JSON.parse(readFileSync(PIN, "utf8"));
    for (const k of Object.keys(pins)) ok(want[k] && pins[k].join() === want[k].join(), `${k}: frames 10, 30, 44 = the pin`);
}
if (BREAK) {
    console.log(bad ? `planes_lab_check --break ${BREAK}: caught (${bad} checks failed)` : `planes_lab_check --break ${BREAK}: NOT caught`);
    process.exit(bad ? 0 : 1);
}
console.log(bad ? "planes_lab_check: FAIL" : "planes_lab_check: all pass");
process.exit(bad ? 1 : 0);
