// The capability word (HW 1.19.0, bard_fm 1.20.0, ziggy_f64 7: no version step, chisel_poly 1.21.0, fresco_blend 1.22.0, vu1 table 1.31): which OPTIONAL units this machine has.
// docs/hardware/ABI_RULES.md is the contract; this file is the bit table.
//
// A cart that uses an optional unit asks first (`zg.caps.has(.astro)`) and falls back when the bit is
// clear. A bit is only ever ADDED (the next free one), never moved or reused.
// The word is the machine's: the browser and the native host report every unit they emulate, the board's
// firmware declares what its bitstream has (hwSetCaps). A bit the machine does not know reads 0.

pub const Cap = enum(u5) {
    /// ASTROLABE, the f64 coprocessor, is served by hardware (the board's ARM). Clear: hwAstro still
    /// answers, from ZIGGY's soft f64 (slow); a cart that can does its own f64 instead.
    astro = 0,
    /// The desk mode, RES_DESK 640x480 (HW 1.17.0). Mirrors hwDeskAvailable().
    desk = 1,
    /// CHISEL v2's ops: QUEUE, AFFINE, MAP, mirror, collision, area fill (HW 1.11.0).
    chisel_v2 = 2,
    /// A coprocessor serves hostBardJob (BARD on the board); clear: zg.bard.job runs the job in the cart.
    bard_jobs = 3,
    /// An f32 FPU on ZIGGY (the board's cart CPU has none unless the bitstream adds one).
    ziggy_fpu = 4,
    /// A second joystick reaches the cart's input2/inputRelease2 exports (otherwise merged into player 1).
    joy2 = 5,
    /// The BARD queue's FM device (HW 1.20.0): a cart's timed writes to the YM2612 + SN76489 under the
    /// VGM tune (zg.bard.fm). Clear: the device's writes are refused; play the tune without effects.
    bard_fm = 6,
    /// An f64 FPU on ZIGGY (RV32D: PEREGRINE's f64 bitstream, R85 improvement 5) AND a system image built to use
    /// it (ZM_FPU=2): the cart's f64 is the FPU's, ~16-27x libgcc's soft f64. The board's firmware declares it
    /// only then (fpga/cycles/bcaps.c), so KESTREL reads 0. Clear: keep f64 out of per-frame code.
    ziggy_f64 = 7,
    /// CHISEL's POLY op (HW 1.21.0): convex polygons scan-converted in the blitter (PEREGRINE's CHISEL S2, R85).
    /// The browser and the native host set it (the machine draws POLY); a board only from a bitstream built with
    /// it. Clear: scan-convert on the CPU and draw the spans with AFFINE (the same pixels).
    chisel_poly = 8,
    /// VU1, PEREGRINE's geometry core (system table 1.31, R85 phase C, docs/hardware/studies/PEREGRINE_VU.md):
    /// hostVuJob runs a cart's jobs on it. The browser and the native host never set it (no VU: the cart serves its
    /// jobs itself, the same source); a board only from an image built for a bitstream with it (fpga/cycles/bcaps.c).
    vu1 = 9,
    /// FRESCO's blend modes and the true-colour key (HW 1.22.0, REG_BLEND / REG_TC_KEY; PEREGRINE's 7a, R1):
    /// the browser and the native host set it (the machine mixes); a board only when its compositor answers the
    /// boot probe (fpga/cycles/bcaps.c). Clear: every plane mixes ALPHA and a true-colour plane is opaque.
    fresco_blend = 10,
};

/// The bits defined so far: the mask a host may set; everything else is dropped.
pub const ALL: u32 = (1 << 11) - 1;

/// What the machine itself emulates (its default word: the browser and the native host): every bit but vu1, which no
/// software host has (the cart serves its VU jobs itself there). The board's firmware declares its own word.
pub const EMULATED: u32 = ALL & ~bit(.vu1);

pub fn bit(c: Cap) u32 {
    return @as(u32, 1) << @intFromEnum(c);
}

pub fn has(word: u32, c: Cap) bool {
    return word & bit(c) != 0;
}

const std = @import("std");

test "bit and has: every defined cap has its own bit inside ALL" {
    var seen: u32 = 0;
    inline for (@typeInfo(Cap).@"enum".fields) |f| {
        const c: Cap = @enumFromInt(f.value);
        try std.testing.expect(seen & bit(c) == 0);
        seen |= bit(c);
        try std.testing.expect(has(ALL, c));
        try std.testing.expect(!has(0, c));
    }
    try std.testing.expectEqual(ALL, seen);
}
