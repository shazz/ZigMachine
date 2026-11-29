const std = @import("std");

const memmap = @import("machine/sdk/memmap.zig");
// The KESTREL SDK (docs/guide/SDK.md): a coder's own project depends on this repo as a Zig
// package and calls `@import("kestrel").addCart(b, dep, .{...})` to build ONE cart.
pub const addCart = @import("sdk/build_cart.zig").addCart;
pub const CartOptions = @import("sdk/build_cart.zig").CartOptions;

const page_size = 65536; // in bytes

// Video shared main-thread memory (see machine/sdk/memmap.zig): machine-video.wasm +
// demo.wasm import the SAME WebAssembly.Memory; demo linked above the machine.
// 8 MiB since HW 1.13.0: the 3 MiB cart window + VRAM + PFB + the 2 MiB ROM window.
const video_shared_bytes = @as(u64, memmap.SHARED_PAGES) * page_size;
const demo_global_base: u64 = memmap.CART_RAM_BASE; // 1 MiB
const machine_stack = 1 * page_size;
const demo_stack = 6 * page_size;
// The ROM chip's own window (memmap ROM_RAM_BASE/TOP): 2 MiB at 7 MiB.
const rom_global_base: u64 = memmap.ROM_RAM_BASE;
const rom_stack = 4 * page_size;

// Audio shared worklet-thread memory (see machine/sdk/audio.zig).
const audio_bytes = 48 * page_size;
const audio_demo_base: u64 = 0x100000;

pub fn build(b: *std.Build) void {
    const build_wasm = b.option(bool, "wasm", "Build the wasm libraries.") orelse false;
    // Kept for compatibility with the old `-Drelease=true` invocation.
    const release = b.option(bool, "release", "Build in ReleaseSmall mode.") orelse false;
    const optimize: std.builtin.OptimizeMode = if (release) .ReleaseSmall else b.standardOptimizeOption(.{});
    // Keep the debug info (and so the wasm "name" section) in the carts and the ROM: the
    // perf tools (apps/harness/frame_cost.mjs, apps/harness/wasm_lint.mjs) need function names, and a
    // release build strips them. The code is the same bytes; tools/perf_names.sh builds
    // into a scratch prefix and checks that, so docs/ never holds these builds.
    const keep_names = b.option(bool, "names", "Keep function names (perf tools); never for docs/.") orelse false;
    // TC TEST's local pictures (tools/tc_art.py): the owner's own, not cleared to publish, so only
    // an explicit `-Dtc-art=<dir>` (build.sh: ZM_TC_ART=<dir>) puts them in the cart.
    const tc_art_dir = b.option([]const u8, "tc-art", "TC TEST: embed the pictures in this directory (local only: never commit that cart).");
    // GEM 5's look (docs/project/DECISIONS.md 2026-11-09): a LOCAL asset directory (Matt's TOS 4 reconstruction) is
    // converted into the build cache and compiled into the ROM. Unset: the TOS 1.0 set in the repo.
    // Never commit a site/rom.wasm built with it: build such a ROM into a scratch prefix.
    const gem_assets_dir = b.option([]const u8, "gem_assets", "GEM: compile this LOCAL asset directory into the ROM (never commit the result).");
    const gem_trees_dir = b.option([]const u8, "gem_trees", "GEM: also compile the object trees of this LOCAL zig_extract directory.");
    // RACER's LOCAL test tunes (apps/zig/scenes/racer/music.zig): Matt's own Virtua Racing VGM rips, never committed. Off by
    // default: the cart then holds no song name and asks for no song (docs/ports/kestrel_racing/M3.md).
    const racer_music = b.option(bool, "racer_music", "RACER: ask for the local racer_*.vgz tunes (site/music/, gitignored; never ship that cart).") orelse false;
    // BAD APPLE's LOCAL song (apps/zig/scenes/badapple.zig): an XM of unknown licence, git-ignored as
    // apps/zig/assets/screens/badapple/local.xm, never committed. Off by default: the cart is silent.
    const badapple_music = b.option(bool, "badapple_music", "BAD APPLE: embed the local song (apps/zig/assets/screens/badapple/local.xm, gitignored; never ship that cart).") orelse false;
    // ...or its LOCAL MP3 (Matt 27 Nov): the carts stream SONG.MP3 off their disk (BADAPPLE_MP3=<file> tools/mkdisks.sh)
    // and clock the film from its play position. Off by default: no MP3 import in the public carts.
    const badapple_mp3 = b.option(bool, "badapple_mp3", "BAD APPLE: play SONG.MP3 off the disk and clock the film from it (local only; never ship that cart).") orelse false;
    const gem_engine_new = b.option(bool, "gem_engine", "GEM: the desk mode starts on the GEM 5 engine (default: the old ZigGEM path).") orelse false;

    if (!build_wasm) return;

    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
        .abi = .musl,
    });

    // ----------------------------------------------------------------------
    // Shared modules — the SEAL is enforced here: the open `apps`/`zigos` code
    // reaches the machine ONLY through the `hardware`/`audio_hw` SDK headers
    // (machine/sdk/*), never machine/ source.
    // ----------------------------------------------------------------------
    const sdk_video = b.createModule(.{
        .root_source_file = b.path("machine/sdk/hardware.zig"),
        .target = wasm_target,
        .optimize = optimize,
    });
    const sdk_audio = b.createModule(.{
        .root_source_file = b.path("machine/sdk/audio.zig"),
        .target = wasm_target,
        .optimize = optimize,
    });
    const zigos_mod = b.createModule(.{
        .root_source_file = b.path("libs/zig/zigos.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .imports = &.{.{ .name = "hardware", .module = sdk_video }},
    });
    // TV analogue snow shown while a channel (+/- on the monitor) tunes in; pure,
    // so demo_main owns the plane and this stays natively testable. Its own
    // directory: a module rooted in effects/ would claim files zigos imports.
    const tvnoise_mod = b.createModule(.{
        .root_source_file = b.path("libs/zig/tvnoise/tvnoise.zig"),
        .target = wasm_target,
        .optimize = optimize,
    });
    // The NFO viewer (zigdemo/nfo.zig): pure, no imports of its own; carts reach it as "nfo".
    const nfo_mod = b.createModule(.{
        .root_source_file = b.path("libs/zig/zigdemo/nfo.zig"),
        .target = wasm_target,
        .optimize = optimize,
    });
    // Runtime depackers (Pack-Ice &c). ST files arrive crunched, and opening one
    // is the machine's job, not a build step's.
    // KOS GEMDOS (docs/os/KOS_GEMDOS.md): Fopen & co. over A: and C: in the cart; @import("kos_gemdos").dos().
    // KOS's FAT reader (rom/kos/fat.zig, docs/os/KOS_FAT.md) is its `.fat`: ONE module, since GEMDOS reads
    // through fat.zig too, and a file in two modules of a compilation is an error (every cart parses
    // every scene: the desktop shell's kos_fat and the MP3 player's kos_gemdos met there).
    const kos_gemdos_mod = b.createModule(.{ .root_source_file = b.path("rom/kos/gemdos_cart.zig"), .target = wasm_target, .optimize = optimize });
    const cpu6502_mod = b.createModule(.{ .root_source_file = b.path("libs/zig/players/cpu6502.zig"), .target = wasm_target, .optimize = optimize });
    const depackers_mod = b.createModule(.{
        .root_source_file = b.path("libs/zig/depackers/depackers.zig"),
        .target = wasm_target,
        .optimize = optimize,
    });
    // zg.bard.job's server depacks ZX0 (libs/zig/bard_jobs/server.zig): ZigOS takes the one depackers module.
    zigos_mod.addImport("depackers", depackers_mod);
    // Cart assets that ship ZX0-packed (libs/zig/depackers/zx0.zig, docs/guide/DEPACK.md).
    // zx0pack runs on the HOST at build time, so a packed asset can never drift
    // from its source; a scene reaches it as @import("packed_assets").<name> and
    // depacks it at run time, with the effect chosen here (--fx).
    const zx0pack = b.addExecutable(.{
        .name = "zx0pack",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zx0pack/main.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "zx0_pack", .module = b.createModule(.{
                .root_source_file = b.path("libs/zig/depackers/zx0_pack.zig"),
                .target = b.graph.host,
                .optimize = .ReleaseFast,
            }) }},
        }),
    });
    // Also installed (zig-out/bin/zx0pack) so build.sh can pack every asset and
    // report the ratios (tools/pack_stats.sh).
    b.installArtifact(zx0pack);
    const pack_trsi = b.addRunArtifact(zx0pack);
    pack_trsi.addArgs(&.{ "--fx", "rasters" });
    pack_trsi.addFileArg(b.path("apps/zig/assets/screens/union_intro/trsi_turn.raw"));
    const trsi_zx0 = pack_trsi.addOutputFileArg("trsi_turn.zx0");
    // The Union Demo MULTIFAKE screen depacks behind its own TEX loader panel.
    const pack_multifake = b.addRunArtifact(zx0pack);
    pack_multifake.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_multifake.addFileArg(b.path("apps/zig/assets/screens/union_multifake/loader_multifake.txt"));
    pack_multifake.addFileArg(b.path("apps/zig/assets/screens/union_multifake/multifake.bin"));
    const multifake_zx0 = pack_multifake.addOutputFileArg("union_multifake.zx0");
    // The Union Demo intro's graphics. No effect: nothing loads before the
    // remake's introScreen (main.js:262-265 goes straight to it on a black canvas).
    const pack_intro = b.addRunArtifact(zx0pack);
    pack_intro.addFileArg(b.path("apps/zig/assets/screens/union_demo_intro/intro.bin"));
    const intro_zx0 = pack_intro.addOutputFileArg("union_demo_intro.zx0");
    // The Union Demo main menu's graphics depack behind ONE TEX panel, before the
    // street on every entry (the remake's mainMenuLoader, main.js:347): the Union
    // Demo's first loader text, The Carebears' credits (demoloader.js; Matt, 2026-10-24:
    // one intro screen, with the TCB text). menuloader.js's own text is
    // apps/zig/assets/screens/union_demo/loader_main_menu.txt.
    const pack_menu = b.addRunArtifact(zx0pack);
    pack_menu.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_menu.addFileArg(b.path("apps/zig/assets/screens/union_demo_intro/loader_demo.txt"));
    pack_menu.addFileArg(b.path("apps/zig/assets/screens/union_demo/menu_assets.bin"));
    const menu_zx0 = pack_menu.addOutputFileArg("union_demo_menu.zx0");
    // The Union Demo hidden screen: its picture and mice depack behind the TEX
    // loader panel of screens/textracker/loader.js.
    const pack_textracker = b.addRunArtifact(zx0pack);
    pack_textracker.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_textracker.addFileArg(b.path("apps/zig/assets/screens/union_textracker/loader_textracker.txt"));
    pack_textracker.addFileArg(b.path("apps/zig/assets/screens/union_textracker/screen.raw"));
    const textracker_zx0 = pack_textracker.addOutputFileArg("union_textracker.zx0");
    // The Union Demo DELTA FORCE screen: its pictures and font depack behind
    // the TEX loader panel of screens/deltaforce/loader.js.
    const pack_deltaforce = b.addRunArtifact(zx0pack);
    pack_deltaforce.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_deltaforce.addFileArg(b.path("apps/zig/assets/screens/union_deltaforce/loader_deltaforce.txt"));
    pack_deltaforce.addFileArg(b.path("apps/zig/assets/screens/union_deltaforce/deltaforce.bin"));
    const deltaforce_zx0 = pack_deltaforce.addOutputFileArg("union_deltaforce.zx0");
    // The Union Demo TEX COPIER: display, font, textures and raster colours depack
    // behind the TEX loader panel of screens/texcopier/loader.js.
    const pack_texcopier = b.addRunArtifact(zx0pack);
    pack_texcopier.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_texcopier.addFileArg(b.path("apps/zig/assets/screens/union_texcopier/loader_texcopier.txt"));
    pack_texcopier.addFileArg(b.path("apps/zig/assets/screens/union_texcopier/texcopier.bin"));
    const texcopier_zx0 = pack_texcopier.addOutputFileArg("union_texcopier.zx0");
    // The Union Demo TNT3 vector screen: stars and font behind screens/tnt3/loader.js's panel.
    const pack_tnt3 = b.addRunArtifact(zx0pack);
    pack_tnt3.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_tnt3.addFileArg(b.path("apps/zig/assets/screens/union_tnt3/loader_tnt3.txt"));
    pack_tnt3.addFileArg(b.path("apps/zig/assets/screens/union_tnt3/tnt3.bin"));
    const tnt3_zx0 = pack_tnt3.addOutputFileArg("union_tnt3.zx0");
    // The Union Demo LEVEL 16 FULLSCREEN, behind screens/L16/loader.js's panel.
    const pack_l16 = b.addRunArtifact(zx0pack);
    pack_l16.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_l16.addFileArg(b.path("apps/zig/assets/screens/union_l16/loader_l16.txt"));
    pack_l16.addFileArg(b.path("apps/zig/assets/screens/union_l16/l16.bin"));
    const l16_zx0 = pack_l16.addOutputFileArg("union_l16.zx0");
    // The Union Demo TNT1 Starballs: logo, font and ball sheets behind screens/tnt1/loader.js's panel.
    const pack_tnt1 = b.addRunArtifact(zx0pack);
    pack_tnt1.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_tnt1.addFileArg(b.path("apps/zig/assets/screens/union_tnt1/loader_tnt1.txt"));
    pack_tnt1.addFileArg(b.path("apps/zig/assets/screens/union_tnt1/tnt1.bin"));
    const tnt1_zx0 = pack_tnt1.addOutputFileArg("union_tnt1.zx0");
    // The Union Demo REPS screen depacks behind its own TEX loader panel.
    const pack_reps = b.addRunArtifact(zx0pack);
    pack_reps.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_reps.addFileArg(b.path("apps/zig/assets/screens/union_reps/loader_reps.txt"));
    pack_reps.addFileArg(b.path("apps/zig/assets/screens/union_reps/reps.bin"));
    const reps_zx0 = pack_reps.addOutputFileArg("union_reps.zx0");
    // The Union Demo TNT2 screen depacks behind screens/tnt2/loader.js's panel.
    const pack_tnt2 = b.addRunArtifact(zx0pack);
    pack_tnt2.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_tnt2.addFileArg(b.path("apps/zig/assets/screens/union_tnt2/loader_tnt2.txt"));
    pack_tnt2.addFileArg(b.path("apps/zig/assets/screens/union_tnt2/tnt2.bin"));
    const tnt2_zx0 = pack_tnt2.addOutputFileArg("union_tnt2.zx0");
    // The Union Demo TCB1 BEAT DIS: both versions' pictures behind screens/beatdis/loader.js's panel.
    const pack_beatdis = b.addRunArtifact(zx0pack);
    pack_beatdis.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_beatdis.addFileArg(b.path("apps/zig/assets/screens/union_beatdis/loader_beatdis.txt"));
    pack_beatdis.addFileArg(b.path("apps/zig/assets/screens/union_beatdis/beatdis.bin"));
    const beatdis_zx0 = pack_beatdis.addOutputFileArg("union_beatdis.zx0");
    // The Union Demo TCB2 WOW!-SCROLLER: behind screens/superscroller/loader.js's panel.
    const pack_superscroller = b.addRunArtifact(zx0pack);
    pack_superscroller.addArgs(&.{ "--fx", "tex_loader", "--panel" });
    pack_superscroller.addFileArg(b.path("apps/zig/assets/screens/union_superscroller/loader_superscroller.txt"));
    pack_superscroller.addFileArg(b.path("apps/zig/assets/screens/union_superscroller/superscroller.bin"));
    const superscroller_zx0 = pack_superscroller.addOutputFileArg("union_superscroller.zx0");
    // THE REPLICANTS / Emlyn Hughes: the big logo and the font. 769,580 bytes
    // pack to 17,862, so the cart embeds the packed form and depacks in init().
    const pack_emlyn = b.addRunArtifact(zx0pack);
    pack_emlyn.addFileArg(b.path("apps/zig/assets/screens/replicants_emlyn/emlyn.bin"));
    const emlyn_zx0 = pack_emlyn.addOutputFileArg("replicants_emlyn.zx0");
    // THE SILENTS / HYBRID GLENZ (CODEF 417): logo + font + 3 text overlays.
    const pack_tsl = b.addRunArtifact(zx0pack);
    pack_tsl.addFileArg(b.path("apps/zig/assets/screens/tsl_hybridglenz/tsl.bin"));
    const tsl_zx0 = pack_tsl.addOutputFileArg("tsl_hybridglenz.zx0");
    // SUPPLEX / FS2 (CODEF 525): the 400x280 background. 73 KB of it is one
    // black run, which as a raw @embedFile was that many zeros in the cart.
    const pack_supplex = b.addRunArtifact(zx0pack);
    pack_supplex.addFileArg(b.path("apps/zig/assets/screens/supplex_fs2/main.raw"));
    const supplex_zx0 = pack_supplex.addOutputFileArg("supplex_fs2_main.zx0");
    const packed_files = b.addWriteFiles();
    // SWEDISH NEW YEAR: the menu's picture and font (CODEF 295) and the three parts
    // as the disk's loader reads them (SYNC, TCB, OMEGA), one blob each. The
    // scene depacks only the part on screen's set, into one working buffer
    // (apps/zig/scenes/swedish_newyear/assets.zig names the sets).
    const SWEDISH = [_][]const u8{ "main", "font7", "block", "sync_part", "tcb_part", "omega_part" };
    var swedish_decl: []const u8 = "pub const swedish_newyear = struct {\n";
    for (SWEDISH) |name| {
        const file = b.fmt("swedish_newyear_{s}.zx0", .{name});
        const pack_swe = b.addRunArtifact(zx0pack);
        pack_swe.addFileArg(b.path(b.fmt("apps/zig/assets/screens/swedish_newyear/{s}.raw", .{name})));
        _ = packed_files.addCopyFile(pack_swe.addOutputFileArg(file), file);
        swedish_decl = b.fmt("{s}    pub const {s} = @embedFile(\"{s}\");\n", .{ swedish_decl, name, file });
    }
    swedish_decl = b.fmt("{s}}};\n", .{swedish_decl});
    // SWEDISH NEW YEAR 89-90 (cart 81): the parts as the disk's loader leaves
    // them, one blob each; the scene depacks the part on screen into one buffer
    // (apps/zig/scenes/snyd_90/assets.zig names the sets).
    const SNYD90 = [_][]const u8{ "menu", "intro_spu", "f1", "f2", "f3", "f4", "f5", "f6" };
    var snyd90_decl: []const u8 = "pub const snyd_90 = struct {\n";
    for (SNYD90) |name| {
        const file = b.fmt("snyd_90_{s}.zx0", .{name});
        const pack_snyd = b.addRunArtifact(zx0pack);
        pack_snyd.addFileArg(b.path(b.fmt("apps/zig/assets/screens/snyd_90/{s}.raw", .{name})));
        _ = packed_files.addCopyFile(pack_snyd.addOutputFileArg(file), file);
        snyd90_decl = b.fmt("{s}    pub const {s} = @embedFile(\"{s}\");\n", .{ snyd90_decl, name, file });
    }
    snyd90_decl = b.fmt("{s}}};\n", .{snyd90_decl});
    // NAOS / THE NITROWAVE DEMO: the programs as the disk holds them, one blob
    // each, depacked into the one part memory at the address each runs from
    // (apps/zig/scenes/naos_nitrowave/assets.zig names them).
    const NAOS = [_][]const u8{ "menu", "bspr", "dam", "ric" };
    var naos_decl: []const u8 = "pub const naos_nitrowave = struct {\n";
    for (NAOS) |name| {
        const file = b.fmt("naos_nitrowave_{s}.zx0", .{name});
        const pack_naos = b.addRunArtifact(zx0pack);
        pack_naos.addFileArg(b.path(b.fmt("apps/zig/assets/screens/naos_nitrowave/{s}.bin", .{name})));
        _ = packed_files.addCopyFile(pack_naos.addOutputFileArg(file), file);
        naos_decl = b.fmt("{s}    pub const {s} = @embedFile(\"{s}\");\n", .{ naos_decl, name, file });
    }
    naos_decl = b.fmt("{s}}};\n", .{naos_decl});
    // COPRO (cart 130): the TEX NEO SHOW's five pictures (320x200, a byte a pixel, 16 colours), packed here
    // and depacked on BARD while the one before shows (zg.bard.job: apps/zig/scenes/copro/slides.zig).
    const COPRO = [_][]const u8{ "dragon", "midearth", "moreta", "porsche", "tut_ench" };
    var copro_decl: []const u8 = "pub const copro = [_][]const u8{\n";
    for (COPRO) |name| {
        const file = b.fmt("copro_{s}.zx0", .{name});
        const pack_copro = b.addRunArtifact(zx0pack);
        pack_copro.addFileArg(b.path(b.fmt("apps/zig/assets/screens/tex_neoshow/{s}.raw", .{name})));
        _ = packed_files.addCopyFile(pack_copro.addOutputFileArg(file), file);
        copro_decl = b.fmt("{s}    @embedFile(\"{s}\"),\n", .{ copro_decl, file });
    }
    copro_decl = b.fmt("{s}}};\n", .{copro_decl});
    _ = packed_files.addCopyFile(trsi_zx0, "trsi_turn.zx0");
    _ = packed_files.addCopyFile(multifake_zx0, "union_multifake.zx0");
    _ = packed_files.addCopyFile(textracker_zx0, "union_textracker.zx0");
    _ = packed_files.addCopyFile(intro_zx0, "union_demo_intro.zx0");
    _ = packed_files.addCopyFile(menu_zx0, "union_demo_menu.zx0");
    _ = packed_files.addCopyFile(deltaforce_zx0, "union_deltaforce.zx0");
    _ = packed_files.addCopyFile(texcopier_zx0, "union_texcopier.zx0");
    _ = packed_files.addCopyFile(tnt3_zx0, "union_tnt3.zx0");
    _ = packed_files.addCopyFile(l16_zx0, "union_l16.zx0");
    _ = packed_files.addCopyFile(tnt1_zx0, "union_tnt1.zx0");
    _ = packed_files.addCopyFile(reps_zx0, "union_reps.zx0");
    _ = packed_files.addCopyFile(tnt2_zx0, "union_tnt2.zx0");
    _ = packed_files.addCopyFile(beatdis_zx0, "union_beatdis.zx0");
    _ = packed_files.addCopyFile(superscroller_zx0, "union_superscroller.zx0");
    _ = packed_files.addCopyFile(emlyn_zx0, "replicants_emlyn.zx0");
    _ = packed_files.addCopyFile(tsl_zx0, "tsl_hybridglenz.zx0");
    _ = packed_files.addCopyFile(supplex_zx0, "supplex_fs2_main.zx0");
    // ANIMA's tables (logo, font, tunnel map and texture...), BUILT by a host
    // tool beside the scene (apps/zig/scenes/anima/gen_anima.zig): Zig's
    // compile-time interpreter took minutes for ~100K pixels, the host
    // milliseconds. It writes the .bin files and the module that embeds them,
    // so a new table needs no change here. Not packed: the cart reads them
    // (and CHISEL blits them) straight out of its RAM.
    const gen_anima = b.addExecutable(.{
        .name = "gen_anima",
        .root_module = b.createModule(.{
            .root_source_file = b.path("apps/zig/scenes/anima/gen_anima.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseFast,
        }),
    });
    const run_anima = b.addRunArtifact(gen_anima);
    run_anima.addFileArg(b.path("apps/zig/assets/fonts/font16.raw"));
    const anima_dir = run_anima.addOutputDirectoryArg("anima_art");
    const anima_art_mod = b.createModule(.{
        .root_source_file = anima_dir.path(b, "anima_art.zig"),
        .target = wasm_target,
        .optimize = optimize,
    });
    // MPP TRUECOLOR's gallery: one blob per picture and mode (tools/mpp_convert.py).
    // Unpacked they overflow the cart window, so the scene depacks only the one on
    // screen. MPP_PICTURES follows the converter's PICTURES list.
    const MPP_PICTURES = 5;
    const MPP_MODES = 3;
    var mpp_decl: []const u8 = "pub const mpp_truecolor = [_][3][]const u8{\n";
    for (0..MPP_PICTURES) |p| {
        mpp_decl = b.fmt("{s}    .{{", .{mpp_decl});
        for (1..MPP_MODES + 1) |m| {
            const name = b.fmt("mpp_p{d}_m{d}.zx0", .{ p, m });
            const pack_mpp = b.addRunArtifact(zx0pack);
            pack_mpp.addFileArg(b.path(b.fmt("apps/zig/assets/screens/mpp_truecolor/p{d}_m{d}.bin", .{ p, m })));
            _ = packed_files.addCopyFile(pack_mpp.addOutputFileArg(name), name);
            mpp_decl = b.fmt("{s} @embedFile(\"{s}\"),", .{ mpp_decl, name });
        }
        mpp_decl = b.fmt("{s} }},\n", .{mpp_decl});
    }
    const packed_assets_mod = b.createModule(.{
        .root_source_file = packed_files.add("packed_assets.zig", b.fmt(
            \\// Generated by build.zig: ZX0-packed cart assets.
            \\pub const trsi_turn = @embedFile("trsi_turn.zx0");
            \\pub const union_multifake = @embedFile("union_multifake.zx0");
            \\pub const union_textracker = @embedFile("union_textracker.zx0");
            \\pub const union_demo_intro = @embedFile("union_demo_intro.zx0");
            \\pub const union_demo_menu = @embedFile("union_demo_menu.zx0");
            \\pub const union_deltaforce = @embedFile("union_deltaforce.zx0");
            \\pub const union_texcopier = @embedFile("union_texcopier.zx0");
            \\pub const union_tnt3 = @embedFile("union_tnt3.zx0");
            \\pub const union_l16 = @embedFile("union_l16.zx0");
            \\pub const union_tnt1 = @embedFile("union_tnt1.zx0");
            \\pub const union_reps = @embedFile("union_reps.zx0");
            \\pub const union_tnt2 = @embedFile("union_tnt2.zx0");
            \\pub const union_beatdis = @embedFile("union_beatdis.zx0");
            \\pub const union_superscroller = @embedFile("union_superscroller.zx0");
            \\pub const replicants_emlyn = @embedFile("replicants_emlyn.zx0");
            \\pub const tsl_hybridglenz = @embedFile("tsl_hybridglenz.zx0");
            \\pub const supplex_fs2_main = @embedFile("supplex_fs2_main.zx0");
            \\{s}{s}{s}{s}{s}}};
            \\
        , .{ swedish_decl, snyd90_decl, naos_decl, copro_decl, mpp_decl })),
        .target = wasm_target,
        .optimize = optimize,
    });
    // The klystrack (.kt) core is BARD's heaviest player per sample: its own module, built for
    // speed where the release build is for size (ReleaseSmall leaves its per-sample helpers as
    // calls; libs/zig/players/kt_core.zig). The bytes it renders are the same either way.
    const kt_core_mod = b.createModule(.{
        .root_source_file = b.path("libs/zig/players/kt_core.zig"),
        .target = wasm_target,
        .optimize = if (optimize == .ReleaseSmall) .ReleaseFast else optimize,
    });
    if (keep_names) kt_core_mod.strip = false;
    const players_mod = b.createModule(.{
        .root_source_file = b.path("libs/zig/players/players.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "audio_hw", .module = sdk_audio },
            .{ .name = "depackers", .module = depackers_mod },
            .{ .name = "kt_core", .module = kt_core_mod },
        },
    });
    // The SNDH player needs a 68000, because an SNDH IS 68000 code: Musashi runs
    // it and libs/zig/players/sndh_player.zig traps its PSG writes to the sealed
    // YM chip. Musashi's opcode table is machine-generated, so m68kmake is built
    // for the HOST and run here rather than checking 800 KB of C into the repo.
    addMusashi(b, players_mod);
    // The MP3 player's decoder: pvmp3 (Apache-2.0, libs/c/pvmp3/README.md), integer C++.
    addPvmp3(b, players_mod);
    // rom/ — reference system software (GEM). Linked into rom.wasm (rom_chip
    // below), NOT into carts: a cart gets rom_sdk, the flat ABI header.
    // One converted asset set for the GEM ROM code and KOS's POST (rom/kos/kos.zig: the boot logo).
    const gem_assets_mod = gemAssets(b, gem_assets_dir, gem_trees_dir, wasm_target, optimize);
    const gem_opts = b.addOptions();
    gem_opts.addOption(bool, "engine_default", gem_engine_new);
    const rom_mod = b.createModule(.{
        .root_source_file = b.path("rom/rom.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zigos", .module = zigos_mod },
            .{ .name = "hardware", .module = sdk_video },
            .{ .name = "gem_assets", .module = gem_assets_mod },
            .{ .name = "gem_opts", .module = gem_opts.createModule() },
        },
    });
    // rom/sdk/ — the FLAT, app-facing ROM ABI. Apps import this as `rom_sdk`; only
    // numbers cross its entry points, which is what lets the bodies live in
    // rom.wasm (see rom_chip below) and lets a C or Rust app call GEM.
    const rom_sdk_mod = b.createModule(.{
        .root_source_file = b.path("rom/sdk/rom.zig"),
        .target = wasm_target,
        .optimize = optimize,
        // NO `rom` import: this is a pure header of `extern` declarations now, and
        // an app that linked the ROM's internals would defeat the whole split.
        .imports = &.{
            .{ .name = "zigos", .module = zigos_mod },
            .{ .name = "hardware", .module = sdk_video },
        },
    });

    // machine/boot.zig — the boot ROM (POST screen). Machine firmware: depends ONLY
    // on the HW ABI, no libs. Linked into rom.wasm, which draws
    // KOS's POST with it (rom/kos/kos.zig), and still into every cart, whose own
    // copy no host shows any more (each calls skipBoot after the ROM's POST).
    const boot_rom_mod = b.createModule(.{
        .root_source_file = b.path("machine/boot.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .imports = &.{.{ .name = "hardware", .module = sdk_video }},
    });

    // rom.wasm — the ROM CHIP. Its own module, its own RAM window above the video
    // region, linked against the sealed HW ABI exactly like a cart. It exports the
    // flat ABI declared in rom/sdk/rom.zig; the host wires an app's env to it.
    const rom_chip = b.addExecutable(.{
        .name = "rom",
        .root_module = b.createModule(.{
            .root_source_file = b.path("rom/rom_main.zig"),
            .target = wasm_target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zigos", .module = zigos_mod },
                .{ .name = "rom", .module = rom_mod },
                .{ .name = "hardware", .module = sdk_video },
                // romDepack: a disk's cart is stored ZX0-packed and the ROM unpacks it.
                .{ .name = "depackers", .module = depackers_mod },
                .{ .name = "boot_rom", .module = boot_rom_mod }, // KOS's POST (rom/kos/kos.zig)
                .{ .name = "gem_assets", .module = gem_assets_mod }, // the POST's TOS look with a local set
                // The system table's version for the POST banner, read from fpga/cycles/sys_abi.txt at compile time.
                .{ .name = "sys_abi_version", .module = b.createModule(.{ .root_source_file = b.path("fpga/cycles/sys_abi_version.zig"), .target = wasm_target, .optimize = optimize }) },
                // ZM-X v1's twins exported for every host (rom/zmx_exports.zig): the spec itself.
                .{ .name = "zmx", .module = b.createModule(.{
                    .root_source_file = b.path("libs/zig/zmx.zig"),
                    .target = wasm_target,
                    .optimize = optimize,
                }) },
            },
        }),
    });
    if (keep_names) rom_chip.root_module.strip = false;
    rom_chip.entry = .disabled;
    rom_chip.rdynamic = true;
    rom_chip.import_memory = true;
    rom_chip.stack_size = rom_stack;
    rom_chip.initial_memory = video_shared_bytes;
    rom_chip.max_memory = video_shared_bytes;
    rom_chip.global_base = rom_global_base;
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(
        rom_chip.getEmittedBin(), .{ .custom = "../site" }, "rom.wasm").step);

    const sealed_step = b.step("sealed", "Compiles the sealed machine + open demo wasm");

    const installTo = struct {
        // dir: "../site" for the machine's chips (the page fetches them from its root),
        // "../site/carts" for carts and boot sectors (relative to the install prefix, zig-out).
        fn add(bld: *std.Build, art: *std.Build.Step.Compile, step: *std.Build.Step, dir: []const u8) void {
            const inst = bld.addInstallArtifact(art, .{ .dest_dir = .{ .override = .{ .custom = dir } } });
            bld.getInstallStep().dependOn(&inst.step);
            step.dependOn(&inst.step);
        }
    }.add;

    // ----------------------------------------------------------------------
    // machine/ — SEALED machine binaries (single module root each; no SDK imports)
    // ----------------------------------------------------------------------
    const machine_video = b.addExecutable(.{
        .name = "machine-video",
        .root_module = b.createModule(.{
            .root_source_file = b.path("machine/machine_video.zig"),
            .target = wasm_target,
            .optimize = optimize,
        }),
    });
    machine_video.entry = .disabled;
    machine_video.rdynamic = true;
    machine_video.import_memory = true;
    machine_video.stack_size = machine_stack;
    machine_video.initial_memory = video_shared_bytes;
    machine_video.max_memory = video_shared_bytes;
    installTo(b, machine_video, sealed_step, "../site");

    const machine_audio = b.addExecutable(.{
        .name = "machine-audio",
        .root_module = b.createModule(.{
            .root_source_file = b.path("machine/machine_audio.zig"),
            .target = wasm_target,
            .optimize = optimize,
        }),
    });
    machine_audio.entry = .disabled;
    machine_audio.rdynamic = true;
    machine_audio.import_memory = true;
    machine_audio.stack_size = machine_stack;
    machine_audio.initial_memory = audio_bytes;
    machine_audio.max_memory = audio_bytes;
    addCrsid(b, machine_audio.root_module);
    addAyumi(b, machine_audio.root_module);
    addVgm(b, machine_audio.root_module);
    installTo(b, machine_audio, sealed_step, "../site");

    // site/kos-cfs.wasm: KFS, C:'s writer where C: is an image (the page, node's harnesses; the
    // native host wasm2c's it). KOS GEMDOS's writes, docs/os/KOS_GEMDOS.md §7. Memory of its own.
    const kos_cfs = b.addExecutable(.{
        .name = "kos-cfs",
        .root_module = b.createModule(.{
            .root_source_file = b.path("rom/kos/kfs_wasm.zig"),
            .target = wasm_target,
            .optimize = .ReleaseSmall,
        }),
    });
    kos_cfs.entry = .disabled;
    kos_cfs.rdynamic = true;
    installTo(b, kos_cfs, sealed_step, "../site");

    // ----------------------------------------------------------------------
    // apps/zig/ — OPEN coder binaries (import zigos / rom / players / audio_hw)
    // ----------------------------------------------------------------------
    // Cartridge matrix: the menu launcher (demo.wasm) + one cart per scene
    // (demo-<tag>.wasm). Each shares apps/zig/demo_main.zig; its `cart` module is
    // the scene (or the menu), whose entry demo_main auto-detects. Keep in sync
    // with apps/zig/scenes/catalog.zig (menu list) and tools/pack_floppies.sh.
    // Cart names, index-aligned with the switch in apps/zig/cart.zig and the tags
    // in apps/zig/scenes/catalog.zig. Index 0 is the menu launcher (demo.wasm).
    // An "" entry EXCLUDES a cart from the build (the index is kept, so it stays
    // aligned with cart.zig and catalog.zig). 81 and 82 are reserved on this
    // branch for sibling carts landing separately.
    const cart_names = [_][]const u8{
        "demo",              "demo-union_intro",
        "", // 2 — was demo-union_main: its main screen runs at the end of union_intro (Matt, 2026-10-23)
        "demo-music",
        "demo-blitter",      "demo-scroll",      "demo-obj",        "demo-gem",
        "demo-st_replay",    "demo-ancool",      "demo-bladerunners", "demo-dbug",
        "demo-deltaforce",   "demo-deltaforce2", "demo-empire",     "demo-equinox",
        "demo-fallen_angels", "demo-fullscreen", "demo-ics",        "demo-leonard",
        "demo-maxi",         "demo-medium_overscan",
        "demo-res_switch",   "demo-shapes",
        "demo-stcs",         "demo-tex",
        "demo-badflicker", // 26 — overscan trick done wrong (raw pokes, off-column)
        "demo-stream", // 27 — block-streams a sample off the disk
        "demo-noextra", // 28 — NoExtra Team "RASTERS" / DHS compo 2005 (from the original RASTERS.PRG)
        "demo-replicants_dd2", // 29 — Replicants / Double Dragon II (CODEF screen 515)
        "demo-supplex_fs2", // 30 — Supplex / Flight Simulator II NDD (CODEF screen 525)
        "demo-replicants_garfield", // 31 — The Replicants / Garfield (CODEF screen 28)
        "demo-ulm_spoon_distorter", // 32 — ULM / Dark Side of the Spoon, Parallax Distorter (CODEF screen 287)
        "demo-replicants", // 33 — REPS OLD: the pre-CODEF Replicants/Garfield, kept to compare with 31
        "demo-cuddly_starwars", // 34 — The Carebears / Starwars Scroller, Cuddly Demos (CODEF screen 360)
        "demo-replicants_kickoff2", // 35 — The Replicants / Kick Off 2 crack intro (CODEF screen 168)
        "demo-dyno_paradis3", // 36 — Dyno / ParaDis3, Parallax Distorter (CODEF screen 470)
        "demo-mandelbrot", // 37 — the fractal channel from the original gh-page
        "demo-stniccc", // 38 — Oxygene / STNICCC 2000, the polygon flight (scene1.bin stream)
        "demo-tex_neoshow", // 39 — The Exceptions / Super Neo Demo Show (CODEF screen 473)
        "demo-elite_snooker", // 40 — ELITE / Jimmy White Snooker crack intro (CODEF screen 422)
        "demo-union_demo", // 41 — The Union / Union Demo main menu (melonJS remake hub)
        "demo-tutorial", // 42 — docs/guide/TUTORIAL.md: the newcomer's first screen (Zig version)
        "demo-mpp_truecolor", // 43 — truecolor picture via per-line palettes (MPP) and one RGB565 plane (HW 1.15.0)
        "demo-union_multifake", // 44 — The Union Demo / TCB3 MULTIFAKE scroller (melonJS remake)
        "demo-union_textracker", // 45 — The Union Demo hidden screen, TEX's Sample-Mon ST (melonJS remake)
        "", // 46 — was demo-union_intro_screen: the splash now opens union_demo itself (one intro screen, no swap; Matt, 2026-10-23)
        "demo-union_deltaforce", // 47 — The Union Demo / DELTA FORCE Sphericool screen (melonJS remake)
        "demo-union_texcopier", // 48 — The Union Demo / COPIER TEX, TEX's copy program (melonJS remake)
        "demo-union_tnt3", // 49 — The Union Demo / TNT3, the TNT Crew's vector screen (melonJS remake)
        "demo-union_l16", // 50 — The Union Demo / LEVEL 16 FULLSCREEN (melonJS remake)
        "demo-union_tnt1", // 51 — The Union Demo / TNT1, TNT-Crew Starballs (melonJS remake)
        "demo-union_reps", // 52 — The Union Demo / REPS, The Replicants' wobbly sprites (melonJS remake)
        "demo-union_tnt2", // 53 — The Union Demo / TNT2, the TNT-Crew's parallax superscroller (melonJS remake)
        "demo-union_beatdis", // 54 — The Union Demo / TCB1 BEAT DIS, 1 MB and 1/2 MB (melonJS remake)
        "demo-union_superscroller", // 55 — The Union Demo / TCB2 WOW!-SCROLLER (melonJS remake)
        "demo-tutorial_steps", // 56 — tutorial.zig stopped at any step, for site/TUTORIAL.html
        "demo-automation442", // 57 — AUTOMATION CD 442 PART A, the Ghostbusters II menu (CODEF screen 420)
        "demo-big_demo", // 58 — The Exceptions / The B.I.G. Demo jukebox (CODEF screen 23)
        "demo-tlb_spoon", // 59 — THE LOST BOYS / THE TWIDDLE DEMO, ULM Megademo (CODEF screen 122)
        "demo-tcb_colorshock", // 60 — THE CAREBEARS / COLORSHOCK 2, The Cuddly Demos (CODEF screen 172)
        "demo-vex", // 61 — vEctRoniX / VEX 2025, the GTA VI cracktro (ported from the ST binary)
        "demo-replicants_emlyn", // 62 — The Replicants / Emlyn Hughes Intl Soccer cracktro (CODEF screen 17)
        "demo-scrolllab", // 63 — scrolltext distortion lab: ten filters over one text, for picking one
        "demo-tsl_hybridglenz", // 64 — THE SILENTS / HYBRID GLENZ, blitter glenz vectors (CODEF screen 417)
        "demo-polkadots", // 65 — POLKA DOTS: NoNameNo's halftone dot-matrix torus (CODEF screen 81)
        "demo-elite_cfsr", // 66 — ELITE / Challenge Foot Senior crack intro (ported from the ST binary)
        "demo-rno_sodium", // 67 — RNO / SODIUM, Altparty intro (ported from the ST binary)
        "demo-rno_natrium", // 68 — RNO / NATRIUM, 96k intro (ported from the ST binary)
        "demo-dhs_0pxl0reg", // 69 — DHS / (n)0 PIXELS (n)0 REGRETS, zero bitplanes on the BEAM (ported from the ST binary)
        "demo-trsi_transarctica", // 70 — TRSI / TRANSARCTICA Falcon030 cracktro (ported from the Falcon binary)
        "demo-north_south", // 71 — Infogrames / NORTH & SOUTH, the battle, playable (ported from the ST program)
        "demo-joust", // 72 — JOUST, Atari Corp 1986: the game, ported from JOUST.PRG through its reference model
        "demo-tcb_spreadpoint", // 73 — The Carebears / The Spreadpoint Demo (CODEF screen 469)
        "demo-stcs_css3", // 74 — STCS / Tsunoo Rhilty 3rd CSS Convention intro (ported from the ST binary)
        "demo-tcb_weirddream", // 75 — TCB + REPLICANTS / WEIRD DREAM crack intro (CODEF screen 345)
        "demo-swedish_newyear", // 76 — SYNC / AN COOL / TCB / OMEGA, Swedish New Year Demo: menu + 5 screens (CODEF screen 295)
        "demo-gen4_3615", // 77 — ULM / 3615 GEN4 contest screen by The Fate, full overscan (CODEF screen 539)
        "demo-rick_dangerous", // 78 — RICK DANGEROUS, Core Design / Firebird 1989: the game, ported from RICKST.PRG through its reference model
        "demo-skystrike", // 79 — SKYSTRIKE, Shadow Software 1990: the STOS game from Automation Menu Disk 258, ported from its detokenised listing
        "demo-ulm_dsots", // 80 — ULM / THE DARK SIDE OF THE SPOON, the main menu (shazz's melonJS remake): the griffin's walk-around map
        "demo-snyd_90", // 81 — OMEGA / SYNC / TCB, Swedish New Year Demo 89-90: intro, menu, F1..F6 (ported from the disk; F3..F6 best effort)
        "demo-dune_gen4", // 82 — DUNE / GEN4 DEMO 1990: intro, main part, title, menu, F1, F2 (ported from the ST disk)
        "demo-naos_nitrowave", // 83 — NAOS / THE NITROWAVE DEMO: the menu, F2 big sprite, F3 Sapristi (ported from the ST disk)
        "demo-raytrace", // 84 — SDF ray-traced scene, true colour, four maths (Q16.16 / f32 / f64 on ASTROLABE / f64 on ZIGGY, PEREGRINE): the FPGA CPU benchmark
        "", // 85 — was demo-raytrace_f32: its f32 maths is mode 2 of demo-raytrace (Matt, 2026-11-14)
        "demo-sap_test", // 86 — SAP TEST: five ASMA tunes, their own 6502 code on the POKEY, picked from a list
        "demo-fuji_hobbytronic", // 87 — FUJI HOBBYTRONIC: fixed-point 3D Fuji, blitter-filled, HBL rasters, Hobbytronic '92 on the POKEY
        "demo-replicants_emlyn_f32", // 88 — cart 62 booting on its f32 side (F switches either cart live), for the FPU test
        "demo-polkadots_f32", // 89 — cart 65 booting on its f32 side (F switches either cart live), for the FPU test
        "demo-xm_test", // 90 — XM TEST: the minimal XM player screen (one text plane), to hear an XM on the board
        "demo-sysinfo", // 91 — HWAM / SysInfo 8.34 (1992), the ST's system information tool, on this machine (a GEM app on the ROM: pages + speed tests)
        "demo-lockbuster2", // 92 — DMA "INCREDIBLE SHRINKING SPHERE CRACKTRO" (demozoo 79466, the Go re-creation calls it Lockbuster 2): the 1989 intro's six byte-copy scroll engines + title slides (ported from the Go re-creation of the ST binary)
        "demo-kickoff2", // 93 — KICK OFF 2, the friendly: England v Spain, 1P v CPU (ported from the Go re-creation of the multi-game update of Dino Dini's soccer sim)
        "demo-grodan_kvack", // 94 — GRODAN & KVACK KVACK, The Carebears (1989): layered rasters, big/vertical/small scrollers, swinging sprites (ported from the Go re-creation)
        "demo-larcociel5", // 95 — DMA INTRO 5 by Larcociel (demozoo 79464, DMA 1990): the ribbon trail, the perspective glyph raster and the YM-volume Batmen (ported from the Go re-creation)
        "demo-larcociel2", // 96 — DMA INTRO 2 by Larcociel (demozoo 79461, DMA 1990): the animated background band, projected ball trail and slice-stream scrolltext (ported from the Go re-creation)
        "demo-bubblebobble", // 97 — BUBBLE BOBBLE (Firebird 1987, the Atari ST game): BUBBLE.PRG's 68000 code translated to Zig (tools/bubblebobble/st_recomp.py) on a model of the ST it uses; 100 rounds, 1-2 players, the real rasters, the game's own sound driver as an SNDH
        "demo-chonchon", // 98 — DMA "CHONCHON INTRO" (demozoo 79458): the native motion's stars, ring scrollers and warped chrome logo, the YM-volume music meters and the per-line raster (ported from the Go re-creation)
        "demo-ikplus", // 99 — THE REPLICANTS / "INTERNATIONAL KARATE PLUS" (IK+) cracktro: a four-size scrolltext, the logo outline, eight stars and two REAL per-scanline raster bars (ported from the Go re-creation of the ST binary)
        "demo-chonchon2", // 100 — CHONCHON 2, the Go re-creation's sliding panels, two sprite paths, multicoloured ribbon and YM meters, with the produced replacement tracks
        "demo-lockbuster3", // 101 — LOCKBUSTER 3, "Lockbuster DMA" (1989): the letters, panels, two-lane text and YM-volume meters on a 320x240 canvas (go-lockbuster3), the raster on real scanlines and the lower band in the opened bottom border
        "demo-phenomena", // 102 — PHENOMENA intro (Amiga, code Photon, music Firefox): the two text pages, the logo fade, two purple raster bars, the photon drop, the rotating scroller on a cosine and rasta man.mod (ported from CODEF screen 560)
        "demo-mentalhangover", // 103 — MENTAL HANGOVER (Scoopex, Amiga): circular outline text over the mountain, 49-band per-scanline copper raster (ported from the Go re-creation)
        "demo-gnomes", // 104 — THE GNOMES GROUP "BB25" (Buxton Bytes 2025 cracktro intro): the real logo with its sway/shear and colour sweep, the moving raster bars, SpongeBob, the 13 TTY pages, the VU meters and the 32 px scroller (re-ported from the running original, 2026-10-24)
        "demo-hmdfac", // 105 — HMD "Factory Cracktro" (STe, Team Factory tribute): the chrome logo, color0 flash, exact-68k-integer perspective frustum and wave scroller (ported from the depacked original)
        "demo-replicants_arkanoid2", // 106 — The Replicants / Arkanoid II crack intro (CODEF screen 33): name sprites on mycurve, waving bg2-coloured scrolltext
        "demo-anima", // 107 — ANIMA: a new ZigMachine one-screen demo (copper drum through every open border, breathing logo, glenz objects, sine scroller; Tao's Breath 2000)
        "demo-leonard_spirit", // 108 — LEONARD'S SPIRIT: the leonard cart's 312-sprite record redone Leonard's way (generated-code MOVE balls, compile-time tables, one CHISEL clear, one plane), as many balls as one frame holds
        "demo-hippel_musicdisk", // 109 — JOCHEN HIPPEL MUSIC DEMO (Feinbein Software & Supplex, Amiga 1990): the musicdisk's screen from its own copper list (two rotating COLOR00 bars, a 32-column COLOR01 rainbow scrolled a line a frame, the dual-playfield shadow), ten Hippel tunes on keys a..j
        "demo-linebase_test", // 110 — LINE LIST TEST: the STE line list as copper data (HW 1.10.0 LBASE + overscan HSCROLL), the mechanism's proof cart
        "demo-mindwind", // 111 — RESERVOIR GODS / MIND REWIND (EIL 2003, STE): the 280-line list (video counter, HSCROLL, colour 0 a line) on the copper's LBASE, the demo rewinding itself halfway (ported from the depacked original)
        "demo-chisel_v2", // 112 — CHISEL V2: the blitter's HW 1.11.0 ops (AFFINE spans: rotozoom + Mode 7, MAP tunnel, mirrored bobs + collision, IFE area fill), every pixel CHISEL's
        "demo-tc_test", // 113 — TC TEST: the RGB565 true-colour plane (HW 1.15.0): the gamut, a plasma warped by copper LBASE + HSCROLL, palette vs 565, banding gradients, local pictures
        "demo-kt_test", // 114 — KT TEST: one text plane, keys 1-4 ask for the klystrack example songs by name, 5 stops; plays once the BARD .kt player lands
        "demo-ziggy", // 115 — ZIGGY: the cart CPU's showcase: rotozoom (64/128/256 textures) and a voxel landscape drawn by the CPU, ZM-X tex2d/mulsh on or off (same pixels), Mc and cycles a pixel on screen
        "demo-falcon_ays", // 116 — RESERVOIR GODS / ARE YOU SITTING COMFORTABLY? (Falcon 030, 2004): the intro on the true-colour plane, its parts driven by the MOD's 8xx script (the original's data, ripped by tools/falcon_ays_art.py)
        "demo-mp3_player", // 117 — MP3 PLAYER: C:\MUSIC's .MP3 files read through KOS GEMDOS and fed to the sound side's MP3 player (pvmp3 on BARD / the AudioWorklet), on the four Paula channels
        "demo-sid_test", // 118 — SID TEST: a Commodore 64 PSID (HerMiniSID, Hermit) on the .sid player: cRSID, native on BARD, machine-audio.wasm on the page; keys 1-3 by name, as bytes, an RSID refused; 5 stops
        "demo-c64_1988", // 119 — TRISTAR & RED SECTOR INC. / 1988 (C64, Only Sprites 2021, code Shazz): the eight sprites multiplexed by the original's IRQ chains, replayed on a VIC-II sprite model (data ripped by tools/c64_1988_rip.py)
        "demo-c64_transmission64", // 120 — PADUA / TRANSMISSION64 INVITATION (C64, 2021): rings over the boot screen, the radio logo, the dots and the info panel, on a VIC-II model fed the original's IRQ chains (data ripped by tools/c64_transmission64_rip.py)
        "", // 121: reserved (taken by unmerged branches, lead 8 Nov)
        "", // 122: reserved (taken by unmerged branches, lead 8 Nov)
        "demo-erfurt_menu", // 123 — ATARI SCENE COLLECTIVE / THE ERFURT MEGADEMO menu (ST/STE 2026): the drum menu, real colour-0 rainbows, from the original disks
        "demo-bard_sid", // 124 — BARD SID: the BARD queue's test cart (zg.bard, table 1.12): the cart writes the SID's registers tick by tick, stamped on its sample clock; raw cRSID plays each at its sample (BARD native, machine-audio.wasm); a mark back each beat flashes the background
        "demo-tri_test", // 125 — TRI TEST: CHISEL TRIANGLE edge cases and a 300-frame stress run, the drawing area hashed on screen against the browser model's (OK / BAD), to compare bitstreams
        "demo-desk_test", // 126 — DESK TEST: the desk mode (HW 1.17.0): plane 0 alone at 640x480 1:1, 256 cells of palette 0, a 1-px checker and frame, text; key 1 desk, key 2 low res
        "demo-notepad", // 127 — NOTEPAD: a GEM program on GEM 5's program API (rom/sdk/aes.zig: a window with every gadget, a menu bar, form_alert, the ITEM SELECTOR), editing C:\*.TXT through KOS GEMDOS; low, medium and the desk
        "demo-gemtest", // 128 — GEMTEST: every GEM 5 component on one disk (windows, menus, dialog objects, form_alert, the ITEM SELECTOR on A: and C:, text, icons, screen modes), the API's gaps shown as "not in the API yet"; docs/os/GEMTEST.md
        "demo-sca_karatekid2", // 129 — SCA THE KARATE KID PART II, the Swiss Cracking Association crack intro (Amiga 1987; CODEF screen 495)
        "demo-copro", // 130 — COPRO: BARD as a coprocessor (zg.bard.job, table 1.24): the cart posts jobs (a ZX0 depack, a 3D morph of 4096 dots, 4096 particles, a CRC-32 of 64 KB) that BARD serves between its audio renders, and two f64 pages on ASTROLABE (hwAstro: a Mandelbrot zoom, a 16x16 LINPACK cloth); the same kernels on ZIGGY for every A/B; an SNDH plays all along
        "demo-kestrel_boot", // 131 — KESTREL BOOT (WINDHOVER): the console's boot screen, a kestrel stooping into a dawn sky on the true-colour plane (TC fade), CHISEL AFFINE dive, copper highlight, palette wordmark, a YM call + strummed chord; 4.8 s then black (prototypes/boot_screen/STUDY.md)
        "demo-sb_spike", // 132 — SB SPIKE: Suicide Barbie's heaviest scene (mix3, TBL PSP 2007, MIT) textured on one 8-bit plane: Q16 geometry on ZIGGY, CHISEL AFFINE spans, LOD keys 1-4; data from tools/sb_mix3/convert.py
        "demo-kestramp", // 133 — KESTRAMP: a classic desktop MP3 player's main window (Webamp's layout, MIT, our own pixels) for C:\MUSIC, through the MP3 PLAYER's reader and the sound side's decoder
        "", // 134: reserved (spike/rift-* branches, 14 Nov)
        "", // 135: reserved (spike/rift-* branches)
        "", // 136: reserved (spike/rift-* branches)
        "", // 137: reserved (spike/rift-* branches)
        "demo-nfo_viewer", // 138 — NFO VIEWER: the zigdemo NFO / ASCII-art viewer (an Amiga ASCII viewer's look) on the desk plane: a sample NFO painted once into a tall buffer, panned 1 px a step, a fixed prompt bar, keys A/B
        "demo-vgm_test", // 139 — VGM TEST: a Mega Drive VGM (KESTREL FM, our own tune, libs/c/vgm/make_tune.py) on our own YM2612 + SN76489 (libs/c/vgm, MIT): native on BARD, machine-audio.wasm on the page; keys 1-3 by name (.vgm, .vgz) and as bytes, 4 stops; BARD load on screen
        "demo-sidwizard_z", // 140 — SID-WIZARD Z: Hermit's SID-Wizard 1.97 tracker with its UI in native Zig (apps/zig/scenes/sidwizard_z/) and the original 6502 player on libs/zig/players/cpu6502.zig, its SID on BARD; a GEM program beside the C cart "sidwizard" (apps/ports/sidwizard), to compare the two
        "", // 141: reserved (the Rift part agents' local carts, other branches)
        "", // 142: reserved (the Rift part agents' local carts, other branches)
        "", // 143: reserved (the Rift part agents' local carts, other branches)
        "", // 144: reserved (the Rift part agents' local carts, other branches)
        "", // 145: reserved (the Rift part agents' local carts, other branches)
        "", // 146: reserved (the Rift part agents' local carts, other branches)
        "", // 147: reserved (the Rift part agents' local carts, other branches)
        "", // 148: reserved (the Rift part agents' local carts, other branches)
        "", // 149: reserved (the Rift part agents' local carts, other branches)
        "", // 150: reserved (the Rift part agents' local carts, other branches)
        "", // 151: reserved (the Rift part agents' local carts, other branches)
        "", // 152: reserved (the Rift part agents' local carts, other branches)
        "", // 153: reserved (the Rift part agents' local carts, other branches)
        "", // 154: reserved (the Rift part agents' local carts, other branches)
        "", // 155: reserved (the Rift part agents' local carts, other branches)
        "", // 156: reserved (the Rift part agents' local carts, other branches)
        "", // 157: reserved (the Rift part agents' local carts, other branches)
        "", // 158: reserved (the Rift part agents' local carts, other branches)
        "", // 159: reserved (the Rift part agents' local carts, other branches)
        "demo-racer", // 160 — RACER (R82 Kestrel Racing M1): the renderer spike, an original flat-shaded racer (freds72's MIT PICO-8 engine, our own track), Q16 + mulsh on ZIGGY, CPU spans vs CHISEL AFFINE fill, benchmark lap v0
        "demo-aurora_boot", // 161 — AURORA BOOT (R89): the KESTREL boot screen glass plays at power-on: a night photo over the WHOLE 400x280 raster (true-colour FULL + an overscan star plane opened by a copper FLICK), a baked aurora added from change masks streamed off the disk, every star flying into a wireframe falcon, a CC0 pad; all computed offline (tools/boot/aurora_bake.py, docs/boot/AURORA_BOOT.md)
        "", // 162: retired (aurora boot variant B, compared on the board 25 Nov, dropped when G became the boot, docs/boot/AURORA_BOOT.md)
        "", // 163: retired (aurora boot variant C, dropped)
        "", // 164: retired (aurora boot variant D, dropped)
        "", // 165: retired (aurora boot variant E, dropped)
        "demo-badapple", // 166 — BAD APPLE!! (R90): a 1-bit film as row-transition span edits, ZX0 blocks streamed off the disk (our synthetic test film on the shelf; the real film and song are a local build)
        "demo-badapple_tiles", // 167 (was aurora boot variant F, dropped) — BAD APPLE!! TILES (R91): the same film as a per-block 8x8 tile dictionary, only the changed slots a frame, ZX0 blocks off the disk (synthetic test film on the shelf)
        "demo-badapple_poly", // 168 (was aurora boot variant G, retired) — BAD APPLE!! POLYGONS (R92): the same film as traced, simplified contours filled even-odd each frame, ZX0 blocks off the disk (synthetic test film on the shelf)
        "demo-aurora_boot_peregrine", // 169 (was aurora boot variant H, retired 27 Nov) — AURORA BOOT PEREGRINE (R94): cart 161's player and film for the PEREGRINE board (Zynq 7020): the lab's STOOPING falcon and the name "Peregrine", the sky, aurora, sound and timing KESTREL's (tools/boot/aurora_bake.py --bird peregrine, docs/boot/AURORA_BOOT.md "PEREGRINE")
        "demo-planes_lab", // 170 — PLANES LAB (R100): a test cart for what each enabled FRESCO plane costs: 0-4 planes, each normal / overscan / true colour 320x200 / 400x280, redrawn static / every line / a band, a copper or CPU HBL raster, a CPU busy loop; glass F11 / Shift+F11 read the cost
    };
    for (cart_names, 0..) |name, idx| {
        if (name.len == 0) continue; // excluded cart (see note above)
        const cart_opts = b.addOptions();
        cart_opts.addOption(usize, "index", idx);
        cart_opts.addOption(bool, "racer_music", racer_music);
        cart_opts.addOption(bool, "badapple_music", badapple_music);
        cart_opts.addOption(bool, "badapple_mp3", badapple_mp3);
        const cart_mod = b.createModule(.{
            .root_source_file = b.path("apps/zig/cart.zig"),
            .target = wasm_target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zigos", .module = zigos_mod },
                // NO `rom`: a cart links the ROM's flat ABI header, never its
                // internals — those live in rom.wasm now. Handing rom_mod to carts
                // made the separation a convention that one @import("rom") could
                // silently undo, re-linking the whole toolkit into that cart.
                .{ .name = "rom_sdk", .module = rom_sdk_mod },
                // The HW ABI header (not machine source) — lets a scene poke sealed
                // registers directly, ST-style (e.g. scenes/badflicker.zig).
                .{ .name = "hardware", .module = sdk_video },
                .{ .name = "cart_opts", .module = cart_opts.createModule() },
                // Run-time depackers + the assets build.zig packs (see zx0pack above).
                .{ .name = "depackers", .module = depackers_mod },
                .{ .name = "packed_assets", .module = packed_assets_mod },
                .{ .name = "anima_art", .module = anima_art_mod }, // ANIMA's generated tables
                .{ .name = "kos_gemdos", .module = kos_gemdos_mod }, // KOS GEMDOS (docs/os/KOS_GEMDOS.md): no cart pays unless it imports it
                .{ .name = "nfo", .module = nfo_mod }, // zigdemo's NFO viewer: pure, a cart pays only for what it uses
                .{ .name = "cpu6502", .module = cpu6502_mod }, // the 6502 (SAP player, SID-WIZARD Z's SID-Wizard player): a cart pays only if it imports it
            },
        });
        if (std.mem.eql(u8, name, "demo-tc_test")) cart_mod.addImport("tc_art", tcArt(b, tc_art_dir, wasm_target, optimize));
        if (std.mem.eql(u8, name, "demo-aurora_boot")) cart_mod.addImport("aurora_art", b.createModule(.{ .root_source_file = b.path("apps/zig/assets/screens/aurora_boot/aurora_art.zig"), .target = wasm_target, .optimize = optimize })); // the baked data
        if (std.mem.eql(u8, name, "demo-aurora_boot_peregrine")) cart_mod.addImport("aurora_art", b.createModule(.{ .root_source_file = b.path("apps/zig/assets/screens/aurora_boot/aurora_art_peregrine.zig"), .target = wasm_target, .optimize = optimize })); // the PEREGRINE bird + name, KESTREL's sky/aurora/sound
        if (std.mem.eql(u8, name, "demo-falcon_ays")) cart_mod.addImport("ays_art", b.createModule(.{ .root_source_file = b.path("apps/zig/assets/screens/falcon_ays/ays_art.zig"), .target = wasm_target, .optimize = optimize })); // the tables tools/falcon_ays_art.py ripped
        const exe = b.addExecutable(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path("apps/zig/demo_main.zig"),
                .target = wasm_target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "zigos", .module = zigos_mod },
                    .{ .name = "rom_sdk", .module = rom_sdk_mod }, // the ABI, not the ROM
                    .{ .name = "boot_rom", .module = boot_rom_mod },
                    .{ .name = "cart", .module = cart_mod },
                    .{ .name = "tvnoise", .module = tvnoise_mod },
                },
            }),
        });
        if (keep_names) exe.root_module.strip = false;
        exe.entry = .disabled;
        exe.rdynamic = true;
        exe.import_memory = true;
        exe.stack_size = demo_stack;
        exe.initial_memory = video_shared_bytes;
        exe.max_memory = video_shared_bytes;
        exe.global_base = demo_global_base;
        installTo(b, exe, sealed_step, "../site/carts");
    }

    // Executable boot-sector programs (ZigCart format v2): bare wasm — no ZigOS/ROM,
    // they poke the sealed video ABI directly and must stay tiny (≤ 1 KB boot sector).
    // Packed into a disk's block 0 by mkdisk (which tunes the $1234 checksum word).
    // A GENERIC boot program lives in apps/zig/boot/; one that talks about a
    // particular screen's keys lives with that screen, so the source path is
    // spelled out here rather than derived from the name.
    const boot_progs = [_]struct { name: []const u8, src: []const u8 }{
        .{ .name = "novirus", .src = "apps/zig/boot/novirus.zig" },
        .{ .name = "sdl", .src = "apps/zig/boot/sdl.zig" },
        .{ .name = "replicants_emlyn", .src = "apps/zig/scenes/replicants_emlyn/boot.zig" },
    };
    for (boot_progs) |bp| {
        const exe = b.addExecutable(.{
            .name = b.fmt("boot-{s}", .{bp.name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(bp.src),
                .target = wasm_target,
                .optimize = optimize,
                .imports = &.{.{ .name = "hardware", .module = sdk_video }},
            }),
        });
        exe.entry = .disabled;
        exe.rdynamic = true;
        exe.import_memory = true;
        exe.stack_size = demo_stack;
        exe.initial_memory = video_shared_bytes;
        exe.max_memory = video_shared_bytes;
        exe.global_base = demo_global_base;
        installTo(b, exe, sealed_step, "../site/carts");
    }

    const demo_audio = b.addExecutable(.{
        .name = "demo-audio",
        .root_module = b.createModule(.{
            .root_source_file = b.path("apps/zig/demo_audio_main.zig"),
            .target = wasm_target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "audio_hw", .module = sdk_audio },
                .{ .name = "players", .module = players_mod },
            },
        }),
    });
    demo_audio.entry = .disabled;
    demo_audio.rdynamic = true;
    demo_audio.import_memory = true;
    demo_audio.stack_size = 2 * page_size;
    demo_audio.initial_memory = audio_bytes;
    demo_audio.max_memory = audio_bytes;
    demo_audio.global_base = audio_demo_base;
    if (keep_names) demo_audio.root_module.strip = false; // apps/harness/kt_cost.mjs ranks the players by function
    installTo(b, demo_audio, sealed_step, "../site");
}

// pvmp3 (PacketVideo, Apache-2.0: libs/c/pvmp3/README.md) and its door zm_mp3.cpp, compiled into a
// module for the MP3 player (libs/zig/players/mp3.zig). C++ in name only: no exceptions, no RTTI, no
// libc++; freestanding/ gives it the three <string.h> functions compiler_rt defines.
fn addPvmp3(b: *std.Build, mod: *std.Build.Module) void {
    mod.addIncludePath(b.path("libs/c/pvmp3/freestanding"));
    mod.addIncludePath(b.path("libs/c/pvmp3/upstream/include"));
    mod.addIncludePath(b.path("libs/c/pvmp3/upstream/src"));
    const config_h = b.pathJoin(&.{ b.build_root.path.?, "libs/c/pvmp3/config/zm_pvmp3.h" });
    const flags = [_][]const u8{ "-ffreestanding", "-fno-builtin", "-fno-exceptions", "-fno-rtti", "-nostdinc++", "-w", "-include", config_h };
    mod.addCSourceFile(.{ .file = b.path("libs/c/pvmp3/zm_mp3.cpp"), .flags = &flags });
    const srcs = [_][]const u8{
        "normalize",              "alias_reduction",        "crc",                    "decode_header",
        "decode_huff_cw",         "getbits",                "dequantize_sample",      "framedecoder",
        "get_main_data_size",     "get_side_info",          "get_scale_factors",      "mpeg2_get_scale_data",
        "mpeg2_get_scale_factors", "mpeg2_stereo_proc",     "huffman_decoding",       "huffman_parsing",
        "tables",                 "imdct_synth",            "mdct_6",                 "dct_6",
        "poly_phase_synthesis",   "equalizer",              "seek_synch",             "stereo_proc",
        "reorder",                "polyphase_filter_window", "mdct_18",               "dct_9",
        "dct_16",
    };
    for (srcs) |s| {
        mod.addCSourceFile(.{ .file = b.path(b.fmt("libs/c/pvmp3/upstream/src/pvmp3_{s}.cpp", .{s})), .flags = &flags });
    }
}

// Musashi (kstenerud, MIT — see libs/c/musashi/README.md) compiled into a module
// as the 68000 the SNDH player drives.
//
// Its opcode table is machine-generated, so m68kmake is built for the HOST and
// run here rather than checking 800 KB of generated C into the repo. Include
// order matters: config/ shadows upstream's m68kconf.h with our 68000-only
// settings, freestanding/ supplies the few libc headers wasm32-freestanding
// lacks, and the generated m68kops.h has to be findable as well.
fn addMusashi(b: *std.Build, mod: *std.Build.Module) void {
    const maker = b.addExecutable(.{
        .name = "m68kmake",
        .root_module = b.createModule(.{ .target = b.graph.host, .optimize = .ReleaseFast }),
    });
    maker.root_module.addCSourceFile(.{
        .file = b.path("libs/c/musashi/upstream/m68kmake.c"),
        .flags = &.{"-w"}, // 1998 C, and not ours to clean up
    });
    maker.root_module.link_libc = true;

    const run = b.addRunArtifact(maker);
    const generated = run.addOutputDirectoryArg("musashi");
    run.addFileArg(b.path("libs/c/musashi/upstream/m68k_in.c"));

    mod.addIncludePath(b.path("libs/c/musashi/config"));
    mod.addIncludePath(b.path("libs/c/musashi/freestanding"));
    mod.addIncludePath(b.path("libs/c/musashi/upstream"));
    mod.addIncludePath(generated);

    // Absolute: a relative -include lands in the compilation's dependency list
    // as a path the cache cannot resolve, and every C step fails CacheCheckFailed.
    const config_h = b.pathJoin(&.{ b.build_root.path.?, "libs/c/musashi/config/zm_musashi.h" });
    const flags = [_][]const u8{ "-ffreestanding", "-fno-builtin", "-w", "-include", config_h };
    mod.addCSourceFile(.{ .file = generated.path(b, "m68kops.c"), .flags = &flags });
    mod.addCSourceFile(.{ .file = b.path("libs/c/musashi/upstream/m68kcpu.c"), .flags = &flags });
    mod.addCSourceFile(.{ .file = b.path("libs/c/musashi/upstream/softfloat/softfloat.c"), .flags = &flags });
    mod.addCSourceFile(.{ .file = b.path("libs/c/musashi/freestanding/stubs.c"), .flags = &flags });
}

// cRSID (Hermit, libs/c/crsid/README.md): the SID engine of the .sid player, compiled into
// machine-audio.wasm as the page's reference for the same C BARD runs natively (fpga/host/audio_sid.c).
// patch.sh lays upstream/ + patches/ out as the tree to build; zm_sid.c is its one translation unit.
fn addCrsid(b: *std.Build, mod: *std.Build.Module) void {
    const run = b.addSystemCommand(&.{"sh"});
    run.addFileArg(b.path("libs/c/crsid/patch.sh"));
    const tree = run.addOutputDirectoryArg("crsid");
    for ([_][]const u8{ "C64_SIDrouting.c.sed", "SID_OscWaves.c.sed", "audio.c.sed", "SID_FilterCurves.h" }) |p|
        run.addFileInput(b.path(b.fmt("libs/c/crsid/patches/{s}", .{p})));
    mod.addIncludePath(b.path("libs/c/crsid/freestanding"));
    mod.addIncludePath(b.path("libs/c/crsid"));
    mod.addIncludePath(tree);
    const flags = [_][]const u8{ "-std=gnu99", "-ffreestanding", "-fno-builtin", "-w" };
    mod.addCSourceFile(.{ .file = b.path("libs/c/crsid/zm_sid.c"), .flags = &flags });
    mod.addCSourceFile(.{ .file = b.path("libs/c/crsid/freestanding/zm_sid_libc.c"), .flags = &flags });
}

// ayumi in integers (libs/c/ayumi/README.md): the BARD queue's AY device, compiled into machine-audio.wasm as
// the page's copy of the same C BARD runs natively (fpga/host/audio_ay.c). No libc: freestanding C.
fn addAyumi(b: *std.Build, mod: *std.Build.Module) void {
    mod.addIncludePath(b.path("libs/c/ayumi"));
    const flags = [_][]const u8{ "-std=c99", "-ffreestanding", "-fno-builtin", "-Wall", "-Werror" };
    for ([_][]const u8{ "zm_ay.c", "zm_ay_cfg.c", "zm_ay_bank.c" }) |f|
        mod.addCSourceFile(.{ .file = b.path(b.fmt("libs/c/ayumi/{s}", .{f})), .flags = &flags });
}

// The VGM engine (libs/c/vgm/README.md): our own YM2612 + SN76489 and the VGM sequencer, compiled into
// machine-audio.wasm as the page's copy of the same C BARD runs natively (fpga/host/audio_vgm.c).
fn addVgm(b: *std.Build, mod: *std.Build.Module) void {
    const flags = [_][]const u8{ "-std=c99", "-ffreestanding", "-fno-builtin", "-Wall", "-Werror" };
    for ([_][]const u8{
        "vgm/zm_vgm.c",       "vgm/vgm_seq.c",          "vgm/vgm_stream.c",  "vgm/zm_inflate.c",
        "vgm/zm_vgm_out.c",   "ym2612/ym2612.c",        "ym2612/ym2612_eg.c", "ym2612/ym2612_render.c",
        "sn76489/sn76489.c",  "vgm/zm_vgm_sfx.c",       "vgm/zm_vgm_own.c",
    }) |f| mod.addCSourceFile(.{ .file = b.path(b.fmt("libs/c/{s}", .{f})), .flags = &flags });
}

// TC TEST's `tc_art` module: the pictures tools/tc_art.py converts from `dir`, or none (the
// default build, the gate and every cart in docs/: the local pictures are not cleared to publish).
// The GEM asset module: tools/gem_assets_conv.py over a local directory, output in the cache;
// without one, the committed empty set (rom/gem/engine/assets_none.zig).
fn gemAssets(b: *std.Build, dir: ?[]const u8, trees: ?[]const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const root = if (dir) |d| blk: {
        const run = b.addSystemCommand(&.{ "uv", "run", "--quiet", "--with", "pillow", "python" });
        run.addFileArg(b.path("tools/gem_assets_conv.py"));
        run.setCwd(b.path("."));
        run.addArg(d);
        const out = run.addOutputDirectoryArg("gem_assets");
        if (trees) |t| run.addArgs(&.{ "--trees", t });
        run.has_side_effects = true; // the directory's files are not declared inputs: convert every build
        break :blk out.path(b, "gem_assets.zig");
    } else b.path("rom/gem/engine/assets_none.zig");
    return b.createModule(.{ .root_source_file = root, .target = target, .optimize = optimize });
}

fn tcArt(b: *std.Build, dir: ?[]const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const root = if (dir) |d| blk: {
        const run = b.addSystemCommand(&.{ "uv", "run", "--quiet", "--with", "pillow", "python" });
        run.addFileArg(b.path("tools/tc_art.py"));
        run.setCwd(b.path(".")); // a relative <dir> is the checkout's
        run.addArg(d);
        run.has_side_effects = true; // the directory's files are not declared inputs: convert every build
        break :blk run.addOutputDirectoryArg("tc_art").path(b, "tc_art.zig");
    } else b.addWriteFiles().add("tc_art.zig",
        \\// No local pictures (built without -Dtc-art): the cart shows its generated views only.
        \\pub const marker = "";
        \\pub const Image = struct { w: u16, h: u16, px: []const u8 };
        \\pub const images = [_]Image{};
        \\
    );
    return b.createModule(.{ .root_source_file = root, .target = target, .optimize = optimize });
}
