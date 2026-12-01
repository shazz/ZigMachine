// --------------------------------------------------------------------------
// RACER: the band mask of a VU1 job's record (R85 phase C -> R103, docs/hardware/studies/PEREGRINE_VU.md):
// the next pipeline stage is an army of band cores, each drawing the polygons that touch its 320 x
// band_rows band in its own BRAM; the VU bins for them. One u16 a record, bit b = a row of band b.
// No ZigOS import.
// --------------------------------------------------------------------------
/// recip(band_rows): row * it >> 16 = row / band_rows for every row 0..199 (the band test below checks every height
/// 1..200), so a record costs a multiply, not a divide (~35 cycles each on the VU).
pub fn recip(band_rows: u32) u32 {
    return (65536 + band_rows - 1) / band_rows;
}

/// The bands a polygon's rows fall in (R103: the band cores bin by it): rows [first(top), first(bottom)), the emitter's
/// first-row rule (poly.zig firstRow), so a band is set when the walk visits one of its rows. 0: no row covered.
pub fn mask(ys: []const i16, rcp: u32) u16 {
    var lo: i32 = ys[0];
    var hi: i32 = ys[0];
    for (ys[1..]) |y| {
        lo = @min(lo, y);
        hi = @max(hi, y);
    }
    const r0 = @max((lo - 8 + 15) >> 4, 0);
    const r1 = @min((hi - 8 + 15) >> 4, 200); // the first row NOT covered
    if (r1 <= r0) return 0;
    const b0 = (@as(u32, @intCast(r0)) * rcp) >> 16;
    const b1 = (@as(u32, @intCast(r1 - 1)) * rcp) >> 16;
    const span: u5 = @intCast(@min(b1 - b0 + 1, 16));
    return @truncate(((@as(u32, 1) << span) - 1) << @intCast(@min(b0, 15)));
}

test "recip divides every row by every band height" {
    for (1..201) |h| for (0..200) |r| try @import("std").testing.expectEqual(r / h, (r * recip(@intCast(h))) >> 16);
}

test "a record's mask: the bands of its rows" {
    const t = @import("std").testing;
    try t.expectEqual(@as(u16, 0b1), mask(&.{ 0, 16 * 10, 16 * 24 }, recip(25))); // rows 0..23
    try t.expectEqual(@as(u16, 0b11), mask(&.{ 16 * 20, 16 * 30 }, recip(25))); // rows 20..29
    try t.expectEqual(@as(u16, 0), mask(&.{ 16 * 5, 16 * 5 + 2 }, recip(25))); // no row centre inside
    try t.expectEqual(@as(u16, 0x80), mask(&.{ 16 * 190, 16 * 300 }, recip(25))); // clipped at 200
}
