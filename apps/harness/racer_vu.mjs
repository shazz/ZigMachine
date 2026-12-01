// RACER through the VU1 path (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md; key F8). The frame's geometry is a job
// (apps/zig/scenes/racer/vujob.zig) drawn one frame late; without a VU (here, as in the browser) the cart serves the job
// itself, the very source the VU runs. A frame whose view does not move is therefore the CPU path's own picture:
//   1. the oval and the stress city at the eight fixed poses (R = 5): the VU path = the CPU path byte for byte and
//      = racer_headless.mjs's pins (racer_poly.mjs's PINS);
//   2. a paused race frame with the 8 cars, their shadows and smoke (the job's breaks): VU path = CPU path, its records
//      through POLY (the capability word says so) and, capabilities off (KESTREL's path), through the CPU emitter's
//      AFFINE spans with the breaks in between; the cars hidden changes the frame (they are in view);
//   3. capabilities off at the oval's poses: the same picture;
//   4. a VU (capability vu1, table 1.31): hostVuJob played here by a fake VU that runs each kicked job through the
//      cart's own server (racerVuServeAt) once the cart has freed the last list, as racer_vu_serve.zig does: the cart
//      opens RACERVU.ZVU off its disk, keeps one job in flight, frees every list it drew, and draws what the "VU"
//      answered: the same pixels as the CPU path, at the poses and in the paused race.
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

/** hostVuJob as zg.vu's ops on a board, with the VU played by the cart's own server; `vu.errors` collects broken rules. */
function fakeVu(holder) {
    const vu = { opened: 0, kicks: 0, done: 0, freed: 0, job: 0, errors: [] };
    vu.host = (op, arg) => {
        const ex = holder.S.demo, mem = new DataView(holder.S.memory.buffer);
        if (op === 0) { // OPEN: the ZVU header, its image after it
            if (mem.getUint32(arg, true) !== 0x50565a4d) vu.errors.push(`OPEN at ${arg}: no ZVU header`);
            vu.opened++;
            vu.kicks = vu.done = vu.freed = 0; // OPEN resets the VU (bvu.c: CTRL 0, then RUN): HEAD, DONE and FREE from 0
            return 1;
        }
        if (op === 1) { // KICK: one job in flight
            if (vu.kicks !== vu.done) vu.errors.push(`KICK ${vu.kicks + 1} while job ${vu.kicks} is unanswered`);
            vu.job = arg, vu.kicks++;
            return 1;
        }
        if (op === 2) { // DONE(k): the "VU" answers job k once list k - 1 is free (racer_vu_serve.zig's wait)
            if (vu.done < vu.kicks && vu.freed >= vu.kicks - 1) { ex.racerVuServeAt(vu.job); vu.done++; }
            return vu.done >= arg ? 1 : 0;
        }
        if (op === 3) { if (arg < vu.freed) vu.errors.push(`FREE went back ${vu.freed} -> ${arg}`); vu.freed = arg; return 1; }
        return 1; // CLOSE
    };
    return vu;
}

async function boot(caps, vuHost = null) {
    const log = [];
    const holder = {};
    const disk = diskHook();
    const S = await bootObj("site/carts/demo-racer.wasm", (l) => log.push(l), (env, m) => { disk(env, m); if (vuHost) env.hostVuJob = vuHost; });
    holder.S = S;
    if (vuHost) vuHost.holder = holder;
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
async function poses(track, caps, vuHost = null) {
    const B = await boot(caps, vuHost);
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

/** A paused race frame on the oval: the grid, 6 s of the race on the AI pilot. caps 0: no POLY, the CPU emitter. */
async function race(caps, vuHost = null) {
    const B = await boot(caps, vuHost);
    for (const k of "leLs") key(B.S, k);
    B.run(400);
    key(B.S, "p");
    B.run(4);
    const cpu = B.view();
    key(B.S, F8);
    B.run(4);
    const d = diff(B.view(), cpu);
    if (d) fail(`race${caps === 0 ? " (no POLY)" : ""}: the VU path differs from the CPU path in ${d} pixels`);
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
await race(0);
await poses("oval", 0);
const VU1 = 1 << 9;
const remote = async (fn, ...a) => {
    const holder = {}, vu = fakeVu(holder);
    const host = (op, arg) => vu.host(op, arg);
    Object.defineProperty(host, "holder", { set: (h) => { holder.S = h.S ?? holder.S; Object.assign(holder, h); } });
    await fn(...a, host);
    return vu;
};
const caps0 = (await bootObj("site/carts/demo-racer.wasm", () => {}, diskHook())).machine.hwCaps();
for (const vu of [await remote(poses, "oval", caps0 | VU1), await remote(race, caps0 | VU1)]) {
    if (vu.opened < 1) fail(`VU: the cart never opened its program`);
    if (vu.kicks < 8 || vu.done < vu.kicks - 1) fail(`VU: ${vu.kicks} kicks, ${vu.done} answered: the VU path did not run on it`);
    for (const e of vu.errors) fail(`VU: ${e}`);
}
if (errors.length) { for (const e of errors) console.log("FAIL", e); process.exit(1); }
console.log(`racer_vu: PASS (16 poses = the CPU path and the pins, a paused race frame with ${cars} pixels of cars through POLY and, capabilities off, the CPU emitter; a fake VU served the same pixels)`);
