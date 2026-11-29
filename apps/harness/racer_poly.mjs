// RACER through CHISEL POLY (HW 1.21.0, capability bit 8 chisel_poly; R85 phase B, PEREGRINE's CHISEL S2).
// Key / sends the kept polygons to CHISEL as POLY records, which the blitter scan-converts with the
// emitter's own walk (machine/blitter_poly.zig = apps/zig/scenes/racer/poly.zig). Checks:
//   1. on the oval and the stress city at the eight fixed poses (R = 5), the 3D view through POLY = the CPU
//      fill byte for byte, and = racer_headless.mjs's pins;
//   2. POLY really ran: the frame's last CHISEL op is POLY (8) with the key on, AFFINE (6) with it off;
//   3. a race frame with the 8 cars, their shadows and the smoke (records fired before each shadow's sync):
//      POLY = the CPU fill byte for byte;
//   4. capabilities off (hwSetCaps(0)): key / falls back to AFFINE (op 6) and the view is unchanged.
//   node apps/harness/racer_poly.mjs [--break poly]
// --break: the cart writes each record with its last vertex dropped (polysink.break_short, key ?): the views
// must differ from the CPU fill and the pins, and that must be caught.
import { createHash } from "node:crypto";
import { diskHook } from "./racer_disk.mjs";
import { bootObj, key } from "./obj_machine.mjs";

const BREAK = process.argv.includes("--break");
const W = 320, H = 200, Y0 = 12, Y1 = 188, REG_FB_BASE = 0x44, OFF_PAL = 0x0100, OFF_BLIT = 0x80;
const PINS = {
    oval: ["73b40e652b6f1152", "7469c1026ea9488d", "b90e4efe830312ec", "99eba9b50593537e", "4cb27eb8f026df6b", "ff3abcf5332ec1fd", "1d62c33d4492024e", "171b995ea576f9ad"],
    city: ["292d027ec9a7401c", "c2a7377e26b7b730", "3f543653cd05ac55", "8173d090b8f801f4", "6a0151e50c7a850f", "054f9eac43845961", "1164588c62f89828", "25da3355919bf37c"],
};
const errors = [];
const fail = (m) => errors.push(m);

async function boot(caps) {
    const log = [];
    const S = await bootObj("site/carts/demo-racer.wasm", (l) => log.push(l), diskHook());
    if (caps !== undefined) S.machine.hwSetCaps(caps);
    key(S, "5"); // racer_headless.mjs's pins are at R = 5
    const view = () => {
        const vb = S.machine.hwVideoBase(), dv = new DataView(S.memory.buffer, vb, OFF_PAL);
        const p = [0, 1].find((k) => S.demo.isPlaneEnabled(k)) ?? 0;
        return new Uint8Array(S.memory.buffer, vb + dv.getUint32(REG_FB_BASE + 4 * p, true), W * H).slice();
    };
    const lastOp = () => new Uint8Array(S.memory.buffer, S.machine.hwVideoBase() + OFF_BLIT, 1)[0];
    const run = (n) => { for (let i = 0; i < n; i++) S.frame(); };
    /** The fill path the cart reports (racer,csv: "cpu", "affine" or "poly"), after a 32-frame window. */
    const fill = () => { run(34); const l = log.filter((x) => x.startsWith("racer,csv,")).pop(); return l ? l.split(",")[5] : null; };
    return { S, view, lastOp, run, fill };
}
const rows = (px) => px.subarray(Y0 * W, Y1 * W);
const hash = (px) => createHash("sha256").update(rows(px)).digest("hex").slice(0, 16);
const diff = (a, b) => rows(a).reduce((n, v, i) => n + (v !== b[Y0 * W + i] ? 1 : 0), 0);

/** The view at pose k after two frames on each page. */
function pose(B, k) {
    key(B.S, "ABCDEFGH"[k]);
    B.run(4);
    return B.view();
}

async function poses(track) {
    const B = await boot();
    if (track === "city") { // key / first, then the track: the records' RAM carved before the switch must still serve
        key(B.S, "/");
        key(B.S, "t");
        key(B.S, "/");
    }
    if (BREAK) key(B.S, "?");
    for (let k = 0; k < 8; k++) {
        key(B.S, "f"); // CPU
        const cpu = pose(B, k);
        key(B.S, "f");
        key(B.S, "/"); // POLY
        const p = pose(B, k);
        if (B.lastOp() !== 8) fail(`${track} pose ${k}: the frame's last CHISEL op is ${B.lastOp()}, not POLY (8)`);
        if (k === 0 && B.fill() !== "poly") fail(`${track}: the CSV does not report the POLY path`);
        key(B.S, "/");
        const d = diff(p, cpu);
        if (d) fail(`${track} pose ${"ABCDEFGH"[k]}: POLY differs from the CPU fill in ${d} pixels`);
        if (hash(p) !== PINS[track][k]) fail(`${track} pose ${"ABCDEFGH"[k]}: POLY view ${hash(p)} != pin ${PINS[track][k]}`);
    }
    const a = pose(B, 3);
    if (B.lastOp() !== 6 && B.lastOp() !== 0) fail(`${track}: key / off, the last op is ${B.lastOp()}, not AFFINE`);
    if (hash(a) !== PINS[track][3]) fail(`${track}: AFFINE after POLY ${hash(a)} != pin ${PINS[track][3]}`);
    return a;
}

/** A race frame with the cars, their shadows and smoke: the oval's grid then 6 s of the race on the AI pilot. */
async function race() {
    const B = await boot();
    for (const k of "leLs") key(B.S, k);
    B.run(400);
    key(B.S, "p"); // paused: the same frame drawn on both paths
    B.run(4);
    key(B.S, "f");
    B.run(4);
    const cpu = B.view();
    key(B.S, "f");
    key(B.S, "/");
    B.run(4);
    const p = B.view();
    if (B.lastOp() !== 8) fail(`race: the frame's last CHISEL op is ${B.lastOp()}, not POLY (8)`);
    const d = diff(p, cpu);
    if (d) fail(`race: POLY differs from the CPU fill in ${d} pixels`);
    key(B.S, "("); // the cars hidden: the frame must change (it has cars to draw)
    B.run(4);
    const cars = diff(B.view(), p);
    if (cars < 500) fail(`race: hiding the cars changes ${cars} pixels: no pack in view`);
    key(B.S, "(");
    return cars;
}

async function capsOff() {
    const B = await boot(0);
    key(B.S, "/");
    const off = pose(B, 3);
    if (B.lastOp() === 8) fail("capabilities off: key / still drew with POLY");
    if (B.fill() !== "affine") fail("capabilities off: the CSV does not report the AFFINE fallback");
    if (hash(off) !== PINS.oval[3]) fail(`capabilities off: the view ${hash(off)} != pin ${PINS.oval[3]}`);
}

await poses("oval");
if (BREAK) {
    console.log(errors.length ? "racer_poly --break: caught" : "racer_poly --break: NOT caught");
    process.exit(errors.length ? 0 : 1);
}
await poses("city");
const rd = await race();
await capsOff();
if (errors.length) { for (const e of errors) console.log("FAIL", e); process.exit(1); }
console.log(`racer_poly: PASS (16 poses = the CPU fill and the pins, a race frame with ${rd} pixels of cars, capabilities off falls back)`);
