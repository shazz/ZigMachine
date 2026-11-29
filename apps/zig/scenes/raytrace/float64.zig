// f64 number back-end for the ray tracer (mode 6, key 6): float.zig in double precision, the
// same interface as fixed.zig. Per-frame float ON PURPOSE, like mode 2: raytrace is the FPU
// benchmark cart, and this mode is PEREGRINE's RV32D (R85 improvement 5). app.zig enters it
// only when zg.caps.has(.ziggy_f64): on KESTREL every op here would be libgcc's soft f64.
pub const T = f64;
pub const ONE: T = 1.0;

pub fn k(comptime v: f64) T {
    return v;
}

pub fn fromInt(i: i32) T {
    return @floatFromInt(i);
}

pub fn mul(a: T, b: T) T {
    return a * b;
}

pub fn div(a: T, b: T) T {
    return a / b;
}

pub fn len3(x: T, y: T, z: T) T {
    return @sqrt(x * x + y * y + z * z);
}

pub fn toInt(a: T) i32 {
    return @intFromFloat(@floor(a));
}

pub fn toQ8(a: T) u32 {
    const v = a * 256.0;
    if (!(v > 0)) return 0;
    if (v >= 256.0) return 256;
    return @intFromFloat(v);
}
