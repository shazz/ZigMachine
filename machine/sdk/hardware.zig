// --------------------------------------------------------------------------
// ZigMachine — published hardware API header (the ONLY machine artefact a coder
// receives besides the two sealed .wasm binaries).
//
// All function bodies live in the sealed machine-video.wasm / machine-audio.wasm
// binaries; here they are `extern` declarations, resolved at instantiation time
// by the host wiring the demo module's imports to the machine module's exports.
// The constants document the memory map (re-exported from memmap.zig, which is
// the single ABI source of truth).
//
// ZigOS (zigos.zig) builds LogicalFB / palette / printText / HBL registration on
// top of this, so effects and scenes keep an unchanged API after the seal.
// --------------------------------------------------------------------------
const memmap = @import("memmap.zig");

// --- geometry (re-exported under the names ZigOS/effects already use) ---
pub const net_abi = @import("net_abi.zig"); // ZIGNIC, the network card (docs/os/GEM_NET.md): the Req a cart hands env.netOp
pub const PHYSICAL_WIDTH = memmap.PHYSICAL_WIDTH;
pub const PHYSICAL_HEIGHT = memmap.PHYSICAL_HEIGHT;
pub const WIDTH = memmap.WIDTH;
pub const HEIGHT = memmap.HEIGHT;
pub const NB_PLANES = memmap.NB_PLANES;
pub const HORIZONTAL_BORDERS_WIDTH = memmap.HORIZONTAL_BORDERS_WIDTH;
pub const VERTICAL_BORDERS_HEIGHT = memmap.VERTICAL_BORDERS_HEIGHT;

// --- memory map (offsets/sizes, for ZigOS to compute its views) ---
pub const OFF_PAL = memmap.OFF_PAL;
pub const OFF_VRAM = memmap.OFF_VRAM;
pub const OFF_PFB = memmap.OFF_PFB;
pub const PAL_BYTES = memmap.PAL_BYTES;
pub const VRAM_BYTES = memmap.VRAM_BYTES;
/// The machine version this SDK describes (the running machine's is hwVersion(), not in the system table).
pub const ZM_HW_VERSION = memmap.ZM_HW_VERSION;
pub const NORMAL_FB_BYTES = memmap.NORMAL_FB_BYTES;
pub const FULLSCREEN_FB_BYTES = memmap.FULLSCREEN_FB_BYTES;
pub const CART_RAM_BASE = memmap.CART_RAM_BASE;
pub const CART_RAM_TOP = memmap.CART_RAM_TOP;
pub const CART_RAM_BYTES = memmap.CART_RAM_BYTES;
pub const ROM_RAM_BASE = memmap.ROM_RAM_BASE;
pub const ROM_RAM_TOP = memmap.ROM_RAM_TOP;
pub const ROM_RAM_BYTES = memmap.ROM_RAM_BYTES;
pub const defaultFbBase = memmap.defaultFbBase;
pub const REG_RESOLUTION = memmap.REG_RESOLUTION;
pub const REG_BACKGROUND = memmap.REG_BACKGROUND;
pub const REG_GLOBAL_HBL_ID = memmap.REG_GLOBAL_HBL_ID;
pub const REG_FB_HBL_ID = memmap.REG_FB_HBL_ID;
pub const REG_FB_HBL_POS = memmap.REG_FB_HBL_POS;
pub const REG_FB_STRIDE = memmap.REG_FB_STRIDE;
pub const REG_FB_BASE = memmap.REG_FB_BASE;
pub const REG_HSCROLL = memmap.REG_HSCROLL;
pub const REG_FB_MODE = memmap.REG_FB_MODE;
pub const REG_RES_FLICKER = memmap.REG_RES_FLICKER;
pub const REG_BEAM_COUNT = memmap.REG_BEAM_COUNT; // 1.6.0 BEAM: mid-line colour-0 writes
pub const REG_BEAM_DROPPED = memmap.REG_BEAM_DROPPED;
pub const REG_RAM_ARENA_TOP = memmap.REG_RAM_ARENA_TOP; // 1.7.0 RAM arena (hwRamAlloc)
pub const REG_RAM_ALLOC_FAILS = memmap.REG_RAM_ALLOC_FAILS;
pub const REG_FB_HBL_PURE = memmap.REG_FB_HBL_PURE; // 1.8.0 the plane's HBL handler is pure
pub const REG_FB_COPPER = memmap.REG_FB_COPPER; // 1.9.0 the plane's copper list (machine/copper.zig)
pub const OFF_BEAM_TABLE = memmap.OFF_BEAM_TABLE;
pub const BEAM_MAX = memmap.BEAM_MAX;
pub const BEAM_GRID = memmap.BEAM_GRID;
pub const BEAM_MIN_GAP = memmap.BEAM_MIN_GAP;
pub const FB_MODE_NORMAL = memmap.FB_MODE_NORMAL;
pub const FB_MODE_FULLSCREEN = memmap.FB_MODE_FULLSCREEN;
pub const FB_MODE_SCROLL = memmap.FB_MODE_SCROLL;
pub const FB_MODE_MEDIUM = memmap.FB_MODE_MEDIUM;
pub const FB_MODE_OVERSCAN = memmap.FB_MODE_OVERSCAN;
pub const FB_MODE_TRUECOLOR = memmap.FB_MODE_TRUECOLOR; // 1.15.0 RGB565 planes (docs/hardware/HW_API.md)
pub const FB_MODE_TRUECOLOR_FULL = memmap.FB_MODE_TRUECOLOR_FULL;
pub const TRUECOLOR_STRIDE = memmap.TRUECOLOR_STRIDE;
pub const TRUECOLOR_FULL_STRIDE = memmap.TRUECOLOR_FULL_STRIDE;
pub const TRUECOLOR_FB_BYTES = memmap.TRUECOLOR_FB_BYTES;
pub const TRUECOLOR_FULL_FB_BYTES = memmap.TRUECOLOR_FULL_FB_BYTES;
pub const REG_TC_FADE = memmap.REG_TC_FADE; // 1.16.0 the true-colour fade (docs/hardware/HW_API.md)
pub const REG_TC_OFS_R = memmap.REG_TC_OFS_R;
pub const REG_TC_OFS_G = memmap.REG_TC_OFS_G;
pub const REG_TC_OFS_B = memmap.REG_TC_OFS_B;
pub const REG_BLEND = memmap.REG_BLEND; // 1.22.0 blend modes + the true-colour key (docs/hardware/HW_API.md "Blend modes")
pub const REG_TC_KEY = memmap.REG_TC_KEY;
pub const BLEND_ALPHA = memmap.BLEND_ALPHA;
pub const BLEND_ADD = memmap.BLEND_ADD;
pub const BLEND_SUB = memmap.BLEND_SUB;
pub const BLEND_MUL = memmap.BLEND_MUL;
pub const BLEND_KEY = memmap.BLEND_KEY;
pub const TC_FADE_WHITE = memmap.TC_FADE_WHITE;
pub const OVERSCAN_MAGIC_X = memmap.OVERSCAN_MAGIC_X;
pub const OVERSCAN_X_TOL = memmap.OVERSCAN_X_TOL;
pub const RES_MEDIUM = memmap.RES_MEDIUM;
pub const MEDIUM_WIDTH = memmap.MEDIUM_WIDTH;
pub const MEDIUM_HEIGHT = memmap.MEDIUM_HEIGHT;
pub const MEDIUM_PLANES = memmap.MEDIUM_PLANES;
pub const MEDIUM_FB_BYTES = memmap.MEDIUM_FB_BYTES;
pub const MEDIUM_FULL_FB_BYTES = memmap.MEDIUM_FULL_FB_BYTES;
pub const RASTER_WIDTH = memmap.RASTER_WIDTH;
pub const RASTER_HEIGHT = memmap.RASTER_HEIGHT;
pub const RASTER_VIS_WIDTH = memmap.RASTER_VIS_WIDTH;
pub const RASTER_VIS_HEIGHT = memmap.RASTER_VIS_HEIGHT;
pub const RES_PLANES = memmap.RES_PLANES;
pub const RES_TRUECOLOR = memmap.RES_TRUECOLOR;
pub const RES_DESK = memmap.RES_DESK; // 1.17.0 the desk mode (docs/hardware/HW_API.md "Desk mode")
pub const DESK_WIDTH = memmap.DESK_WIDTH;
pub const DESK_HEIGHT = memmap.DESK_HEIGHT;
pub const DESK_FB_BYTES = memmap.DESK_FB_BYTES;
pub const HBL_GLOBAL_ID = memmap.HBL_GLOBAL_ID;
pub const STRIDE_NORMAL = memmap.STRIDE_NORMAL;
pub const STRIDE_FULLSCREEN = memmap.STRIDE_FULLSCREEN;

// --- blitter register block + command/control/minterm constants (see BLITTER_HW_SPEC) ---
pub const OFF_BLIT = memmap.OFF_BLIT;
pub const BLIT_COMMAND = memmap.BLIT_COMMAND;
pub const BLIT_MINTERM = memmap.BLIT_MINTERM;
pub const BLIT_CON = memmap.BLIT_CON;
pub const BLIT_STATUS = memmap.BLIT_STATUS;
pub const BLIT_COLOR = memmap.BLIT_COLOR;
pub const BLIT_BG_COLOR = memmap.BLIT_BG_COLOR;
pub const BLIT_COLOR_KEY = memmap.BLIT_COLOR_KEY;
pub const BLIT_CON2 = memmap.BLIT_CON2;
pub const CON2_SRC_ABS = memmap.CON2_SRC_ABS;
pub const CON2_FILL_MT = memmap.CON2_FILL_MT;
pub const CON2_HALFTONE_EN = memmap.CON2_HALFTONE_EN;
pub const BLIT_A_BASE = memmap.BLIT_A_BASE;
pub const BLIT_A_STRIDE = memmap.BLIT_A_STRIDE;
pub const BLIT_B_BASE = memmap.BLIT_B_BASE;
pub const BLIT_B_STRIDE = memmap.BLIT_B_STRIDE;
pub const BLIT_C_BASE = memmap.BLIT_C_BASE;
pub const BLIT_C_STRIDE = memmap.BLIT_C_STRIDE;
pub const BLIT_D_BASE = memmap.BLIT_D_BASE;
pub const BLIT_D_STRIDE = memmap.BLIT_D_STRIDE;
pub const BLIT_W = memmap.BLIT_W;
pub const BLIT_H = memmap.BLIT_H;
pub const BLIT_X0 = memmap.BLIT_X0;
pub const BLIT_Y0 = memmap.BLIT_Y0;
pub const BLIT_X1 = memmap.BLIT_X1;
pub const BLIT_Y1 = memmap.BLIT_Y1;
pub const BLIT_X2 = memmap.BLIT_X2;
pub const BLIT_Y2 = memmap.BLIT_Y2;
pub const BLIT_CLIP_X = memmap.BLIT_CLIP_X;
pub const BLIT_CLIP_Y = memmap.BLIT_CLIP_Y;
pub const BLIT_CLIP_W = memmap.BLIT_CLIP_W;
pub const BLIT_CLIP_H = memmap.BLIT_CLIP_H;
pub const BLIT_HALFTONE = memmap.BLIT_HALFTONE;
pub const BLIT_CYCLES = memmap.BLIT_CYCLES;
pub const BLIT_ASYNC = memmap.BLIT_ASYNC; // board only: hwBlit may return before the op ends
pub const BLIT_Q_START = memmap.BLIT_Q_START; // 1.11.0 QUEUE: first ring word
pub const BLIT_Q_COUNT = memmap.BLIT_Q_COUNT; // 1.11.0 QUEUE: words in the list
pub const OFF_BLIT_QUEUE = memmap.OFF_BLIT_QUEUE;
pub const BLIT_QUEUE_WORDS = memmap.BLIT_QUEUE_WORDS;
pub const BLIT_CMD_NOP = memmap.BLIT_CMD_NOP;
pub const BLIT_CMD_BLIT = memmap.BLIT_CMD_BLIT;
pub const BLIT_CMD_FILL = memmap.BLIT_CMD_FILL;
pub const BLIT_CMD_LINE = memmap.BLIT_CMD_LINE;
pub const BLIT_CMD_TRIANGLE = memmap.BLIT_CMD_TRIANGLE;
pub const BLIT_CMD_QUEUE = memmap.BLIT_CMD_QUEUE;
// CHISEL v2 (1.11.0): AFFINE / MAP and the small-ops bundle (memmap.zig "CHISEL v2", libs/zig/chisel_v2.zig)
pub const BLIT_CMD_AFFINE = memmap.BLIT_CMD_AFFINE;
pub const BLIT_CMD_MAP = memmap.BLIT_CMD_MAP;
pub const BLIT_CMD_POLY = memmap.BLIT_CMD_POLY; // 1.21.0, capability chisel_poly (libs/zig/chisel_poly.zig)
pub const BLIT_POLY_BYTES = memmap.BLIT_POLY_BYTES;
pub const BLIT_POLY_MAXV = memmap.BLIT_POLY_MAXV;
pub const BLIT_U_MASK = memmap.BLIT_U_MASK;
pub const BLIT_V_MASK = memmap.BLIT_V_MASK;
pub const BLIT_SPAN_BASE = memmap.BLIT_SPAN_BASE;
pub const BLIT_SPAN_COUNT = memmap.BLIT_SPAN_COUNT;
pub const BLIT_SPAN_BYTES = memmap.BLIT_SPAN_BYTES;
pub const BLIT_U_OFF = memmap.BLIT_U_OFF;
pub const BLIT_V_OFF = memmap.BLIT_V_OFF;
pub const BLIT_COLL = memmap.BLIT_COLL;
pub const CON2_MIRROR_X = memmap.CON2_MIRROR_X;
pub const CON2_MIRROR_Y = memmap.CON2_MIRROR_Y;
pub const CON2_COLL_EN = memmap.CON2_COLL_EN;
pub const CON2_TEX_CLIP = memmap.CON2_TEX_CLIP;
pub const CON2_FILL_CARRY = memmap.CON2_FILL_CARRY;
pub const CON_USEA = memmap.CON_USEA;
pub const CON_USEB = memmap.CON_USEB;
pub const CON_USEC = memmap.CON_USEC;
pub const CON_KEY_EN = memmap.CON_KEY_EN;
pub const CON_IFE = memmap.CON_IFE;
pub const CON_EFE = memmap.CON_EFE;
pub const CON_DESC = memmap.CON_DESC;
pub const CON_CLIP_EN = memmap.CON_CLIP_EN;
pub const MT_A = memmap.MT_A;
pub const MT_B = memmap.MT_B;
pub const MT_C = memmap.MT_C;
pub const MT_COOKIE = memmap.MT_COOKIE;
pub const MT_XOR_BC = memmap.MT_XOR_BC;
pub const MT_OR_BC = memmap.MT_OR_BC;
pub const MT_CLEAR = memmap.MT_CLEAR;
pub const MT_SET = memmap.MT_SET;

// --- video hardware entry points (implemented in machine-video.wasm) ---
pub extern fn hwVideoBase() i32; // base of the video hardware region
pub extern fn hwInit() void; // reset registers/planes
pub extern fn hwClear() void; // fill PFB with BACKGROUND, run GLOBAL_HBL per row
pub extern fn hwRenderPlane(plane: u32) void; // composite one enabled LFB -> PFB
pub extern fn hwBlit() void; // execute the blitter COMMAND in the register block
pub extern fn hwBorderX() u32; // physical border width (host pointer mapping)
pub extern fn hwBorderY() u32;
pub extern fn hwPhysicalPtr() i32; // pointer to PFB for the host to blit
pub extern fn hwPlanesNumber() u8;
pub extern fn hwPhysWidth() u32;
pub extern fn hwPhysHeight() u32;
pub extern fn hwVersion() u32; // ZM_HW_VERSION
// 1.22.0, the machine's mixer for blend modes (for hosts; docs/hardware/HW_API.md "Blend modes"):
pub extern fn hwMixActive() u32; // 1: show the machine's picture, not a canvas a plane
pub extern fn hwMixBegin() void; // the picture := the tube
pub extern fn hwMixPlane(plane: u32) void; // fold the PFB (after hwRenderPlane(plane)) into it
pub extern fn hwMixPtr() i32; // the 800x280 RGBA picture
pub extern fn hwMixLine(plane: u32, line: u32) u32; // plane's line record: mode [1:0], drawn [2], full [3]
pub extern fn hwDeskAvailable() u32; // 1.17.0: 1 where RES_DESK shows (0 on an older board bitstream)
// 1.18.0, SPIKE: ASTROLABE, the f64 coprocessor (docs/hardware/studies/ARM_FPU_COPROC.md): `count` descriptors at `desc`
pub extern fn hwAstro(desc: u32, count: u32) u32;
pub const astro = @import("astro.zig"); // its descriptor and ops
// 1.19.0 (system table 1.28): the capability word, which optional units exist (docs/hardware/ABI_RULES.md): ask, don't guess
pub extern fn hwCaps() u32;
pub const caps = @import("caps.zig"); // its bits

// --- RAM instructions ---
// How much of the cart's RAM window [CART_RAM_BASE, CART_RAM_TOP) is left. The
// window holds this cart's static data AND its stack, and running past the top
// corrupts the video region silently instead of trapping — so size big buffers
// against hwRamFree() rather than a constant. hwRamFree() returns 0 when the
// host has not declared the cart's high-water (an old loader), which is
// deliberately indistinguishable from "full": treat 0 as "take nothing".
pub extern fn hwRamBase() u32; // first byte of the cart's window (0x100000)
pub extern fn hwRamTop() u32; // first byte ABOVE it (= the video region)
pub extern fn hwRamSize() u32; // the whole window, in bytes (3 MiB since HW 1.13.0)
pub extern fn hwRamUsed() u32; // this cart's static data + stack + RAM arena
pub extern fn hwRamFree() u32; // what is left below the video region, above the arena

// --- RAM arena (1.7.0) ---
// malloc for a cart. A module-scope `var buf: [N]u8 = undefined;` costs N bytes
// of the cart binary AND of the window (imported memory: the linker writes the
// zeros out); these cost nothing until called. A bump allocator above the cart's
// high-water: hwRamAlloc returns ZEROED memory aligned to `alignment` (a power
// of two, 1..65536), or 0 when it cannot, and every refusal bumps
// hwRamAllocFailures(). Nothing is freed singly: hwRamMark() then
// hwRamRelease(mark) frees everything allocated in between (one region reused
// per demo part). A new cart (boot, chainload, swap) starts with an empty arena.
// ZigOS wraps it as zg.mem (an std.mem.Allocator plus zg.mem.alloc(T, n)).
pub extern fn hwRamAlloc(bytes: u32, alignment: u32) u32; // address, or 0 (counted)
pub extern fn hwRamMark() u32; // the arena's current top (0 = no arena: high-water undeclared)
pub extern fn hwRamRelease(mark: u32) void; // free back to a mark (a bad mark is refused + counted)
pub extern fn hwRamAllocFailures() u32; // refused allocs/releases since this cart was loaded

// The ROM chip's own window, above the video region (Phase 2). Reports 0 until
// a rom.wasm is fitted — an app asking about a ROM that is not there gets the
// same answer as an app asking about a full one: take nothing.
pub extern fn hwRomRamBase() u32;
pub extern fn hwRomRamTop() u32;
pub extern fn hwRomRamSize() u32;
pub extern fn hwRomRamUsed() u32;
pub extern fn hwRomRamFree() u32;
