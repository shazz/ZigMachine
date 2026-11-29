// RACER through the VU1 path (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md; key F8). The frame's geometry is a job
// (apps/zig/scenes/racer/vujob.zig) drawn one frame late; without a VU (here, as in the browser) the cart serves the job
// itself, the very source the VU runs. A frame whose view does not move is therefore the CPU path's own picture:
//   1. the oval and the stress city at the eight fixed poses (R = 5): the VU path = the CPU path byte for byte and
//      = racer_headless.mjs's pins (racer_poly.mjs's PINS);
//   2. a paused race frame with the 8 cars, their shadows and smoke (the job's breaks): VU path = CPU path, through
//      POLY (key P) and through the AFFINE spans; the cars hidden changes the frame (they are in view);
//   3. capabilities off (no POLY): the VU path's records go through the CPU emitter, the same picture.
//   node apps/harness/racer_vu.mjs [--break breaks]
// --break: the break records (shadows, smoke) are skipped (racerVuBreak): the race frame must differ, and be caught.
import { createHash } from "node:crypto";
import { diskHook } from "./racer_disk.mjs";
import { bootObj, key } from "./obj_machine.mjs";

const BREAK = process.argv.includes("--break");
const W = 320, H = 200, Y0 = 12, Y1 = 188, REG_FB_BASE = 0x44, OFF_PAL = 0x0100, F8 = 0xe008;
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
    key(S, "5");
    const view = () => {
        const vb = S.machine.hwVideoBase(), dv = new DataView(S.memory.buffer, vb, OFF_PAL);
        const p = [0, 1].find((k) => S.demo.isPlaneEnabled(k)) ?? 0;
        return new Uint8Array(S.memory.buffer, vb + dv.getUint32(REG_FB_BASE + 4 * p, true), W * H).slice();
    };
    const run = (n) => { for (let i = 0; i < n; i++) S.frame(); };
    if (BREAK) S.demo.racerVuBreak(1);
    return { S, view, run, log };
}
const rows = (px) => px.subarray(Y0 * W, Y1 * W);
const hash = (px) => createHash("sha256").update(rows(px)).digest("hex").slice(0, 16);
const diff = (a, b) => rows(a).reduce((n, v, i) => n + (v !== b[Y0 * W + i] ? 1 : 0), 0);
const vuOn = (B) => B.log.some((l) => l.startsWith("racer,vu,list,"));

/** Both paths at each pose: four frames on each (the VU path draws the job posted a frame before). */
async function poses(track, caps) {
    const B = await boot(caps);
    if (track === "city") key(B.S, "t");
    for (let k = 0; k < 8; k++) {
        key(B.S, "ABCDEFGH"[k]);
        B.run(4);
        const cpu = B.view();
        key(B.S, F8);
        B.run(4);
        const vu = B.view();
        key(B.S, F8);
        const d = diff(vu, cpu);
        if (d) fail(`${track} pose ${"ABCDEFGH"[k]}${caps === 0 ? " (no POLY)" : ""}: the VU path differs from the CPU path in ${d} pixels`);
        if (hash(vu) !== PINS[track][k]) fail(`${track} pose ${"ABCDEFGH"[k]}: VU view ${hash(vu)} != pin ${PINS[track][k]}`);
    }
    if (!vuOn(B)) fail(`${track}: the VU path never carved its list (${B.log.filter((l) => l.includes("racer,vu")).join(" ")})`);
}

/** A paused race frame on the oval: the grid, 6 s of the race on the AI pilot. */
async function race() {
    const B = await boot();
    for (const k of "leLs") key(B.S, k);
    B.run(400);
    key(B.S, "p");
    B.run(4);
    const cpu = B.view();
    let worst = 0;
    for (const poly of [false, true]) {
        if (poly) key(B.S, "P");
        key(B.S, F8);
        B.run(4);
        worst = Math.max(worst, diff(B.view(), cpu));
        key(B.S, F8);
        if (poly) key(B.S, "P");
    }
    if (worst) fail(`race: the VU path differs from the CPU path in ${worst} pixels`);
    key(B.S, F8);
    key(B.S, "(");
    B.run(4);
    const cars = diff(B.view(), cpu);
    if (cars < 500) fail(`race: hiding the cars changes ${cars} pixels: no pack in view`);
    return cars;
}

if (BREAK) {
    await race();
    console.log(errors.length ? "racer_vu --break breaks: caught" : "racer_vu --break breaks: NOT caught");
    process.exit(errors.length ? 0 : 1);
}
await poses("oval");
await poses("city");
const cars = await race();
await poses("oval", 0);
if (errors.length) { for (const e of errors) console.log("FAIL", e); process.exit(1); }
console.log(`racer_vu: PASS (16 poses = the CPU path and the pins, a paused race frame with ${cars} pixels of cars through POLY and AFFINE, no POLY falls back)`);
