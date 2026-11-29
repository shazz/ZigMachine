// The HUD's name line (hud.zig, row 177): the mode and where its maths runs. Key 6 on a machine
// without ZIGGY's f64 FPU (zg.caps .ziggy_f64 clear) says so instead, and the run goes on (app.zig).
const Mode = @import("app.zig").Mode;
const Side = @import("astro/vq.zig").Side;

pub fn of(mode: Mode, side: Side, refused: bool) []const u8 {
    if (refused) return "6 NEEDS PEREGRINE'S F64 FPU";
    return switch (mode) {
        .fixed => "1 FIXED Q16.16 ON ZIGGY",
        .f32 => "2 F32 FLOAT ON ZIGGY",
        .f64 => "6 F64 FLOAT ON ZIGGY",
        .astro => switch (side) {
            .arm => "3 F64 MATHS ON THE ARM",
            .soft => "3 F64 ASTRO: ZIGGY (NO ARM)",
            .host => "3 F64 ASTROLABE (HOST)",
            .failed => "3 F64 ASTROLABE FAILED",
        },
        .gfa_st, .gfa_kestrel => "", // gfa_hud.zig names them
    };
}
