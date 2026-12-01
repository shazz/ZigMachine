// --------------------------------------------------------------------------
// ZM-X v3: the SPEC of PEREGRINE's RGB565 pixel ops (R85 improvement 7a, "first-class true
// colour"; docs/project/DECISIONS.md 2026-11-29 "ZM-X v3"), re-exported by zmx.zig.
//
// A word is TWO true-colour pixels (HW 1.15.0's little-endian u16 R5 G6 B5; pixel x in the low
// half, x+1 in the high half, as a row read with lw). Each op works per CHANNEL: six lanes of
// 5, 6, 5, 5, 6, 5 bits; no carry or borrow ever crosses a channel or a pixel.
//
//   op        funct7  funct3  semantics, per channel x of rs1 and y of rs2 (max = 31 or 63)
//   add565s   12      0       min(x + y, max)             additive glow, light, flashes
//   sub565s   13      0       max(x - y, 0)               subtractive shadow, darkening
//   avg565    14      0       (x + y) >> 1, FLOOR         blur, motion trails, cross-fades
//                                                         (as avg8: a trail decays to 0)
//   scale565  15      0       (x * (s + 1)) >> 8, s = rs2 & 0xFF: a fade / modulate by an
//                                                         8-bit scalar (255 = identity, 0 = black)
// Encoding: R-type, custom-0 (0x0B), next to v2 (funct7 8..11); written from MEMORY like v2.
// On a core without v3 a ZM_ZMX3 image traps and runs the C twin (cycles/zmx_twin.h); without
// ZM_ZMX3 the imports zmAdd565s / zmSub565s / zmAvg565 / zmScale565 call these bodies in the ROM.
// --------------------------------------------------------------------------

/// The channels of one pixel: R [15:11], G [10:5], B [4:0], both halves.
const R: u32 = 0xF800_F800;
const G: u32 = 0x07E0_07E0;
const B: u32 = 0x001F_001F;

/// One channel field `m` (a mask of both pixels' copies) through `f`, each copy on its own.
inline fn chan(a: u32, b: u32, comptime m: u32, comptime f: fn (u32, u32, u32) u32) u32 {
    const sh: u5 = @ctz(m);
    const max: u32 = (m & 0xFFFF) >> sh;
    var r: u32 = 0;
    inline for (0..2) |h| {
        const at: u5 = @intCast(sh + 16 * h);
        r |= f((a >> at) & max, (b >> at) & max, max) << at;
    }
    return r;
}

fn addS(x: u32, y: u32, max: u32) u32 {
    return @min(x + y, max);
}
fn subS(x: u32, y: u32, _: u32) u32 {
    return if (x > y) x - y else 0;
}
fn avgF(x: u32, y: u32, _: u32) u32 {
    return (x + y) >> 1;
}

inline fn each(a: u32, b: u32, comptime f: fn (u32, u32, u32) u32) u32 {
    return chan(a, b, R, f) | chan(a, b, G, f) | chan(a, b, B, f);
}

/// Per channel min(x + y, max): two pixels of glow `b` added over `a`.
pub inline fn add565s(a: u32, b: u32) u32 {
    return each(a, b, addS);
}

/// Per channel max(x - y, 0).
pub inline fn sub565s(a: u32, b: u32) u32 {
    return each(a, b, subS);
}

/// Per channel (x + y) >> 1, floor.
pub inline fn avg565(a: u32, b: u32) u32 {
    return each(a, b, avgF);
}

/// Per channel (x * (s + 1)) >> 8 with s = the low byte of `s`: 255 keeps the pixels, 0 is black.
pub inline fn scale565(a: u32, s: u32) u32 {
    const k = (s & 0xFF) + 1;
    var r: u32 = 0;
    inline for (.{ R, G, B }) |m| {
        const sh: u5 = @ctz(m);
        const max: u32 = (m & 0xFFFF) >> sh;
        inline for (0..2) |h| {
            const at: u5 = @intCast(sh + 16 * h);
            r |= ((((a >> at) & max) * k) >> 8) << at;
        }
    }
    return r;
}
