// The whole-frame VU test's cart side (tests/test_vu_frame.py, docs/hardware/studies/PEREGRINE_VU.md): the racer on the
// node machine (apps/harness/obj_machine.mjs) with its VU path on (F8) and held (racerVuHold: the job is posted, not
// served), driven into a scenario; at the chosen frame the cart's memory is dumped before the serve (pre.bin: what the VU
// starts from), the cart serves the job itself (racerVuServe: the source the VU runs, as wasm), and the memory is dumped
// again (post.bin). Prints the job's address. Run from the repo root:
//   node fpga/tests/vu/snap.mjs <out dir> <race|city|cockpit|grid|knobs|race@N> [frames]
// race@N: the race on the disk's track N (N taps of t; RACER_ZMD=<disk>, e.g. a LOCAL 32X disk: never commit its data).
import { mkdirSync, writeFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
const at = (p) => import(new URL(p, `file://${process.cwd()}/`).href);
const { diskHook } = await at("apps/harness/racer_disk.mjs");
const { bootObj, key } = await at("apps/harness/obj_machine.mjs");

const [out, scenario = "race", framesArg] = process.argv.slice(2);
const F8 = 0xe008;
const SCRIPTS = { // keys a frame apart, then the frames run before the snapshot
    race: [["e", "L", "w", "s"], 400], // the oval's race on the AI pilot (warp: the grid skipped), the pack ahead
    cockpit: [["e", "L", "w", "s", "v", "v"], 300], // the same from the cockpit: the near plane's clip
    grid: [["e"], 30], // the grid: eight cars bunched in front of the camera
    city: [["t", "5", "8"], 60], // the city's flyby at R 8, a pose of the lap script
    // the globals block: knobs off their defaults on a hazed track (GLACIER, R 5): scenery hidden, the far cars' three
    // knobs, decals off, the LIT shading, the shadow headroom; a global missing from vujob.GLOBALS would differ
    knobs: [["t", "t", "t", "t", "5", "#", "-", "=", ";", "d", "i", "9", "e", "L", "w", "s"], 150], // (400 frames of warp end the race)
};
const at_n = /^race@(\d+)$/.exec(scenario);
if (at_n) SCRIPTS[scenario] = [[...Array(Number(at_n[1])).fill("t"), ...SCRIPTS.race[0]], SCRIPTS.race[1]];
const [keys, frames] = SCRIPTS[scenario] ?? (() => { throw new Error(`snap: no scenario ${scenario}`); })();
const log = [];
const img = new Uint8Array(await readFile(process.env.RACER_ZMD || "site/carts/demo-racer.zmd"));
const S = await bootObj("site/carts/demo-racer.wasm", (s) => log.push(s), diskHook(img));
const ex = S.demo;
for (let i = 0; i < 3; i++) S.frame();
key(S, "l"); S.frame(); // out of the title: the bare view
for (const k of keys) { key(S, k); S.frame(); }
key(S, F8); S.frame(); S.frame(); // the path on, a job drawn
for (let f = 0; f < Number(framesArg ?? frames); f++) S.frame();
ex.racerVuHold(1);
S.frame(); // posts this frame's job and leaves it pending
const job = ex.racerVuJob();
if (!job) throw new Error(`snap: no job pending (the VU path did not run: ${log.filter((l) => l.includes("racer,vu")).concat(log.slice(-3)).join(" | ")})`);
mkdirSync(out, { recursive: true });
writeFileSync(`${out}/pre.bin`, new Uint8Array(S.memory.buffer).slice());
if (ex.racerVuServe() !== 1) throw new Error("snap: the serve found no job");
writeFileSync(`${out}/post.bin`, new Uint8Array(S.memory.buffer).slice());
for (const l of log.filter((x) => x.startsWith("racer,haze,"))) console.log(l);
console.log(`JOB ${job}`);
