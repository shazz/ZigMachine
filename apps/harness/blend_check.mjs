// The machine's mixer (HW 1.22.0, machine/video_blend.zig) in the browser's machine-video.wasm:
//   - its picture (memmap MIX_PICTURE, 800x280 RGBA) sits above machine-video's data and stack and below
//     the lowest byte any other module of the shared memory places (rom.wasm and every cart: from 0x100000),
//     so nothing else writes it and it writes nothing else (site/bootloader.wasm is the old site/js/loader.js's,
//     with its own 32-page memory: not the sealed machine's)
//   - a synthetic frame (one normal plane over the tube, then a full plane, every mode on a palette of
//     every alpha) mixes to the formula of docs/hardware/HW_API.md "Blend modes", the span rule included
//   - hwMixActive follows REG_BLEND's modes (a key bit alone is not a mode) and stays set (sticky)
//   node apps/harness/blend_check.mjs [--break]   (--break: a reference that forgets the span must fail)
import { readFile, readdir } from "node:fs/promises";

const MIX_PICTURE = 0x20000, PFB_BYTES = 800 * 280 * 4, SHARED_LOW = 0x100000, PAGES = 128;
const W = 800, H = 280, BREAK = process.argv.includes("--break");
let bad = 0;
const ok = (c, what) => { if (!c) bad++; console.log(`  ${c ? "ok  " : "FAIL"} ${what}`); };

function uleb(b, p) { let r = 0, s = 0, x; do { x = b[p++]; r |= (x & 0x7f) << s; s += 7; } while (x & 0x80); return [r >>> 0, p]; }
function i32(b, p) { let r = 0, s = 0, x; do { x = b[p++]; r |= (x & 0x7f) << s; s += 7; } while (x & 0x80); if (s < 32 && (x & 0x40)) r |= ~0 << s; return [r >>> 0, p]; }
/** [lowest active data offset, highest end, __stack_pointer's init] of a module, or nulls. */
function layout(b) {
    let p = 8, lo = null, hi = 0, sp = null;
    while (p < b.length) {
        const id = b[p++]; let len; [len, p] = uleb(b, p); const next = p + len;
        if (id === 6) { let n; [n, p] = uleb(b, p); for (let i = 0; i < n; i++) { const t = b[p++], m = b[p++]; let v = null; if (b[p] === 0x41) [v, p] = i32(b, p + 1); while (b[p] !== 0x0b) p++; p++; if (t === 0x7f && m === 1 && sp === null) sp = v; } }
        if (id === 11) { let n; [n, p] = uleb(b, p); for (let i = 0; i < n; i++) { let f; [f, p] = uleb(b, p); let off = 0; if (!(f & 1)) { if (f & 2) [, p] = uleb(b, p); if (b[p] === 0x41) [off, p] = i32(b, p + 1); while (b[p] !== 0x0b) p++; p++; } let sz; [sz, p] = uleb(b, p); if (!(f & 1)) { lo = Math.min(lo ?? off, off); hi = Math.max(hi, off + sz); } p += sz; } }
        p = next;
    }
    return [lo, hi, sp];
}

console.log("blend_check:");
const mv = new Uint8Array(await readFile("site/machine-video.wasm"));
const [, mvHi, mvSp] = layout(mv);
ok(Math.max(mvHi, mvSp ?? 0) <= MIX_PICTURE, `machine-video's data + stack end at ${Math.max(mvHi, mvSp ?? 0)}, below MIX_PICTURE ${MIX_PICTURE}`);
const shared = ["site/rom.wasm", ...(await readdir("site/carts")).filter((f) => f.endsWith(".wasm")).map((f) => `site/carts/${f}`)];
let lowest = Infinity, who = "";
for (const f of shared) {
    const b = new Uint8Array(await readFile(f));
    if (!WebAssembly.Module.imports(new WebAssembly.Module(b)).some((i) => i.kind === "memory")) continue;
    const [lo] = layout(b);
    if (lo !== null && lo < lowest) [lowest, who] = [lo, f];
}
ok(MIX_PICTURE + PFB_BYTES <= SHARED_LOW && lowest >= SHARED_LOW, `the picture ends at ${MIX_PICTURE + PFB_BYTES}; the lowest other module data is ${lowest} (${who})`);

// --- a synthetic frame through the real machine ---
const memory = new WebAssembly.Memory({ initial: PAGES, maximum: PAGES });
const m = (await WebAssembly.instantiate(mv, { env: { memory, hblDispatch: () => {} } })).instance.exports;
m.hwInit();
const base = m.hwVideoBase(), u8 = new Uint8Array(memory.buffer), dv = new DataView(memory.buffer);
const REG_BLEND = 0x02, REG_FB_MODE = 0x54, REG_FB_STRIDE = 0x34, REG_FB_BASE = 0x44, OFF_PAL = 0x100;
const fbBase = (p) => dv.getUint32(base + REG_FB_BASE + 4 * p, true);
// an opaque, non-black BACKGROUND: the borders a window plane only carries must stay ALPHA (SUB / MUL there
// would darken them); plane 0 normal, plane 1 fullscreen (stride 400, the whole raster); palettes of every alpha
dv.setUint32(base + 0x04, 0xff4080c0, true);
dv.setUint16(base + REG_FB_STRIDE + 2, 400, true);
u8[base + REG_FB_MODE + 1] = 1;
for (let p = 0; p < 2; p++) for (let i = 0; i < 256; i++) dv.setUint32(base + OFF_PAL + p * 1024 + 4 * i, (i << 24) | ((i * 37 + p * 91) & 0xffffff), true);
for (let i = 0; i < 64000; i++) u8[base + fbBase(0) + i] = (i * 7) & 255;
for (let i = 0; i < 112000; i++) u8[base + fbBase(1) + i] = (i * 13 + 5) & 255;
const div255 = (x) => (x + 128 + ((x + 128) >> 8)) >> 8;
function mix(mode, c, a, d) {
    const p = div255(c * a);
    return mode === 1 ? Math.min(255, d + p) : mode === 2 ? Math.max(0, d - p) : mode === 3 ? (d * (256 - a + p)) >> 8 : p + ((d * (256 - a)) >> 8);
}
const pfb = () => new Uint8Array(memory.buffer, m.hwPhysicalPtr(), PFB_BYTES).slice();
ok(m.hwMixActive() === 0, "no mode: the canvases (hwMixActive 0)");
dv.setUint16(base + REG_BLEND, 0x4444, true);
ok(m.hwMixActive() === 0, "a key bit alone is not a mode");
for (let mode0 = 0; mode0 < 4; mode0++) {
    const mode1 = 3 - mode0;
    dv.setUint16(base + REG_BLEND, mode0 | (mode1 << 4), true);
    m.hwClear();
    m.hwMixBegin();
    const layers = [];
    for (let p = 0; p < 2; p++) { m.hwRenderPlane(p); m.hwMixPlane(p); layers.push(pfb()); }
    const pic = new Uint8Array(memory.buffer, m.hwMixPtr(), PFB_BYTES);
    let wrong = 0;
    for (let y = 0; y < H; y += 3) for (let x = 0; x < W; x += 5) {
        const i = 4 * (y * W + x), win = y >= 40 && y < 240 && x >= 80 && x < 720;
        for (let k = 0; k < 3; k++) {
            let d = 0;
            d = mix(win || BREAK ? mode0 : 0, layers[0][i + k], layers[0][i + 3], d);
            d = mix(mode1, layers[1][i + k], layers[1][i + 3], d);
            if (pic[i + k] !== d) wrong++;
        }
        if (pic[i + 3] !== 255) wrong++;
    }
    ok(wrong === 0, `plane 0 mode ${mode0} (the window), plane 1 mode ${mode1} (the raster): the formula on 14,000 pixels (${wrong} wrong)`);
}
dv.setUint16(base + REG_BLEND, 0, true);
ok(m.hwMixActive() === 1, "a mode seen once keeps the machine's picture (sticky until a new cart)");
m.hwSetCartHigh(0);
ok(m.hwMixActive() === 0, "a new cart (hwSetCartHigh) forgets it");

if (BREAK) {
    console.log(bad ? `blend_check --break: caught (${bad} checks failed)` : "blend_check --break: NOT caught");
    process.exit(bad ? 0 : 1);
}
console.log(bad ? "blend_check: FAIL" : "blend_check: all pass");
process.exit(bad ? 1 : 0);
