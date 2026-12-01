// --------------------------------------------------------------------------
// RACER: the VU1 job's guard (R85 phase C, vujob.zig): the job is filled by the cart's wasm and run by the VU's rv32
// program, two compilations of one source; this hash of every shared struct's layout and of the geometry's source
// text is in every job, and a server whose own hash differs refuses it (err 2). No ZigOS import.
// --------------------------------------------------------------------------
const std = @import("std");
const vujob = @import("vujob.zig");
const cam = @import("cam.zig");
const carmodel = @import("carmodel.zig");
const carview = @import("carview.zig");
const frame = @import("frame.zig");
const smoke = @import("smoke.zig");
const trk = @import("trk.zig");
const types = @import("types.zig");
const xform = @import("xform.zig");

/// A hash of the geometry's source text, so a cart and a VU program built from different trees refuse each other even
/// when their structs agree (the cart's disk carries its own VU program, but a stale one must not run).
const SOURCE: u32 = blk: {
    @setEvalBranchQuota(20_000_000);
    var h = std.hash.Fnv1a_32.init();
    for ([_][]const u8{ "vujob.zig", "vuglobals.zig", "vubands.zig", "frame.zig", "project.zig", "xform.zig", "clip.zig", "fx.zig", "cam.zig", "carview.zig", "carmodel.zig", "carfloor.zig", "carcull.zig", "carlod.zig", "under.zig", "ground.zig", "wheelspin.zig", "smoke.zig", "haze.zig", "hide.zig", "pvs.zig", "tilecull.zig", "types.zig", "trk.zig", "fix.zig", "zone.zig" }) |f| h.update(@embedFile(f));
    break :blk h.final();
};

/// Sizes and field offsets of every struct both compilations share, and SOURCE: equal hashes = the same layout and code.
pub fn hash() u32 {
    @setEvalBranchQuota(20000);
    var h = std.hash.Fnv1a_32.init();
    h.update(std.mem.asBytes(&SOURCE));
    const shared = .{
        vujob.Job,    frame.Frame, trk.Track,   trk.Face, xform.Entry,
        xform.Cache,  types.Rec,   types.Stats, cam.View, carview.Snap,
        carmodel.Set, smoke.Smoke, vujob.Poly,
    };
    inline for (shared) |S| {
        h.update(std.mem.asBytes(&@as(u32, @sizeOf(S))));
        inline for (std.meta.fields(S)) |f| h.update(std.mem.asBytes(&@as(u32, @offsetOf(S, f.name))));
    }
    return h.final();
}
