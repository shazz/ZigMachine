// --------------------------------------------------------------------------
// Launcher catalog — the scenes the menu offers, as display name + cartridge tag.
// Each tag <t> is built as demo-<t>.wasm and packed into demo-<t>.zmd (a floppy);
// on Fire the menu returns the tag and the host boots that disk.
//
// This is a plain string list — the menu links NO scenes (that's the whole point:
// each scene is its own cartridge, so nothing bloats the launcher). MUST stay in
// sync with the cartridge matrix in build.zig — except polyglot carts (tags
// c-* / rust-*), which apps/{c,rust}/build.sh builds, and the C program ports
// (pt2, grafx2, klystrack, chipnomad, sidwizard: apps/ports, committed prebuilt);
// tools/mkdisks.sh packs a floppy for every one listed here.
//
// Excluded (pre-existing bit-rot vs the current ZigOS API): demo, demo_test,
// bladerunners_fullscreen.
// --------------------------------------------------------------------------
// The trailing comment on each entry is its TYPE — the machine the screen comes
// from: "atari st", "amiga", "pc" (a desktop program ported), "zigmachine" (an original screen or a tech demo),
// "system" (GEM, ST Replay: not demos), or "unknown" where the scene's own source
// does not say and nobody has checked. tools/channels.py parses it into
// site/channels.json, and the host's VHS name card (site/js/cart-osd.js) prints it.
// It is a COMMENT, not a field, on purpose: this is host presentation metadata,
// which the menu cart would otherwise carry as dead bytes — and a comment on the
// line you already edit when adding a screen cannot drift out of sync the way a
// second list would. channels.py FAILS if an entry has no known type.
pub const Entry = struct { name: []const u8, tag: []const u8 };

pub const ENTRIES = [_]Entry{
    .{ .name = "UNION INTRO", .tag = "union_intro" }, // atari st
    .{ .name = "MUSIC DEBUG", .tag = "music" }, // zigmachine
    .{ .name = "BLITTER DEMO", .tag = "blitter" }, // zigmachine
    .{ .name = "SCROLL DEMO", .tag = "scroll" }, // zigmachine
    .{ .name = "OBJ DEMO", .tag = "obj" }, // zigmachine
    .{ .name = "EXIT TO GEM", .tag = "gem" }, // system
    .{ .name = "ST REPLAY", .tag = "st_replay" }, // system
    .{ .name = "AN COOL", .tag = "ancool" }, // atari st
    .{ .name = "BLADERUNNERS DUNGEON", .tag = "bladerunners" }, // atari st
    .{ .name = "D-BUG", .tag = "dbug" }, // atari st
    .{ .name = "DELTAFORCE TESTDRIVE", .tag = "deltaforce" }, // atari st
    .{ .name = "DELTAFORCE JINXSTER", .tag = "deltaforce2" }, // atari st
    .{ .name = "EMPIRE", .tag = "empire" }, // atari st
    .{ .name = "EQUINOX RVF HONDA", .tag = "equinox" }, // atari st
    .{ .name = "F.ANGELS GOLDEN AXE", .tag = "fallen_angels" }, // atari st
    .{ .name = "FULLSCREEN", .tag = "fullscreen" }, // zigmachine
    .{ .name = "BAD FLICKER", .tag = "badflicker" }, // zigmachine
    .{ .name = "ICS BUMPY'S", .tag = "ics" }, // atari st
    .{ .name = "OXYGENE 312 SPRITES", .tag = "leonard" }, // atari st
    .{ .name = "MAXI", .tag = "maxi" }, // atari st
    .{ .name = "MED OVERSCAN", .tag = "medium_overscan" }, // zigmachine
    .{ .name = "RES SWITCH", .tag = "res_switch" }, // zigmachine
    .{ .name = "SHAPES", .tag = "shapes" }, // zigmachine
    .{ .name = "STCS STARGOOSE", .tag = "stcs" }, // atari st
    .{ .name = "TEX - THE UNION", .tag = "tex" }, // atari st
    .{ .name = "STREAM", .tag = "stream" }, // zigmachine
    .{ .name = "NOEXTRA DHS MEGADEMO", .tag = "noextra" }, // atari st
    .{ .name = "REPS DOUBLE DRAGON 2", .tag = "replicants_dd2" }, // atari st
    .{ .name = "SUPPLEX FLIGHT SIM 2", .tag = "supplex_fs2" }, // amiga
    .{ .name = "REPLICANTS GARFIELD", .tag = "replicants_garfield" }, // atari st
    .{ .name = "ULM DARK SIDE SPOON", .tag = "ulm_spoon_distorter" }, // atari st
    .{ .name = "REPS OLD GARFIELD", .tag = "replicants" }, // atari st
    .{ .name = "TCB STARWARS SCROLLER", .tag = "cuddly_starwars" }, // atari st
    .{ .name = "REPLICANTS KICK OFF 2", .tag = "replicants_kickoff2" }, // atari st
    .{ .name = "DYNO PARADIS3", .tag = "dyno_paradis3" }, // atari st
    .{ .name = "MANDELBROT", .tag = "mandelbrot" }, // zigmachine
    .{ .name = "OXYGENE STNICCC 2000", .tag = "stniccc" }, // atari st
    .{ .name = "TEX SUPER NEO SHOW", .tag = "tex_neoshow" }, // atari st
    .{ .name = "MAD VISION FRED (C)", .tag = "c-screen34" }, // atari st
    .{ .name = "V8 POPULOUS (RUST)", .tag = "rust-v8_populous" }, // atari st
    .{ .name = "ELITE JIMMY WHITE", .tag = "elite_snooker" }, // atari st
    .{ .name = "UNION DEMO", .tag = "union_demo" }, // atari st — the demo opens on its intro splash, then the street's loader panel and the street (one cart)
    .{ .name = "TUTORIAL", .tag = "tutorial" }, // zigmachine
    .{ .name = "MPP TRUECOLOR", .tag = "mpp_truecolor" }, // zigmachine
    .{ .name = "AUTOMATION 442", .tag = "automation442" }, // atari st
    .{ .name = "TEX B.I.G. DEMO", .tag = "big_demo" }, // atari st
    .{ .name = "TLB TWIDDLE DEMO", .tag = "tlb_spoon" }, // atari st
    .{ .name = "TCB COLORSHOCK 2", .tag = "tcb_colorshock" }, // atari st
    .{ .name = "VEX 2025 GTA VI", .tag = "vex" }, // atari st
    .{ .name = "REPLICANTS EMLYN", .tag = "replicants_emlyn" }, // atari st
    .{ .name = "SCROLLTEXT LAB", .tag = "scrolllab" }, // zigmachine
    .{ .name = "TSL HYBRID GLENZ", .tag = "tsl_hybridglenz" }, // amiga
    .{ .name = "POLKA DOTS", .tag = "polkadots" }, // zigmachine
    .{ .name = "ELITE CHALLENGE FOOT", .tag = "elite_cfsr" }, // atari st
    .{ .name = "RNO SODIUM", .tag = "rno_sodium" }, // atari st
    .{ .name = "RNO NATRIUM", .tag = "rno_natrium" }, // atari st
    .{ .name = "DHS 0PIXELS 0REGRETS", .tag = "dhs_0pxl0reg" }, // atari st
    .{ .name = "TRSI TRANSARCTICA", .tag = "trsi_transarctica" }, // atari falcon
    .{ .name = "FUJIBOINK (C)", .tag = "c-fujiboink" }, // atari st
    .{ .name = "NORTH & SOUTH BATTLE", .tag = "north_south" }, // atari st
    .{ .name = "JOUST", .tag = "joust" }, // atari st
    .{ .name = "TCB SPREADPOINT", .tag = "tcb_spreadpoint" }, // atari st
    .{ .name = "STCS DEMONIAQ", .tag = "stcs_css3" }, // atari st
    .{ .name = "TCB/REPS WEIRD DREAM", .tag = "tcb_weirddream" }, // atari st
    .{ .name = "SWEDISH NEW YEAR", .tag = "swedish_newyear" }, // atari st
    .{ .name = "THE FATE 3615 GEN4", .tag = "gen4_3615" }, // atari st
    .{ .name = "RICK DANGEROUS", .tag = "rick_dangerous" }, // atari st
    .{ .name = "SKYSTRIKE", .tag = "skystrike" }, // atari st
    .{ .name = "ULM SPOON MEGADEMO", .tag = "ulm_dsots" }, // atari st
    .{ .name = "SWEDISH NEW YEAR 90", .tag = "snyd_90" }, // atari st
    .{ .name = "DUNE GEN4 DEMO", .tag = "dune_gen4" }, // atari st
    .{ .name = "NAOS NITROWAVE DEMO", .tag = "naos_nitrowave" }, // atari st
    .{ .name = "RAYTRACE", .tag = "raytrace" }, // zigmachine
    .{ .name = "SAP TEST", .tag = "sap_test" }, // zigmachine
    .{ .name = "FUJI HOBBYTRONIC", .tag = "fuji_hobbytronic" }, // zigmachine
    .{ .name = "REPLICANTS EMLYN F32", .tag = "replicants_emlyn_f32" }, // atari st
    .{ .name = "POLKA DOTS F32", .tag = "polkadots_f32" }, // zigmachine
    .{ .name = "XM TEST", .tag = "xm_test" }, // zigmachine
    .{ .name = "KT TEST", .tag = "kt_test" }, // zigmachine — klystrack .kt songs on the .kt player
    .{ .name = "DESK TEST", .tag = "desk_test" }, // zigmachine — the desk mode (HW 1.17.0): plane 0 at 640x480 1:1, a known picture
    .{ .name = "TRI TEST", .tag = "tri_test" }, // zigmachine — CHISEL TRIANGLE edge cases, OK / BAD against the model
    .{ .name = "SID TEST", .tag = "sid_test" }, // zigmachine — a C64 PSID on the .sid player (cRSID: BARD native, machine-audio.wasm)
    .{ .name = "VGM TEST", .tag = "vgm_test" }, // zigmachine — a Mega Drive VGM on our own YM2612 + SN76489 (BARD native, machine-audio.wasm)
    .{ .name = "BARD SID", .tag = "bard_sid" }, // zigmachine — the BARD queue: the cart writes the SID live, raw cRSID plays it
    .{ .name = "COPRO", .tag = "copro" }, // zigmachine — the coprocessors: BARD (a depack, a 3D morph, particles, a CRC) and ASTROLABE (an f64 zoom, a LINPACK cloth), A/B with ZIGGY alone
    .{ .name = "SYSINFO", .tag = "sysinfo" }, // system
    .{ .name = "DMA SHRINKING SPHERE", .tag = "lockbuster2" }, // atari st — DMA "Incredible Shrinking Sphere Cracktro" (demozoo 79466)
    .{ .name = "KICK OFF 2", .tag = "kickoff2" }, // amiga
    .{ .name = "GRODAN KVACK KVACK", .tag = "grodan_kvack" }, // atari st
    .{ .name = "DMA INTRO 5", .tag = "larcociel5" }, // atari st — Douai Main Association (demozoo 79464)
    .{ .name = "DMA INTRO 2", .tag = "larcociel2" }, // atari st — Douai Main Association (demozoo 79461)
    .{ .name = "BUBBLE BOBBLE", .tag = "bubblebobble" }, // zigmachine
    .{ .name = "DMA CHONCHON INTRO", .tag = "chonchon" }, // atari st — Douai Main Association "Chonchon Intro" (demozoo 79458)
    .{ .name = "REPLICANTS IK+", .tag = "ikplus" }, // atari st — The Replicants' "International Karate Plus" cracktro
    .{ .name = "CHONCHON 2", .tag = "chonchon2" }, // atari st
    .{ .name = "LOCKBUSTER 3", .tag = "lockbuster3" }, // atari st
    .{ .name = "PHENOMENA INTRO", .tag = "phenomena" }, // amiga — Photon's "THIS IS IMPOSSIBLE!" rotating scroller intro (CODEF 560)
    .{ .name = "MENTAL HANGOVER", .tag = "mentalhangover" }, // amiga — Scoopex's circular outline greeting
    .{ .name = "TGG BUXTON BYTES 25", .tag = "gnomes" }, // atari st — The Gnomes Group's "BB25" Buxton Bytes 2025 cracktro intro
    .{ .name = "HMD FAC", .tag = "hmdfac" }, // atari st — HMD's "Factory Cracktro" (STe, Buxton Bytes 2025), a Team Factory tribute
    .{ .name = "REPLICANTS ARKANOID 2", .tag = "replicants_arkanoid2" }, // atari st
    .{ .name = "ANIMA", .tag = "anima" }, // zigmachine — a new one-screen demo written for the machine
    .{ .name = "LEONARD'S SPIRIT", .tag = "leonard_spirit" }, // zigmachine — Oxygene's 312-sprite record (leonard) redone Leonard's way, for many more balls
    .{ .name = "J. HIPPEL MUSIC DEMO", .tag = "hippel_musicdisk" }, // amiga — Feinbein Software & Supplex musicdisk, 1990 (demozoo 135994)
    .{ .name = "LINE LIST TEST", .tag = "linebase_test" }, // zigmachine — HW 1.10.0 copper LBASE: the STE video-counter line list
    .{ .name = "MIND REWIND", .tag = "mindwind" }, // atari st — STE only: Reservoir Gods' EIL 2003 intro, ported from the depacked binary
    .{ .name = "CHISEL V2", .tag = "chisel_v2" }, // zigmachine — the blitter's HW 1.11.0 ops: AFFINE, MAP, mirror, collision, area fill
    .{ .name = "ZIGGY", .tag = "ziggy" }, // zigmachine — the cart CPU's showcase: CPU rotozoom + voxel landscape, ZM-X on/off, Mc and cycles a pixel
    .{ .name = "TC TEST", .tag = "tc_test" }, // zigmachine — HW 1.15.0's RGB565 true-colour plane: gamut, plasma warp, palette vs 565, gradients
    .{ .name = "MP3 PLAYER", .tag = "mp3_player" }, // system — a jukebox for C:\MUSIC (KOS GEMDOS), decoded by the sound side
    .{ .name = "KESTRAMP", .tag = "kestramp" }, // system — a classic desktop MP3 window for C:\MUSIC (KOS GEMDOS), decoded by the sound side
    .{ .name = "NFO VIEWER", .tag = "nfo_viewer" }, // zigmachine — zigdemo's NFO / ASCII-art viewer (an Amiga ASCII viewer's look) on the desk plane
    .{ .name = "GEMTEST", .tag = "gemtest" }, // system — every GEM 5 component on one disk, to see them on the board (docs/os/GEMTEST.md)
    .{ .name = "SCA KARATE KID II", .tag = "sca_karatekid2" }, // amiga
    .{ .name = "NOTEPAD", .tag = "notepad" }, // system — a windowed text editor for C:\*.TXT, the GEM 5 program API's proof (docs/os/NOTEPAD.md)
    .{ .name = "KESTREL BOOT", .tag = "kestrel_boot" }, // zigmachine — WINDHOVER, the console's boot screen prototype: a kestrel stoops into a dawn sky and hovers, a YM chord (prototypes/boot_screen/STUDY.md)
    .{ .name = "SITTING COMFORTABLY?", .tag = "falcon_ays" }, // atari falcon — Reservoir Gods' 2004 intro (Chosneck #2), ported from the depacked original
    .{ .name = "1988", .tag = "c64_1988" }, // c64 — Tristar & Red Sector Inc.'s Only Sprites intro (2021, code Shazz), ported from the depacked original
    .{ .name = "TRANSMISSION64", .tag = "c64_transmission64" }, // c64 — Padua's invitation to Transmission64 2021 (code Anonym, Dano, Doomed, Hoogo), ported from the depacked original
    .{ .name = "ERFURT MEGADEMO", .tag = "erfurt_menu" }, // atari st — the Atari Scene Collective megademo's menu (2026), ported from the original (protected) disks
    .{ .name = "SB SPIKE", .tag = "sb_spike" }, // unknown — PSP: The Black Lotus's Suicide Barbie (2007, MIT): the mix3 scene, the port's feasibility spike (textured triangles a frame)
    .{ .name = "BAD APPLE!!", .tag = "badapple" }, // zigmachine — R90: a 1-bit film as row-transition span edits, ZX0 blocks off the disk (the shelf disk holds our synthetic test film; the real film + song are a local build)
    .{ .name = "BAD APPLE!! TILES", .tag = "badapple_tiles" }, // zigmachine — R91: the same film as a per-block 8x8 tile dictionary, only the changed slots a frame (synthetic test film on the shelf)
    .{ .name = "BAD APPLE!! POLYGONS", .tag = "badapple_poly" }, // zigmachine — R92: the same film as traced, simplified contours, one even-odd fill a frame (synthetic test film on the shelf)
    .{ .name = "RACER", .tag = "racer" }, // zigmachine — Kestrel Racing M1 (R82): an original flat-shaded racer renderer spike on freds72's MIT engine (PICO-8), benchmark lap v0
    .{ .name = "AURORA BOOT", .tag = "aurora_boot" }, // zigmachine — the KESTREL boot screen glass plays at power-on (R89): night sky, baked aurora, stars flying into a wireframe falcon, CC0 pad
    .{ .name = "AURORA BOOT PEREGRINE", .tag = "aurora_boot_peregrine" }, // zigmachine — the PEREGRINE board's boot screen (R94): the same film, the falcon stoops, the name "Peregrine"
    .{ .name = "PLANES LAB", .tag = "planes_lab" }, // zigmachine — R100: what each enabled FRESCO plane costs (0-4 planes, kinds, redraw, raster, CPU load), read with glass F11 / Shift+F11
    // C program ports (apps/ports): prebuilt carts like the c-*/rust-* ones, not in build.zig.
    .{ .name = "PT2-CLONE (C)", .tag = "pt2" }, // pc — 8bitbubsy's ProTracker 2.3D clone (BSD-3), apps/ports/pt2
    .{ .name = "GRAFX2 (C)", .tag = "grafx2" }, // pc — the GrafX2 team's bitmap paint program (GPLv2), apps/ports/grafx2
    .{ .name = "KLYSTRACK (C)", .tag = "klystrack" }, // pc — kometbomb's chiptune tracker (MIT), apps/ports/klystrack
    .{ .name = "CHIPNOMAD (C++)", .tag = "chipnomad" }, // pc — Megus's AY tracker (MIT), apps/ports/chipnomad
    .{ .name = "SID-WIZARD (C)", .tag = "sidwizard" }, // pc — Hermit's C64 SID tracker, its PC version (WTF licence), apps/ports/sidwizard
    .{ .name = "SID-WIZARD Z", .tag = "sidwizard_z" }, // pc — the same tracker with its UI in native Zig and Hermit's own 6502 player, to compare with the C one (WTF licence), apps/zig/scenes/sidwizard_z
    .{ .name = "ASTRO BENCH (C)", .tag = "c-astro_bench" }, // zigmachine — SPIKE: ASTROLABE, the f64 coprocessor on the ARM (docs/hardware/studies/ARM_FPU_COPROC.md), timed against ZIGGY's own f64 and f32; log lines "ZM ASTRO ..."
    .{ .name = "SYNCTERM (C)", .tag = "syncterm" }, // pc — Deuce's BBS terminal (GPLv2), the network mocked by an in-cart BBS (the spike), apps/ports/syncterm
    .{ .name = "BENCH (C)", .tag = "c-bench" }, // zigmachine — CoreMark, Dhrystone, Whetstone, LINPACK (double and f32) and RAM speed, the Hatari suite on env.hostMicros; log lines "ZM BENCH name=value unit"
    // The Union Demo's screens (union_multifake, union_textracker, ...) are NOT
    // listed: they are reached only through the UNION DEMO hub's doors (Matt,
    // 2026-09-13). Their carts stay in build.zig / cart.zig, so their disks build.
};
