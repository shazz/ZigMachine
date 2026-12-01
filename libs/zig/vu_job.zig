// --------------------------------------------------------------------------
// zg.vu: jobs for PEREGRINE's VU1 (system table 1.31, capability bit 9 `vu1`, R85 phase C,
// docs/hardware/studies/PEREGRINE_VU.md). A cart's geometry on a second core: the cart ships the VU's
// program on its own disk (like a PS2 game's VU microcode), loads it into its memory and opens it; then
// each frame it kicks a job (a struct in its memory the program understands), polls for the answer and
// frees what the answer drew. The VU sees the cart's memory at the cart's own offsets.
//   board    the firmware (fpga/cycles/bvu.c) drives the VU's registers (soc/zm_vu_regs.py)
//   others   every op answers 0: no VU (the browser, the native host, KESTREL): the cart serves its
//            jobs itself, from the source the program was built from, so the bytes are the same.
// The rules a cart keeps:
//   - the program is a ZVU file: Header, then its image (linked at the VU's 0x4000_0000); the cart's
//     buffer holds Header.footprint bytes (image + bss + stack), 4 KiB aligned, all inside its memory;
//   - one job in flight: a job's struct is not rewritten before done() says it was answered;
//   - everything a job reads is written before kick(); nothing it writes is read before done()
//     (the firmware drops ZIGGY's D-cache then);
//   - free(k) once the k-th job's output has been consumed (the VU's next answer may overwrite it).
// --------------------------------------------------------------------------
const caps = @import("caps.zig");

extern fn hostVuJob(op: u32, arg: u32) u32;

pub const OPEN: u32 = 0; // arg: the cart offset of the program's Header (its image follows). 1: the VU runs it
pub const KICK: u32 = 1; // arg: the job's cart offset. 1: kicked
pub const DONE: u32 = 2; // arg: k. 1: k jobs answered (ZIGGY's D-cache dropped); 0: not yet; 2: the VU faulted
pub const FREE: u32 = 3; // arg: k. the k-th job's output is consumed
pub const CLOSE: u32 = 4; // the VU stops (reset)

pub const MAGIC: u32 = 0x50565A4D; // "MZVP"

/// A ZVU file's header, 4-aligned, before the image (tools/racer/vu_program.sh writes it).
pub const Header = extern struct {
    magic: u32 = MAGIC,
    image: u32, // bytes of the image after this header
    footprint: u32, // bytes the program's window needs: image + bss + stack (its __vu_end - 0x4000_0000)
    stamp: u32, // the job layout + source hash it was built with (the cart's job carries its own; a mismatch is refused)
};

/// A VU is there to ask (the capability word): else serve the jobs in the cart.
pub fn present() bool {
    return caps.has(.vu1);
}

/// Start the program whose Header is at `hdr` (the image right after it, `footprint` bytes in all). False: no VU or refused.
pub fn open(hdr: *const Header) bool {
    if (!present() or hdr.magic != MAGIC) return false;
    return hostVuJob(OPEN, @intCast(@intFromPtr(hdr))) == 1;
}

pub fn kick(job: *const anyopaque) bool {
    return hostVuJob(KICK, @intCast(@intFromPtr(job))) == 1;
}

/// 1: k jobs answered; 0: not yet; 2: the VU faulted (the cart takes the job back and serves it).
pub fn done(k: u32) u32 {
    return hostVuJob(DONE, k);
}

pub fn free(k: u32) void {
    _ = hostVuJob(FREE, k);
}

pub fn close() void {
    _ = hostVuJob(CLOSE, 0);
}
