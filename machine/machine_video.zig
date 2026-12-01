// --------------------------------------------------------------------------
// machine-video.wasm entry point (SEALED).
//
// Exports the hw* video ABI (see sdk/hardware.zig). Instantiated by the host on
// the main thread, sharing ONE WebAssembly.Memory with the demo module. Imports
// only env.memory and env.hblDispatch (routed by the host to the demo module).
// --------------------------------------------------------------------------
const video = @import("video.zig");
const blitter = @import("blitter.zig");
const memmap = @import("sdk/memmap.zig");
const caps = @import("sdk/caps.zig");

export fn hwVideoBase() i32 {
    return @intCast(video.basePtr());
}
export fn hwInit() void {
    video.reset();
}
export fn hwClear() void {
    video.clear();
}
export fn hwRenderPlane(plane: u32) void {
    video.renderPlane(@intCast(plane));
}
// The desk mode (HW 1.17.0, video_desk.zig): while RESOLUTION = RES_DESK the host shows
// hwRenderDesk(0) and hwRenderDesk(1), each 640x240 RGBA in the PFB, instead of the raster.
export fn hwDeskActive() u32 {
    return @intFromBool(video.deskActive());
}
export fn hwRenderDesk(half: u32) void {
    video.renderDesk(half);
}
// The bars around the desk picture (80 px a side, 60 lines above and below the 640x480 in the
// 800x600 output): REG_BACKGROUND as RGBA, alpha 255. The host paints them and hashes them.
export fn hwDeskBars() u32 {
    return video.deskBars();
}
// Whether this machine shows the desk mode: yes in the browser and the native host; on the
// board the firmware declares its bitstream's capability bit at boot (fpga/cycles/bmain.c), so a
// cart asks before it switches. A hardware property: hwInit() leaves it alone.
var desk_available: u32 = 1;
var caps_word: u32 = caps.EMULATED; // every unit the machine emulates: not VU1 (machine/sdk/caps.zig)
export fn hwDeskAvailable() u32 {
    return desk_available & @intFromBool(caps.has(caps_word, .desk));
}
export fn hwSetDeskAvailable(available: u32) void {
    desk_available = @intFromBool(available != 0);
}
// The capability word (HW 1.19.0, machine/sdk/caps.zig): the optional units this machine has. The browser and the
// native host leave every emulated bit set (caps.EMULATED: all but vu1); the board's firmware declares its bitstream's, and a "capabilities off" run
// sets 0. DESK is hwDeskAvailable's (both read the same two inputs), so the two never disagree.
export fn hwCaps() u32 {
    return caps_word & ~(caps.bit(.desk) * (1 - desk_available));
}
export fn hwSetCaps(word: u32) void {
    caps_word = word & caps.ALL;
}
// The machine's mixer (HW 1.22.0, video_blend.zig): when hwMixActive() says a plane blends (ADD / SUB / MUL,
// now or since the cart was declared), the host shows the machine's picture instead of stacking a canvas a
// plane: hwMixBegin() after hwClear, hwMixPlane(i) after each hwRenderPlane(i) of an enabled plane, then the
// 800x280 RGBA picture at hwMixPtr(). hwMixLine(i, y) is plane i's line record (video_blend.Line: mode [1:0],
// drawn [2], full [3]) for the recorders (fpga/tools/video_dump).
export fn hwMixActive() u32 {
    return @intFromBool(video.mixActive());
}
export fn hwMixBegin() void {
    video.mixBegin();
}
export fn hwMixPlane(plane: u32) void {
    if (plane < memmap.NB_PLANES) video.mixPlane(plane);
}
export fn hwMixPtr() i32 {
    return @intCast(video.mixPicture());
}
export fn hwMixLine(plane: u32, line: u32) u32 {
    if (plane >= memmap.NB_PLANES or line >= memmap.RASTER_HEIGHT) return 0;
    return video.mixLine(plane, line);
}
export fn hwBlit() void {
    blitter.execute();
}
export fn hwPhysicalPtr() i32 {
    return @intCast(video.pfbBytePtr());
}
export fn hwPlanesNumber() u8 {
    return memmap.NB_PLANES;
}
export fn hwPhysWidth() u32 {
    return memmap.RASTER_WIDTH; // 800 — the actual raster the host blits
}
export fn hwPhysHeight() u32 {
    return memmap.RASTER_HEIGHT; // 280
}
// Physical border widths, so the host can map a mouse position into the visible
// area (physical-visible coords 0..RASTER_VIS_WIDTH / 0..RASTER_VIS_HEIGHT).
export fn hwBorderX() u32 {
    return memmap.RASTER_BORDER_X; // 80
}
export fn hwBorderY() u32 {
    return memmap.RASTER_BORDER_Y; // 40
}
export fn hwVersion() u32 {
    return memmap.ZM_HW_VERSION;
}

// --- RAM instructions (see video.zig / memmap.REG_CART_HIGH) ---
// The host declares the loaded cart's data+stack high-water once, at load time;
// the cart then asks the machine how much of its window is left instead of
// guessing (which is how a 1 MB sample buffer silently ran into the video region
// and trapped the machine on boot).
export fn hwSetCartHigh(high: u32) void {
    video.setCartHigh(high);
    video.mixForget(); // a new cart: no blend mode seen yet
}
export fn hwRamBase() u32 {
    return memmap.CART_RAM_BASE;
}
export fn hwRamTop() u32 {
    return memmap.CART_RAM_TOP;
}
export fn hwRamSize() u32 {
    return memmap.CART_RAM_BYTES;
}
export fn hwRamUsed() u32 {
    return video.ramUsed();
}
export fn hwRamFree() u32 {
    return video.ramFree();
}

// --- RAM arena (1.7.0, machine/arena.zig) ---
// malloc for a cart: zeroed memory above its high-water instead of a zero-filled
// static the linker writes byte for byte into the cart binary.
export fn hwRamAlloc(bytes: u32, alignment: u32) u32 {
    return video.ramAlloc(bytes, alignment);
}
export fn hwRamMark() u32 {
    return video.ramMark();
}
export fn hwRamRelease(mark: u32) void {
    video.ramRelease(mark);
}
export fn hwRamAllocFailures() u32 {
    return video.ramAllocFailures();
}

// --- ROM chip RAM (Phase 2) ---
// The ROM gets its own window ABOVE the video region, so an app's 3 MiB stays the
// app's. Reports 0 until a rom.wasm is actually fitted and declared.
export fn hwSetRomHigh(high: u32) void {
    video.setRomHigh(high);
}
export fn hwRomRamBase() u32 {
    return memmap.ROM_RAM_BASE;
}
export fn hwRomRamTop() u32 {
    return memmap.ROM_RAM_TOP;
}
export fn hwRomRamSize() u32 {
    return memmap.ROM_RAM_BYTES;
}
export fn hwRomRamUsed() u32 {
    return video.romRamUsed();
}
export fn hwRomRamFree() u32 {
    return video.romRamFree();
}
// ASTROLABE (HW 1.18.0, SPIKE: docs/hardware/studies/ARM_FPU_COPROC.md): the f64 coprocessor's descriptors.
// Here the machine computes them itself; the board's firmware wraps this export and hands
// them to the ARM (fpga/cycles/bastro.c), falling back to this code.
export fn hwAstro(desc: u32, count: u32) u32 {
    const base: [*]allowzero u8 = @ptrFromInt(0);
    return @import("astro.zig").run(.{ .ptr = base, .size = memmap.ROM_RAM_TOP }, desc, count);
}
