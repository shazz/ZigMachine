// RACER's native tests, rooted at apps/zig so the track binaries (apps/zig/assets) are inside the
// module. scene_tests.zig imports this, so build.sh's native pass runs them; alone:
//   zig test apps/zig/racer_tests.zig
test {
    _ = @import("scenes/racer/trk_test.zig");
    _ = @import("scenes/racer/poly_test.zig");
    _ = @import("scenes/racer/clip_test.zig");
    _ = @import("scenes/racer/xform_test.zig");
    _ = @import("scenes/racer/fix_test.zig");
    _ = @import("scenes/racer/car_test.zig");
    _ = @import("scenes/racer/drive_test.zig");
    _ = @import("scenes/racer/race_test.zig");
    _ = @import("scenes/racer/session_test.zig");
    _ = @import("scenes/racer/game_test.zig");
    _ = @import("scenes/racer/music_test.zig");
    _ = @import("scenes/racer/sfx_test.zig");
    _ = @import("scenes/racer/sfx_psg_test.zig");
    _ = @import("scenes/racer/wheelspin_test.zig");
    _ = @import("scenes/racer/benchround.zig");
    _ = @import("scenes/racer/hide.zig");
    _ = @import("scenes/racer/prof.zig");
    _ = @import("scenes/racer/carcull.zig");
    _ = @import("scenes/racer/tilecull_test.zig");
    _ = @import("scenes/racer/carlod.zig");
    _ = @import("scenes/racer/coursemesh_test.zig");
    _ = @import("scenes/racer/shadow_test.zig");
    _ = @import("scenes/racer/carmodel_test.zig");
    _ = @import("scenes/racer/carfile_test.zig");
    _ = @import("scenes/racer/clock_test.zig");
    _ = @import("scenes/racer/menu_test.zig");
    _ = @import("scenes/racer/front_test.zig");
    _ = @import("scenes/racer/ground_test.zig");
    _ = @import("scenes/racer/zone_test.zig");
    _ = @import("scenes/racer/haze_test.zig");
    _ = @import("scenes/racer/arcade_test.zig");
    _ = @import("scenes/racer/pushes_test.zig");
    _ = @import("scenes/racer/under_test.zig");
    _ = @import("scenes/racer/hudpic_test.zig");
    _ = @import("scenes/racer/far_test.zig");
    _ = @import("scenes/racer/smoke_test.zig");
    _ = @import("scenes/racer/rescue_test.zig");
    _ = @import("scenes/racer/pace.zig");
    _ = @import("scenes/racer/panofile_test.zig");
    _ = @import("scenes/racer/vujob_test.zig");
    _ = @import("scenes/racer/vubands.zig");
}
