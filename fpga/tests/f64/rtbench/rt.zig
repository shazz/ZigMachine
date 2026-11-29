// RAYTRACE's tracer natively on the cart core (tests/f64/rtbench/run.sh): the cart's own trace.zig with
// each back-end, compiled by Zig straight to RV32 (not through wasm2c), so the testbench's cycle counter
// gives each maths' cycles a sample on the same core. An estimate of the cart's ratio between modes,
// not the cart's figure (the cart is wasm2c'd C, with its f64 loads through the stack).
const trace = @import("trace");
const Fixed = trace.Tracer(@import("fixed"));
const Float = trace.Tracer(@import("float"));
const Double = trace.Tracer(@import("float64"));

/// Traces `n` first-picture samples (sample 0, rows from 40 down) in `mode`: 0 Q16.16, 1 f32, 2 f64.
export fn rt_run(mode: u32, n: u32) u32 {
    var st: trace.Stats = .{ .rays = 0 };
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const x: u16 = @intCast((i * 7) % trace.IMG_W);
        const y: u16 = @intCast(40 + (i * 7) / trace.IMG_W % 120);
        _ = switch (mode) {
            0 => Fixed.sample(&st, x, y, 0),
            1 => Float.sample(&st, x, y, 0),
            else => Double.sample(&st, x, y, 0),
        };
    }
    return st.rays;
}
