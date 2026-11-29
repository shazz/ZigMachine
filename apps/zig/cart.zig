// --------------------------------------------------------------------------
// Build-time cart selector. Rooted in apps/zig/ (NOT in scenes/) so a scene's
// @embedFile("../assets/…") and relative imports resolve inside this module's
// package. build.zig passes the scene index via the `cart_opts` module; because
// the index is comptime, only the selected scene is compiled into this cart.
//
// The switch order MUST match the cart_names list in build.zig and the tags in
// apps/zig/scenes/catalog.zig.
// --------------------------------------------------------------------------
const opts = @import("cart_opts");

const scene = switch (opts.index) {
    0 => @import("scenes/menu.zig"), // the launcher (demo.wasm)
    1 => @import("scenes/union_intro.zig"),
    // 2: union_main, excluded in build.zig (union/doors.zig runs inside union_intro).
    3 => @import("scenes/music_debug.zig"),
    4 => @import("scenes/blitter_demo.zig"),
    5 => @import("scenes/scroll_demo.zig"),
    6 => @import("scenes/obj_demo.zig"),
    7 => @import("scenes/gem_desktop.zig"),
    8 => @import("scenes/st_replay.zig"),
    9 => @import("scenes/ancool.zig"),
    10 => @import("scenes/bladerunners.zig"),
    11 => @import("scenes/dbug.zig"),
    12 => @import("scenes/deltaforce.zig"),
    13 => @import("scenes/deltaforce2.zig"),
    14 => @import("scenes/empire.zig"),
    15 => @import("scenes/equinox.zig"),
    16 => @import("scenes/fallen_angels.zig"),
    17 => @import("scenes/fullscreen.zig"),
    18 => @import("scenes/ics.zig"),
    19 => @import("scenes/leonard.zig"),
    20 => @import("scenes/maxi.zig"),
    21 => @import("scenes/medium_overscan.zig"),
    22 => @import("scenes/res_switch.zig"),
    23 => @import("scenes/shapes_tester.zig"),
    24 => @import("scenes/stcs.zig"),
    25 => @import("scenes/tex.zig"),
    26 => @import("scenes/badflicker.zig"),
    27 => @import("scenes/stream.zig"),
    28 => @import("scenes/noextra.zig"),
    29 => @import("scenes/replicants_dd2.zig"),
    30 => @import("scenes/supplex_fs2.zig"),
    31 => @import("scenes/replicants_garfield.zig"),
    32 => @import("scenes/ulm_spoon_distorter.zig"),
    33 => @import("scenes/replicants.zig"), // REPS OLD — pre-CODEF-port Replicants, kept for comparison
    34 => @import("scenes/cuddly_starwars.zig"),
    35 => @import("scenes/replicants_kickoff2.zig"),
    36 => @import("scenes/dyno_paradis3.zig"),
    37 => @import("scenes/mandelbrot.zig"),
    38 => @import("scenes/stniccc.zig"),
    39 => @import("scenes/tex_neoshow.zig"),
    40 => @import("scenes/elite_snooker.zig"),
    41 => @import("scenes/union_demo.zig"),
    42 => @import("scenes/tutorial.zig"), // docs/guide/TUTORIAL.md: your first screen
    43 => @import("scenes/mpp_truecolor.zig"), // more than 256 colours: per-line palettes (MPP), one RGB565 plane
    44 => @import("scenes/union_multifake.zig"),
    45 => @import("scenes/union_textracker.zig"),
    // 46: union_intro_screen, excluded in build.zig (its splash opens union_demo now).
    47 => @import("scenes/union_deltaforce.zig"),
    48 => @import("scenes/union_texcopier.zig"),
    49 => @import("scenes/union_tnt3.zig"),
    50 => @import("scenes/union_l16.zig"),
    51 => @import("scenes/union_tnt1.zig"),
    52 => @import("scenes/union_reps.zig"),
    53 => @import("scenes/union_tnt2.zig"),
    54 => @import("scenes/union_beatdis.zig"),
    55 => @import("scenes/union_superscroller.zig"),
    56 => @import("scenes/tutorial_steps.zig"), // site/TUTORIAL.html runs this per step
    57 => @import("scenes/automation442.zig"),
    58 => @import("scenes/big_demo.zig"), // The Exceptions / The B.I.G. Demo (CODEF screen 23)
    59 => @import("scenes/tlb_spoon.zig"), // The Lost Boys / The Twiddle Demo (CODEF screen 122)
    60 => @import("scenes/tcb_colorshock.zig"), // The Carebears / Colorshock 2 (CODEF screen 172)
    61 => @import("scenes/vex.zig"), // vEctRoniX / VEX 2025 GTA VI cracktro (original ST binary)
    62 => @import("scenes/replicants_emlyn.zig"), // The Replicants / Emlyn Hughes (CODEF screen 17)
    63 => @import("scenes/scrolllab.zig"), // scrolltext distortion lab (codef_fx filters)
    64 => @import("scenes/tsl_hybridglenz.zig"), // The Silents / Hybrid Glenz (CODEF screen 417)
    65 => @import("scenes/polkadots.zig"), // POLKA DOTS: the halftone torus (CODEF screen 81)
    66 => @import("scenes/elite_cfsr.zig"), // ELITE / Challenge Foot Senior cracktro (original ST binary)
    67 => @import("scenes/rno_sodium.zig"), // RNO / SODIUM intro (original ST binary)
    68 => @import("scenes/rno_natrium.zig"), // RNO / NATRIUM 96k intro (original ST binary)
    69 => @import("scenes/dhs_0pxl0reg.zig"), // DHS / (n)0 PIXELS (n)0 REGRETS (original ST binary)
    70 => @import("scenes/trsi_transarctica.zig"), // TRSI / TRANSARCTICA cracktro (original Falcon030 binary)
    71 => @import("scenes/north_south.zig"), // Infogrames / NORTH & SOUTH, the battle (original ST program, playable)
    72 => @import("scenes/joust.zig"), // JOUST, Atari Corp 1986: the game (original ST binary, playable)
    73 => @import("scenes/tcb_spreadpoint.zig"), // The Carebears / The Spreadpoint Demo (CODEF screen 469)
    74 => @import("scenes/stcs_css3.zig"), // STCS / Tsunoo Rhilty 3rd CSS Convention intro (original ST binary)
    75 => @import("scenes/tcb_weirddream.zig"), // TCB + REPLICANTS / WEIRD DREAM crack intro (CODEF screen 345)
    76 => @import("scenes/swedish_newyear.zig"), // Swedish New Year Demo, menu + 5 screens (CODEF screen 295)
    77 => @import("scenes/gen4_3615.zig"), // ULM / 3615 GEN4, The Fate (CODEF screen 539)
    78 => @import("scenes/rick_dangerous.zig"), // RICK DANGEROUS, Core Design / Firebird 1989: the game (original ST binary, playable)
    79 => @import("scenes/skystrike.zig"), // SKYSTRIKE, Shadow Software 1990: the STOS game (Automation Menu Disk 258, playable)
    80 => @import("scenes/ulm_dsots.zig"), // ULM, The Dark Side of the Spoon: the main menu (its door launches the Parallax Distorter)
    81 => @import("scenes/snyd_90.zig"), // OMEGA / SYNC / TCB, Swedish New Year Demo 89-90 (original disk)
    82 => @import("scenes/dune_gen4.zig"), // DUNE / GEN4 DEMO 1990 (original ST disk): intro, main part, title, menu, F1, F2
    83 => @import("scenes/naos_nitrowave.zig"), // NAOS / THE NITROWAVE DEMO, menu + F1 + F2 + F3 (ported from the ST disk)
    84 => @import("scenes/raytrace.zig"), // SDF ray tracer, true colour: fixed / f32 / ASTROLABE f64 (FPGA CPU benchmark)
    // 85: raytrace_f32, excluded in build.zig (its f32 maths is raytrace's mode 2).
    86 => @import("scenes/sap_test.zig"), // SAP TEST: Atari 8-bit SAP tunes on the POKEY, a jukebox
    87 => @import("scenes/fuji_hobbytronic.zig"), // FUJI HOBBYTRONIC: a 3D Fuji with rasters, to an ASMA SAP tune on the POKEY
    88 => @import("scenes/replicants_emlyn_f32.zig"), // Emlyn Hughes on the CODEF algorithm in f32 (62 is fixed point)
    89 => @import("scenes/polkadots_f32.zig"), // POLKA DOTS on the CODEF algorithm in f32 (65 is fixed point)
    90 => @import("scenes/xm_test.zig"), // XM TEST: one text plane, keys 1-3 play an XM (8 / 12 channels / local), 4 stops
    91 => @import("scenes/sysinfo.zig"), // SYSINFO: what the machine reports about itself, after HWAM's SysInfo 8.34
    92 => @import("scenes/lockbuster2.zig"), // LOCKBUSTER 2, "for DMA": the intro's six planar scroll engines (ported from the Go re-creation of the ST binary)
    93 => @import("scenes/kickoff2.zig"), // KICK OFF 2, the friendly: the Go re-creation's 16.16 soccer engine on the 320x200 plane
    94 => @import("scenes/grodan_kvack.zig"), // GRODAN & KVACK KVACK, The Carebears 1989: the six-layer scroll demo (ported from the Go re-creation)
    95 => @import("scenes/larcociel5.zig"), // DMA INTRO 5 "LARCOCIEL", DMA 1990: the ribbon trail + perspective glyph raster + YM-volume Batmen (ported from the Go re-creation)
    96 => @import("scenes/larcociel2.zig"), // DMA INTRO 2 "LARCOCIEL", DMA 1990: the animated background band + projected ball trail + slice-stream scrolltext (ported from the Go re-creation)
    97 => @import("scenes/bubblebobble.zig"), // BUBBLE BOBBLE, Firebird 1987: the Atari ST game, BUBBLE.PRG's 68000 code translated to Zig on a model of the ST, its 100 rounds, two players, the Follins' tunes on the game's own driver (SNDH)
    98 => @import("scenes/chonchon.zig"), // CHONCHON (a Chon-Chon / DMA intro): the native motion's stars, ring scrollers and warped chrome logo, the YM-volume meters and the per-line raster (ported from the Go re-creation)
    99 => @import("scenes/ikplus.zig"), // THE REPLICANTS / "INTERNATIONAL KARATE PLUS" (IK+) cracktro: four-size scrolltext, logo, stars, two real per-scanline rasters (ported from the Go re-creation)
    100 => @import("scenes/chonchon2.zig"), // CHONCHON 2: sliding DMA panels, two animated sprite paths, ribbon, music meters and per-line raster (ported from the Go re-creation)
    101 => @import("scenes/lockbuster3.zig"), // LOCKBUSTER 3, "Lockbuster DMA": letters, panels, two-lane text and YM-volume meters, 320x240 with the bottom border open (ported from the Go re-creation)
    102 => @import("scenes/phenomena.zig"), // PHENOMENA intro (Amiga, Photon/Firefox/Terminator): text pages, logo fade, two per-scanline bars, the photon, the rotating scroller, rasta man.mod (ported from CODEF screen 560)
    103 => @import("scenes/mentalhangover.zig"), // MENTAL HANGOVER (Scoopex, Amiga): circular outline text over the mountain, 49-band per-scanline copper raster (ported from the Go re-creation)
    104 => @import("scenes/gnomes.zig"), // THE GNOMES GROUP "BB25" (Buxton Bytes 2025 Fantasy Cracktro Challenge) intro: the real logo with its sway/shear and colour sweep, the moving raster bars, SpongeBob, the 13 TTY pages, the VU meters and the 32 px scroller (re-ported from the running original, 2026-10-24)
    105 => @import("scenes/hmdfac.zig"), // HMD "Factory Cracktro" (STe, Team Factory tribute): the color0 flash, the 68k-integer frustum and the wave scroller (ported from the depacked original)
    106 => @import("scenes/replicants_arkanoid2.zig"), // The Replicants / Arkanoid II crack intro (CODEF screen 33)
    107 => @import("scenes/anima.zig"), // ANIMA: a new ZigMachine one-screen demo (2026-10-23): copper drum through every open border, breathing logo, glenz, sine scroller
    108 => @import("scenes/leonard_spirit.zig"), // LEONARD'S SPIRIT: the 312-sprite record redone Leonard's way, as many generated-code balls as one frame holds
    109 => @import("scenes/hippel_musicdisk.zig"), // JOCHEN HIPPEL MUSIC DEMO (Feinbein Software & Supplex, Amiga 1990): ten Hippel tunes on keys a..j, its copper list rebuilt and translated (ported from the original executable)
    110 => @import("scenes/linebase_test.zig"), // LINE LIST TEST: the STE line list (HW 1.10.0 copper LBASE + overscan HSCROLL): wobble, line zoom, flipped bands, a colour-0 raster through open borders, no HBL handler
    111 => @import("scenes/mindwind.zig"), // MIND REWIND (Reservoir Gods, STE 2003): a line list on the copper's LBASE, the parts played forwards then rewound
    112 => @import("scenes/chisel_v2.zig"), // CHISEL V2: the blitter's HW 1.11.0 ops, a mode each: AFFINE rotozoom and Mode 7 (span lists), MAP tunnel, mirrored bobs with the collision bit, the Amiga area fill
    113 => @import("scenes/tc_test.zig"), // TC TEST: the RGB565 true-colour plane (HW 1.15.0), keys 1-7 generated views, N/P local pictures
    114 => @import("scenes/kt_test.zig"), // KT TEST: one text plane, keys 1-4 ask for a klystrack .kt song, 5 stops (libs/zig/players/kt.zig plays them)
    115 => @import("scenes/ziggy.zig"), // ZIGGY: the cart CPU's showcase: a CPU rotozoom (64/128/256 textures) and a voxel landscape, ZM-X on/off, live Mc and cycles a pixel
    116 => @import("scenes/falcon_ays.zig"), // ARE YOU SITTING COMFORTABLY? (Reservoir Gods, Falcon 030 2004): the 8xx-scripted intro on the true-colour plane
    117 => @import("scenes/mp3_player.zig"), // MP3 PLAYER: a jukebox for C:\MUSIC's .MP3 files (KOS GEMDOS), decoded by the sound side (pvmp3)
    118 => @import("scenes/sid_test.zig"), // SID TEST: one text plane, keys 1-3 play HerMiniSID by name, as bytes, and as a refused RSID; 5 stops (libs/zig/players/sid.zig)
    119 => @import("scenes/c64_1988.zig"), // 1988 (Tristar & Red Sector Inc., C64 2021): only sprites, the VIC-II's sprite unit replaying the original's IRQ chains
    120 => @import("scenes/c64_transmission64.zig"), // TRANSMISSION64 (Padua, C64 2021 invitation): a VIC-II model fed the original's IRQ chains, its stores timed against the beam
    123 => @import("scenes/erfurt_menu.zig"), // THE ERFURT MEGADEMO menu (Atari Scene Collective, ST/STE 2026): the drum, real rainbows
    124 => @import("scenes/bard_sid.zig"), // BARD SID: the BARD queue (zg.bard): the cart writes the SID live, tick by tick, raw cRSID plays it at its samples
    125 => @import("scenes/tri_test.zig"), // TRI TEST: CHISEL TRIANGLE against the model, edge cases + stress, an on-screen hash with the golden one
    126 => @import("scenes/desk_test.zig"), // DESK TEST: the desk mode (HW 1.17.0), plane 0 at 640x480 1:1: a known picture, key 1 desk, key 2 low res
    127 => @import("scenes/notepad.zig"), // NOTEPAD: a windowed text editor on GEM 5's program API (windows, menu bar, form_alert), C:\*.TXT through KOS GEMDOS
    128 => @import("scenes/gemtest.zig"), // GEMTEST: every GEM 5 component on one disk, through the program API only (docs/os/GEMTEST.md)
    129 => @import("scenes/sca_karatekid2.zig"), // SCA THE KARATE KID PART II (CODEF 495): starfield, copper raster bar, scroller, logo
    130 => @import("scenes/copro.zig"), // COPRO: BARD as a coprocessor (zg.bard.job): ZX0 depack, a 3D morph, particles, CRC-32, each ZIGGY alone or on BARD, music playing
    131 => @import("scenes/kestrel_boot.zig"), // KESTREL BOOT (WINDHOVER): the console's boot screen, 4.8 s then black (prototypes/boot_screen/STUDY.md)
    132 => @import("scenes/sb_spike.zig"), // SB SPIKE: Suicide Barbie (TBL, PSP 2007, MIT) mix3, 12,147 textured triangles on CHISEL AFFINE, the port's feasibility spike
    133 => @import("scenes/kestramp.zig"), // KESTRAMP: a classic desktop MP3 window for C:\MUSIC (its layout after Webamp, MIT; our own pixels), decoded by the sound side (pvmp3)
    138 => @import("scenes/nfo_viewer.zig"), // NFO VIEWER: zigdemo's NFO / ASCII-art viewer on the desk plane, a sample NFO scrolling under a fixed prompt bar
    139 => @import("scenes/vgm_test.zig"), // VGM TEST: one text plane, keys 1-3 play KESTREL FM by name (.vgm, .vgz) and as bytes, 4 stops; BARD load (libs/zig/players/vgm.zig)
    140 => @import("scenes/sidwizard_z.zig"), // SID-WIZARD Z: SID-Wizard 1.97's UI in native Zig, its original 6502 player on cpu6502, the SID on BARD
    161 => @import("scenes/aurora_boot.zig"), // AURORA BOOT (R89): the KESTREL boot screen glass plays at power-on: night sky, aurora, stars flying into a wireframe falcon, over the whole raster; baked offline (docs/boot/AURORA_BOOT.md). 162-165 retired (the aurora variants; 167-168 reused by Bad Apple, 169 by PEREGRINE's)
    160 => @import("scenes/racer.zig"), // RACER (R82 Kestrel Racing M1): the renderer spike, an original flat-shaded racer on freds72's engine, benchmark lap v0
    169 => @import("scenes/aurora_boot.zig"), // AURORA BOOT PEREGRINE (R94): the same player, build.zig hands it the PEREGRINE bake as `aurora_art` (the stooping falcon, "Peregrine")
    166 => @import("scenes/badapple.zig"), // BAD APPLE!! (R90): a 1-bit film as row-transition edits, ZX0 blocks streamed off the disk; the shelf carries our synthetic test film, the real one is local-only
    167 => @import("scenes/badapple_tiles.zig"), // BAD APPLE!! TILES (R91): the same film as a per-block 8x8 tile dictionary (badapple/tiles.zig)
    168 => @import("scenes/badapple_poly.zig"), // BAD APPLE!! POLYGONS (R92): the same film as a polygon stream, an even-odd fill a frame (badapple/poly.zig)
    170 => @import("scenes/planes_lab.zig"), // PLANES LAB (R100): what each enabled FRESCO plane costs: 0-4 planes, each NORM / OVERSCAN / TC / TC FULL, redraw static / full / a band, a copper or HBL raster, a CPU busy loop; read glass F11 / Shift+F11
    else => @compileError("bad cart index"),
};

// Uniform entry: scenes name their struct Demo/Doors/App/Raster — expose one name.
pub const Cart = if (@hasDecl(scene, "Demo")) scene.Demo
else if (@hasDecl(scene, "Doors")) scene.Doors
else if (@hasDecl(scene, "App")) scene.App
else scene.Raster;
