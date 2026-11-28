// The PEREGRINE boot's baked data (cart 169 `aurora_boot_peregrine`, the same player as cart 161): the stooping
// falcon and the name "Peregrine" (`tools/boot/aurora_bake.py --bird peregrine` writes peregrine/), with KESTREL's
// sky, aurora and sound, which no bird changes (the baker refuses a PEREGRINE bake whose copies of them differ).
// aurora.msk rides on the floppy as AURORA.MSK, the same file as cart 161's (tools/mkdisks.sh).
pub const meta = @import("peregrine/aurora_meta.zig");
pub const sky = @embedFile("sky.zx0"); // the 565 base picture, 400x280, ZX0 (KESTREL's)
pub const aurora_idx = @embedFile("aurora.idx"); // AURORA.MSK's container offsets (KESTREL's)
pub const overlay = @embedFile("peregrine/overlay.bin"); // the PEREGRINE star plane's changed bytes per 60 Hz frame
pub const pcm = @embedFile("boot.raw"); // signed 8-bit mono, meta.SAMPLE_RATE Hz (KESTREL's)
