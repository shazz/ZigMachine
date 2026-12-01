// The OBJ DEMO cart (apps/zig/scenes/obj_demo.zig) booted the way docs/ loads
// it, for apps/harness/obj_headless.mjs: plane 0's palette indices, frames stepped at a
// fixed dt, keys sent through demo.key() (the cart owns the keyboard).
import { readFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { cartRam, romRam } from "../../site/js/wasm_hiwater.js";
import { png } from "./skystrike_zig_frame.mjs";

const PAGES = 128; // SHARED_PAGES in machine/sdk/memmap.zig
const OFF_PAL = 0x0100, REG_FB_STRIDE = 0x34, REG_FB_BASE = 0x44; // memmap.zig
export const W = 320, H = 200;
const OBJ_PLANE = 1; // the object; plane 0 is the radial blur's glow under it
export const TC_PLANE = 2; // the TC blur's glow, ADDed over the object (REG_BLEND's nibble 2 = 1)
const REG_BLEND = 0x02;
// The rows the object can reach (radius 1 at DIST 3.2, FOV 150: |dy| <= 69):
// the HUD lines sit outside them, so these rows are the object alone.
export const OBJ_Y0 = 24, OBJ_Y1 = 176;

// onLog gets each Console.log line (the cart logs V/F on every model change). `hook(env, machine)`, if
// given, may replace imports and set the machine (fm_sfx_check.mjs: a BARD queue host, capabilities off).
export async function bootObj(cartPath = "site/carts/demo-obj.wasm", onLog = () => {}, hook = null) {
    const memory = new WebAssembly.Memory({ initial: PAGES, maximum: PAGES });
    let demo;
    const machine = (await WebAssembly.instantiate(await readFile("site/machine-video.wasm"),
        { env: { memory, hblDispatch: (id, p, l, x) => demo.hblDispatch(id, p, l, x) } })).instance.exports;
    const romBytes = await readFile("site/rom.wasm");
    const rom = (await WebAssembly.instantiate(romBytes,
        { env: { memory, hwVideoBase: machine.hwVideoBase, hwBlit: machine.hwBlit } })).instance.exports;
    machine.hwSetRomHigh(romRam(romBytes).high ?? 0);
    const cartBytes = await readFile(cartPath), env = { memory, ...rom };
    let pending = "";
    env.jsConsoleLogWrite = (ptr, len) => { pending += new TextDecoder().decode(new Uint8Array(memory.buffer, ptr, len)); };
    env.jsConsoleLogFlush = () => { onLog(pending); pending = ""; };
    for (const k of Object.keys(machine)) if (k.startsWith("hw")) env[k] = machine[k];
    for (const imp of WebAssembly.Module.imports(new WebAssembly.Module(cartBytes)))
        if (imp.module === "env" && !(imp.name in env)) env[imp.name] = () => 0;
    if (hook) hook(env, machine);
    demo = (await WebAssembly.instantiate(cartBytes, { env })).instance.exports;
    machine.hwSetCartHigh(cartRam(cartBytes).high ?? 0);
    machine.hwInit();
    demo.boot();
    demo.skipBoot();
    const VB = machine.hwVideoBase();
    const regs = () => new DataView(memory.buffer, VB, OFF_PAL);
    const strideOf = (id) => regs().getUint16(REG_FB_STRIDE + 2 * id, true);
    const stride = () => strideOf(OBJ_PLANE);
    const planeOf = (id) => new Uint8Array(memory.buffer, VB + regs().getUint32(REG_FB_BASE + 4 * id, true), strideOf(id) * H);
    const indices = () => planeOf(OBJ_PLANE);
    const palOf = (id) => new Uint32Array(memory.buffer, VB + OFF_PAL + 1024 * id, 256);
    const pal = () => palOf(OBJ_PLANE);
    const frame = () => { machine.hwClear(); demo.frame(1000 / 60); machine.hwRenderPlane(0); machine.hwRenderPlane(OBJ_PLANE); };
    const pixel = (x, y) => indices()[y * stride() + x];
    // A copy of rows y0..y1-1, 320 wide (the stride may be wider).
    const rows = (y0 = 0, y1 = H) => {
        const out = new Uint8Array((y1 - y0) * W), idx = indices(), s = stride();
        for (let y = y0; y < y1; y++) out.set(idx.subarray(y * s, y * s + W), (y - y0) * W);
        return out;
    };
    // The blur plane (plane 0), 320 wide: all zero while BLUR is OFF (the plane is disabled then).
    const glow = () => { const s = strideOf(0), o = new Uint8Array(W * H), idx = planeOf(0); for (let y = 0; y < H; y++) o.set(idx.subarray(y * s, y * s + W), y * W); return o; };
    const hashOf = (bytes) => createHash("sha256").update(bytes).digest("hex").slice(0, 16);
    const hash = (y0 = OBJ_Y0, y1 = OBJ_Y1) => hashOf(rows(y0, y1));
    // Zero rows y0..y1-1 of the plane (what a full clear would leave there).
    const clearRows = (y0 = OBJ_Y0, y1 = OBJ_Y1) => { const s = stride(); indices().fill(0, y0 * s, y1 * s); };
    // The plane as the browser shows it (index 0 = the background colour), 2x, as a PNG.
    const shot = (path) => {
        const p = pal(), idx = rows(0, H), g = glow(), gp = palOf(0);
        return png(path, Uint32Array.from(idx, (v, i) => (v && p[v] >>> 24 ? p[v] : g[i] ? gp[g[i]] : 0xff120806)), W, H);
    };
    // The TC glow plane (RGB565, 320 wide) as u16 pixels: all zero while no TC mode is on.
    const tcGlow = () => { const s = strideOf(TC_PLANE) / 2, o = new Uint16Array(W * H), all = new Uint16Array(memory.buffer, VB + regs().getUint32(REG_FB_BASE + 4 * TC_PLANE, true), s * H); for (let y = 0; y < H; y++) o.set(all.subarray(y * s, y * s + W), y * W); return o; };
    const blendOf = (p) => (regs().getUint16(REG_BLEND, true) >> (4 * p)) & 15; // 0 ALPHA 1 ADD 2 SUB 3 MUL
    // One frame like frame(), but composited by the machine's own mixer (what FRESCO shows: the ADD of the TC glow
    // over the object): the 400x280 RGBA picture, a copy.
    const mixFrame = () => {
        machine.hwClear(); demo.frame(1000 / 60); machine.hwMixBegin();
        for (let p = 0; p < machine.hwPlanesNumber(); p++) if (demo.isPlaneEnabled(p)) { machine.hwRenderPlane(p); machine.hwMixPlane(p); }
        return new Uint8Array(memory.buffer, machine.hwMixPtr(), machine.hwPhysWidth() * machine.hwPhysHeight() * 4).slice();
    };
    const setBlend = (p, m) => { const r = regs(), v = r.getUint16(REG_BLEND, true); r.setUint16(REG_BLEND, (v & ~(15 << (4 * p))) | (m << (4 * p)), true); };
    const mixShot = (path, pic) => png(path, new Uint32Array(pic.buffer), machine.hwPhysWidth(), machine.hwPhysHeight());
    return { memory, machine, demo, tcGlow, blendOf, setBlend, mixFrame, mixShot, frame, pixel, rows, hash, hashOf, clearRows, indices, pal, stride, shot, glow };
}

export const key = (S, ch) => S.demo.key(typeof ch === "number" ? ch : ch.charCodeAt(0));
