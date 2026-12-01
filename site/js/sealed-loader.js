// --------------------------------------------------------------------------
// Sealed-hardware host (main thread).
//
// Instantiates TWO wasm modules over ONE shared WebAssembly.Memory:
//   - machine-video.wasm : the sealed hardware (render pipeline). Exports hw*.
//   - demo.wasm          : the open ZigOS + effects + scene. Exports boot/frame.
//
// The machine calls back into the demo via env.hblDispatch at each HBL point.
// Per frame: machine.hwClear() -> demo.frame(dt) -> machine.hwRenderPlane(i) per
// enabled plane -> blit the physical framebuffer to canvas[i].
//
// Audio is unchanged: the standalone audio.wasm still runs on the AudioWorklet
// thread; JS mirrors its YM regs / player mode / scopes into the demo module.
// --------------------------------------------------------------------------

// MUST match machine/sdk/memmap.zig SHARED_PAGES. HW 1.13.0: 3 MiB cart window + 1 MiB
// VRAM + PFB + the 2 MiB ROM window (8 MiB). Raising it is a BREAKING change for carts
// packed against the old value — a cart declares the imported memory's
// initial/max, so it refuses a memory bigger than its max. Repack with
// tools/mkdisks.sh (node apps/harness/disk_check.mjs catches it).
const SHARED_PAGES = 128;

// Cache-bust every wasm fetch with the page-load time, so a rebuilt .wasm is
// always picked up on reload (mobile browsers cache the 1.9 MB blob hard and
// otherwise keep serving the stale one). See notes/zigmachine-workflow-cache.
const BUST = "?t=" + Date.now();

const memory = new WebAssembly.Memory({ initial: SHARED_PAGES, maximum: SHARED_PAGES });

const text_decoder = new TextDecoder();
let console_log_buffer = "";

let machine = null;   // machine-video.wasm exports
let rom = null;       // rom.wasm exports — the ROM chip's flat app-facing ABI
let demo = null;      // demo.wasm exports
let demoImports = null; // env wired to machine + host — reused on cart swap
let swapping = false; // a cartridge swap (disk boot) is in flight
// A cart that trapped (e.g. memory access out of bounds) is never called again;
// the loop stays alive so +/- and the menu can still swap in another cart.
let cartTrapped = false;
let diskApp = false; // GEM was booted for an app-disk -> FLOPPY opens the app
let diskDirSet = false; // handed GEM the FAT directory for the FLOPPY window yet
const text_encoder = new TextEncoder();
let requestId = null;

// --- console/env imports shared by both modules ---
function consoleWrite(ptr, len) {
    const arr8 = new Uint8Array(memory.buffer, ptr, len);
    console_log_buffer += text_decoder.decode(arr8);
}
function consoleFlush() {
    if (console_log_buffer.length) { console.log(console_log_buffer); console_log_buffer = ""; }
}
function throwError(ptr, len) {
    const arr8 = new Uint8Array(memory.buffer, ptr, len);
    throw new Error(text_decoder.decode(arr8));
}
function consoleLogJS(ptr, len) {
    console.log(text_decoder.decode(new Uint8Array(memory.buffer, ptr, len)));
}

// --------------------------------------------------------------------------
// Floppy drive: mount a ZigMachine disk image (docs/guide/FLOPPY_DISK.md), verify the
// executable boot sector ($1234 checksum, ST-style), and return the boot cart's
// wasm bytes. v1 reads the whole image up front; block streaming comes later.
// --------------------------------------------------------------------------
let mountedDisk = null; // { buf, files: {NAME: {start,len}} } — the currently inserted disk

// A bare file name from a URL parameter (?disk=demo-x.zmd, ?demo=demo-x.wasm, ?c=kos-c.img: links
// made before the site had folders) lives in its folder; a path with a "/" is taken as given.
function siteUrl(name, dir) {
    return name.includes("/") ? name : dir + name;
}

async function mountDisk(url) {
    return mountDiskBytes(new Uint8Array(await fetch(url + BUST).then((r) => r.arrayBuffer())), url);
}

// Insert a disk image held in memory: a fetched URL or a visitor's upload
// (upload-cart.js) go through this same parse, so both leave the drive in the
// same state for diskReadBlock. The parser is site/js/zmdisk.js (shared with the
// node checks). v1: "ZMDISK" boot sector at $0, $1234 = bootable, $0000 = data
// disk (GEM). v2: the 1 KB boot sector IS a wasm module that chainloads the cart
// (swapCart req 2) from the descriptor at $400. Returns { bootable, cart[, v2] }.
function mountDiskBytes(buf, name) {
    if (!globalThis.ZMDisk) throw new Error(`zmdisk.js not loaded: cannot mount ${name}`);
    let d;
    try {
        d = globalThis.ZMDisk.parseDisk(buf, name);
    } catch (e) { // not a .zmd: a raw FAT image (an .ST, a floppy) is a data disk the desktop reads
        const fat = globalThis.ZMKos && ZMKos.fatImage(buf);
        if (!fat) throw e;
        mountedDisk = fat;
        console.log(`Mounted "${name}" as a FAT disk image (${buf.length >> 10} KB): the desktop reads it`);
        return { bootable: false, fat: true };
    }
    mountedDisk = d.mounted;
    if (d.v2) {
        const kind = d.osAfterBoot ? "executable boot sector, then GEM (data disk)" : d.bootable ? "executable boot sector" : "data disk";
        console.log(`Mounted v2 "${d.title}" — ${kind}, ${d.nFiles} FAT file(s)`);
        return { bootable: d.bootable, v2: true, cart: d.cart };
    }
    console.log(`Mounted "${d.title}" — ${d.bootable ? "bootable" : "DATA disk"}, ${d.nFiles} FAT file(s)`);
    return { bootable: d.bootable, cart: d.cart };
}

// Read a named file from the mounted disk's FAT (streaming a whole file for now).
function diskFile(name) {
    if (!mountedDisk || !mountedDisk.files[name]) return null;
    const { start, len } = mountedDisk.files[name];
    return mountedDisk.buf.subarray(start, start + len);
}

// Disk DRIVE: copy one 512-byte block from the mounted disk into shared memory at
// dstOff (a raw wasm address = byte offset). The machine never holds the disk — it
// asks the drive for a block at a time (docs/guide/FLOPPY_DISK.md "Drive ABI"). Returns
// bytes copied (0 = past end / no disk).
function diskReadBlock(block, dstOff) {
    if (!mountedDisk) return 0;
    const start = (block >>> 0) * 512; // the i32 is a u32 block: >= 2^31 is past the end, not from it
    const src = mountedDisk.buf.subarray(start, start + 512);
    if (src.length === 0) return 0;
    new Uint8Array(memory.buffer, dstOff, src.length).set(src);
    return src.length;
}

// KOS's C: (docs/os/KOS_FAT.md F5): env.kosDriveRead(unit, sector, count, dst) copies `count`
// 512-byte sectors of unit 2 from the C: image (kosMountC) into shared memory at dst; the
// answer is the sectors read, 0 for any refusal (no image, another unit, count 0 or over 64, a
// run past the image, a dst off a word or past the memory), all or nothing: the rules of the
// native host (fpga/host/disk.h host_kos_drive_read) and of the board's glass (kos_drive.zig).
let kosC = null;
function kosMountC(buf) { kosC = buf; }
// C:'s writes (docs/os/KOS_GEMDOS.md §7): env.kosFileOp(req) hands KFS (site/kos-cfs.wasm, through
// site/js/kos-cfile.js) a whole-file request; it edits the image above in memory, as glass edits the
// card on the board. No image: EDRIVE. The page's clock stamps what it writes.
let kosCOp = null;
async function kosMountCWrites() {
    const mod = await WebAssembly.compile(await fetch("kos-cfs.wasm" + BUST).then((r) => r.arrayBuffer()));
    kosCOp = ZMKosFile.make(() => memory.buffer, kosC, mod);
    const d = new Date();
    kosCOp.stamp(d.getHours() << 11 | d.getMinutes() << 5 | d.getSeconds() >> 1,
        (d.getFullYear() - 1980) << 9 | (d.getMonth() + 1) << 5 | d.getDate());
}
function kosFileOp(req) { return kosCOp ? kosCOp(req) : -46; }
// ZIGNIC, the network card (docs/os/GEM_NET.md, machine/sdk/net_abi.zig): env.netOp(req) answers from site/js/net-host.js.
// The page has a card only when asked: ?net=peer (the scripted LAN, site/js/net-peer.js); a WebSocket relay later.
// Without one every op answers no_card (-1), and a cart says "no network card".
let netCard = null;
function netMount() {
    const want = typeof location !== "undefined" ? new URLSearchParams(location.search).get("net") : null;
    if (want === "peer" && typeof ZMNet !== "undefined") netCard = ZMNet.make(() => memory.buffer, ZMNetPeer.make());
}
function netOp(req) { return netCard ? netCard(req) : -1; }
function kosDriveRead(unit, sector, count, dst) {
    const n = (count >>> 0) * 512, from = (sector >>> 0) * 512;
    if (!kosC || unit !== 2 || count === 0 || count > 64 || (dst >>> 0) % 4) return 0;
    if (from + n > kosC.length || (dst >>> 0) + n > memory.buffer.byteLength) return 0;
    new Uint8Array(memory.buffer, dst >>> 0, n).set(kosC.subarray(from, from + n));
    return count >>> 0;
}


// Swap the running cartridge: the menu launcher asks to boot a scene's floppy
// (req 1 + a tag), a scene asks to return to the menu (req -1). We mount the disk
// and re-instantiate the demo module over the SAME shared memory (audio untouched);
// scenes skip the boot ROM. The render loop keeps drawing the old cart until this
// resolves, so there's no black frame.
const badCarts = new Set(); // disks that failed to start; do not retry in a loop

// A channel change (+/- on the monitor) is req 1 with the tag supplied by the
// host instead of read from the cart; it tunes in through TV snow (tuneIn).
async function swapCart(req, channelTag) {
    if (swapping) return;
    swapping = true;
    let url = null;
    let failed = false;
    try {
        // ZMKos.BOOT_DRIVE: the POST is over, drive A boots (kosBootDrive).
        if (globalThis.ZMKos && req === ZMKos.BOOT_DRIVE) {
            await kosBootDrive();
            return;
        }
        // req 2 = CHAINLOAD (format v2): the boot sector is done — instantiate this
        // disk's cart (pointer in the descriptor, already parsed) over the same memory.
        // A v2 DATA disk (its descriptor names no cart) is one whose executable boot
        // sector runs and then hands over to the OS, as an ST antivirus sector RTSes
        // to TOS: GEM comes up with the disk in the drive, as req 4 brings it back.
        if (req === 2 && mountedDisk && mountedDisk.chainCart && mountedDisk.chainCart.len === 0) {
            beepStop();
            req = 4;
        }
        if (req === 2 && mountedDisk && mountedDisk.chainCart) {
            beepStop(); // silence the boot-sector tone before the cart takes over
            const { start, len } = mountedDisk.chainCart;
            const bytes = mountedDisk.buf.buffer.slice(start, start + len);
            demo = (await instantiateCart(bytes, "the chainloaded cart")).instance.exports;
            machine.hwInit();
            demo.boot();
            if (demo.skipBoot) demo.skipBoot(); // straight into the cart (boot sector already showed)
            kosDesktop = false;
            heldDirs.clear(); heldKeys.clear(); // the new cart never saw those presses: no releases for them
            swapping = false;
            return;
        }
        // req 3 = RUN A PROGRAM off the mounted disk. GEM launching an app the way
        // TOS does: the program is a FILE in the floppy's FAT, not something linked
        // into the desktop. The disk stays mounted, so the app can read its own data
        // files (ST Replay reads the .RAW sitting next to it).
        //
        // This is also what stops the launch double-click leaking into the app it
        // started: the app used to be already resident, so the second click landed
        // in it. A freshly instantiated cart has no pointer state to inherit.
        if (req === 3) {
            const name = text_decoder.decode(
                new Uint8Array(memory.buffer, demo.getCartTagPtr(), demo.getCartTagLen()));
            // A FAT disk's program (KOS, docs/os/KOS_FAT.md): found by its 8.3 name, read along its chain.
            const fat = mountedDisk && mountedDisk.fat ? ZMKos.fatFile(mountedDisk.buf, name) : null;
            const entry = mountedDisk && !mountedDisk.fat && mountedDisk.files[name];
            if (!entry && !fat) throw new Error(`no program "${name}" on the mounted disk`);
            const bytes = fat ? fat.slice().buffer : mountedDisk.buf.buffer.slice(entry.start, entry.start + entry.len);
            demo = (await instantiateCart(bytes, `${name} (from the disk)`)).instance.exports;
            machine.hwInit();
            demo.boot();
            demo.skipBoot(); // GEM already booted the machine; no second boot screen
            kosDesktop = false;
            heldDirs.clear(); heldKeys.clear(); // the new cart never saw those presses: no releases for them
            swapping = false;
            return;
        }
        // req 4 = back to the OS. An app quitting returns to the desktop it was
        // launched from, with its disk still in the drive — NOT to the menu.
        if (req === 4) {
            demo = (await instantiateCart(
                await fetch("carts/demo-gem.wasm" + BUST).then((r) => r.arrayBuffer()),
                "demo-gem.wasm (back to the OS)")).instance.exports;
            machine.hwInit();
            demo.boot();
            demo.skipBoot();
            heldDirs.clear(); heldKeys.clear(); // the new cart never saw those presses: no releases for them
            diskApp = true;      // the disk is still mounted: FLOPPY still opens it
            diskDirSet = false;  // re-hand GEM the FAT listing
            kosDesktop = true;
            swapping = false;
            return;
        }
        let tag = null;
        if (req === 1) {
            tag = channelTag || text_decoder.decode(
                new Uint8Array(memory.buffer, demo.getCartTagPtr(), demo.getCartTagLen()));
            url = "carts/demo-" + tag + ".zmd";
        } else {
            url = "carts/demo.zmd"; // back to the menu
        }
        if (badCarts.has(url)) return; // already failed once: do not retry every frame
        const { bootable, cart } = await mountDisk(url);
        // A data disk (e.g. ST Replay) isn't bootable — bring up GEM, which opens
        // its app + reads its files. A bootable disk runs its own cart.
        const bytes = bootable ? cart : await fetch("carts/demo-gem.wasm" + BUST).then((r) => r.arrayBuffer());
        demo = (await instantiateCart(bytes, url)).instance.exports;
        machine.hwInit();
        demo.boot();
        // Channel change: snow first (a disk packed before tuneIn existed just starts).
        if (channelTag && demo.tuneIn) demo.tuneIn(TUNE_FRAMES);
        else if (req === 1 && demo.skipBoot) demo.skipBoot(); // scene or data-disk→GEM: straight in (no boot ROM)
        // The deck's name card, over the picture this cart is about to draw. Only
        // for a real cart: a data disk brings up GEM, and req -1 is the menu.
        if (req === 1 && bootable && window.armCartOsd) window.armCartOsd(tag);
        heldDirs.clear(); heldKeys.clear(); // the new cart never saw those presses: no releases for them
        currentTag = tag; // null = the menu
        diskApp = !bootable;            // data disk → GEM's FLOPPY opens its app
        kosDesktop = !bootable;
        diskDirSet = false;            // re-hand GEM the new disk's FAT listing
    } catch (e) {
        // The running cart keeps going. Without remembering the failure the menu
        // would ask for this disk again next frame, and every frame after —
        // which reads as a freeze rather than as an error.
        if (url) badCarts.add(url);
        console.error("cart swap failed:", e);
        failed = true;
    } finally {
        // Every path must release the guard: an early `return` inside the try
        // (a disk already known bad) used to leave `swapping` set forever, and
        // with it +/- and every later swap silently refused.
        swapping = false;
        // The old cart is still the one running: a key that came up during the
        // swap was not released to it (the keyup listener kept it in heldDirs), so
        // release now everything it still holds, or its scene walks on for good.
        if (failed) releaseAll();
    }
}

// --------------------------------------------------------------------------
// TV channels: the monitor's +/- step through site/channels.json (generated by
// tools/channels.py from the menu's catalog), wrapping at both ends — the
// original gh-page behaviour. The swap is an ordinary disk boot (swapCart), so
// the ROM and sound chip are reset exactly as for a menu launch.
// --------------------------------------------------------------------------
const TUNE_FRAMES = 25; // frames of snow before the new channel's picture
// [{tag, title, type}, ...], fetched once. The title and type are what the VHS
// name card prints when the channel comes up (cart-osd.js); nothing else here
// reads them, so a record with only a tag still tunes.
let channels = null;
let currentTag = null;  // tag of the running scene disk, null = menu / other

// The channel list, fetched once. null (logged) if it cannot be had.
async function loadChannels() {
    if (!channels) {
        try {
            channels = await fetch("channels.json" + BUST).then((r) => r.json());
        } catch (e) {
            console.error("no channel list (site/channels.json):", e);
            return null;
        }
    }
    return Array.isArray(channels) && channels.length > 0 ? channels : null;
}

// The channel a fresh page tunes to: ?channel=<tag> if it is one, else the first.
// null only when there is no channel list — the page then boots the menu.
async function firstChannel(wanted) {
    const list = await loadChannels();
    if (!list) return null;
    const has = wanted && list.some((c) => c.tag === wanted);
    if (wanted && !has) console.error(`?channel=${wanted} is not a channel; tuning to ${list[0].tag}`);
    return has ? wanted : list[0].tag;
}

// Tune straight to one channel: the ONE way a channel is changed, by +/- and by
// the cart selector (cart-select.js) alike, so both get the same guard against
// the async swap race, the same snow, audio reset and name card. swapCart sets
// currentTag once the new cart is up, so +/- then step on from it. False when
// refused: a swap already in flight, no machine yet, or not a channel.
async function tuneToChannel(tag) {
    if (swapping || !demo) return false;
    if (!(await loadChannels()) || !channels.some((c) => c.tag === tag)) return false;
    if (swapping) return false; // another swap started while the list loaded
    swapCart(1, tag);
    return true;
}

async function changeChannel(step) {
    if (swapping || !demo) return;
    if (!(await loadChannels())) return;
    const at = channels.findIndex((c) => c.tag === currentTag);
    const next = at < 0 ? 0 : (at + step + channels.length) % channels.length;
    tuneToChannel(channels[next].tag);
}
function nextChannel() { changeChannel(1); }
function previousChannel() { changeChannel(-1); }

// Any import a cart asks for that this host does not implement becomes a LOGGED
// NO-OP instead of a LinkError. The alternative has now bitten three times: add
// or retire one name and every cart built on the other side of the change dies
// at instantiation, which surfaces as a black screen or a boot loop. A missing
// import should cost that one feature, not the machine.
function tolerantEnv(env) {
    return new Proxy(env, {
        has: () => true,
        get(target, key) {
            if (key in target) return target[key];
            if (typeof key !== "string") return undefined;
            console.warn(`host: cart imports "${key}", which this loader does not implement — stubbed`);
            return () => 0;
        },
    });
}

// Tell the machine where this cart's static data + stack end, so hwRamFree()
// can answer truthfully for it (see machine/sdk/memmap.zig REG_CART_HIGH). Only
// the host can know: the number is baked into the cart binary by the linker.
// Every failure here is non-fatal — an undeclared high-water makes hwRamFree()
// report 0 ("take nothing"), which is the safe answer, and never blocks a boot.
function declareCartRam(bytes, what) {
    if (!machine || !machine.hwSetCartHigh) return; // pre-1.2.0 machine
    if (!globalThis.ZMRam) {
        console.warn("wasm_hiwater.js not loaded — hwRamFree() will report 0");
        // Still a NEW cart: declaring 0 also empties the previous cart's RAM
        // arena, so nothing it allocated is handed on (or counted) as ours.
        machine.hwSetCartHigh(0);
        return;
    }
    try {
        const ram = globalThis.ZMRam.cartRam(bytes);
        machine.hwSetCartHigh(ram.known ? ram.high : 0);
        if (ram.over) {
            console.error(`${what}: OVERRUNS the cart RAM window — data+stack end at ` +
                          `0x${ram.high.toString(16)}, past 0x${globalThis.ZMRam.CART_RAM_TOP.toString(16)}. ` +
                          `It will corrupt the video region. Shrink its statics.`);
        } else if (ram.known) {
            console.log(`${what}: RAM ${(ram.used / 1024) | 0} KB used, ` +
                        `${(ram.free / 1024) | 0} KB free of 2048 KB`);
        }
    } catch (e) {
        console.warn(`Cannot measure ${what}'s RAM high-water: ${e.message}`);
        machine.hwSetCartHigh(0);
    }
}

// Instantiate a cart, turning a link failure into a REPORT rather than a freeze.
// A disk packed against an older host import surface fails here; saying which
// import is missing beats a black screen.
// A disk stores its cart ZX0-packed ("ZX0!", see tools/mkdisks.sh): a tenth of
// the size. Unpacking a program is the MACHINE's job, so the ROM chip does it.
// The host only moves bytes: the packed image into the ROM's free RAM, then
// romDepack unpacks it into the cart window (the outgoing program no longer owns
// it), and a copy of the result is instantiated. Anything else passes through.
function unpackCart(bytes, what) {
    const u8 = new Uint8Array(bytes);
    if (u8.length < 10 || u8[0] !== 0x5a || u8[1] !== 0x58 || u8[2] !== 0x30 || u8[3] !== 0x21) return bytes;
    if (!rom || !rom.romDepack) throw new Error(`${what} is packed, but this ROM cannot depack it`);
    if (u8.length > machine.hwRomRamFree())
        throw new Error(`${what}: packed cart (${u8.length} B) does not fit the ROM's free RAM`);
    const src = machine.hwRomRamBase() + machine.hwRomRamUsed();
    new Uint8Array(memory.buffer, src, u8.length).set(u8);
    const dst = machine.hwRamBase();
    const n = rom.romDepack(src, u8.length, dst, machine.hwRamSize());
    if (!n) throw new Error(`${what}: packed cart is corrupt or too big for the cart window`);
    return memory.buffer.slice(dst, dst + n);
}

async function instantiateCart(bytes, what) {
    try {
        bytes = unpackCart(bytes, what);
        const mod = await WebAssembly.instantiate(bytes, demoImports);
        declareCartRam(bytes, what);
        // The outgoing program cannot release its ROM handles — it is already gone.
        // So the machine reclaims them, the way an OS does when a program ends.
        // Without this, MAX_GUI launches exhaust the tables and every ROM call
        // silently becomes a no-op: the app draws, and its dialogs never appear.
        if (rom && rom.romReset) rom.romReset();
        // Same reasoning for the sound chip: the outgoing program cannot stop
        // its own music -- it is already gone -- so the machine silences it.
        // Without this, Escape out of a screen and its tune plays on over the
        // next one. The audio half lives on the worklet thread, so it is a
        // message rather than a call.
        if (audioNode) postStream({ type: "reset" });
        paulaCart = null; // the reset gives the Paula channels back to the machine
        bardCart = null; // ...and ends the outgoing cart's BARD queue (its ring is gone)
        jobCart = false; // ...and its BARD jobs (its block is gone)
        mp3Pending.length = 0; // ...and the outgoing cart's MP3 stream ends with it (the worklet's reset stopped it)
        mp3State = [0, 0, 0];
        streamPlayed = 0; // ...and its stream (the worklet's reset stopped it)
        streamChannels = 1; // ...and the next cart's stream is mono until it starts a stereo one
        sndhResident = null; // ...and the new cart's first zg.sndhCall loads its image
        cartTrapped = false; // a fresh cart runs again
        return mod;
    } catch (e) {
        console.error(`Cannot start ${what}: ${e.message}`);
        alert(`ZigMachine: cannot start ${what}.\n\n${e.message}\n\n` +
              `The disk was probably packed against an older host — rebuild it with tools/mkdisk.py.`);
        throw e;
    }
}

// --------------------------------------------------------------------------
// Instantiate the sealed machine, then the demo (wired to it via shared memory).
// --------------------------------------------------------------------------
async function boot() {
    // The machine's only host import (besides memory) is hblDispatch, which we
    // route back into the demo. The demo instance is assigned before the render
    // loop starts, so the closure is safe.
    const machineImports = {
        env: {
            memory,
            hblDispatch: (id, plane, line, x) => demo.hblDispatch(id, plane, line, x),
        },
    };
    const machineMod = await WebAssembly.instantiateStreaming(fetch("machine-video.wasm" + BUST), machineImports);
    machine = machineMod.instance.exports;
    console.log("Sealed machine-video.wasm loaded, HW version 0x" + machine.hwVersion().toString(16));
    // ?caps=<hex> declares the optional units (docs/hardware/ABI_RULES.md); ?caps=0 is the "capabilities off" run.
    const caps = new URLSearchParams(window.location.search).get("caps");
    if (caps !== null && machine.hwSetCaps) machine.hwSetCaps(parseInt(caps, 16) || 0);

    // The ROM CHIP (Phase 2). Its own module in its own RAM window, linked against
    // the machine exactly like a cart — it imports nothing but memory and two hw*
    // calls. An app's env is wired to its exports below, so an app links none of
    // GEM at all. Instantiation order is machine -> rom -> app, because each one
    // only ever imports from the ones before it.
    const romBytes = await fetch("rom.wasm" + BUST).then((r) => r.arrayBuffer());
    const romMod = await WebAssembly.instantiate(romBytes, {
        env: { memory, hwVideoBase: machine.hwVideoBase, hwBlit: machine.hwBlit },
    });
    rom = romMod.instance.exports;
    // Same declaration the cart gets, for the ROM's own window (REG_ROM_HIGH), so
    // hwRomRamFree() reports the truth instead of "no chip fitted".
    if (globalThis.ZMRam && machine.hwSetRomHigh) {
        const r = globalThis.ZMRam.romRam(romBytes);
        machine.hwSetRomHigh(r.known ? r.high : 0);
        console.log(`rom.wasm loaded — ROM RAM ${(r.used / 1024) | 0} KB used, ` +
                    `${(r.free / 1024) | 0} KB free of 2048 KB`);
    }

    // The demo imports the machine's hwVideoBase (to discover the region) + console.
    demoImports = {
        env: tolerantEnv({
            memory,
            jsConsoleLogWrite: consoleWrite,
            jsConsoleLogFlush: consoleFlush,
            jsThrowError: throwError,
            consoleLogJS: consoleLogJS,
            hwVideoBase: machine.hwVideoBase,
            hwBlit: machine.hwBlit, // sealed 2D blitter (execute COMMAND register)
            // RAM instructions: how much of the cart window is left (see
            // declareCartRam above, which tells the machine where this cart ends).
            hwRamBase: machine.hwRamBase,
            hwRamTop: machine.hwRamTop,
            hwRamSize: machine.hwRamSize,
            hwRamUsed: machine.hwRamUsed,
            hwRamFree: machine.hwRamFree,
            // The RAM arena (1.7.0): malloc above the cart's high-water, emptied
            // by the hwSetCartHigh every cart load makes (declareCartRam).
            hwRamAlloc: machine.hwRamAlloc,
            hwRamMark: machine.hwRamMark,
            hwRamRelease: machine.hwRamRelease,
            hwRamAllocFailures: machine.hwRamAllocFailures,
            // The ROM chip's own window (Phase 2). No rom.wasm is fitted yet, so
            // these report 0 — which reads as "take nothing", the safe answer.
            hwRomRamBase: machine.hwRomRamBase,
            hwRomRamTop: machine.hwRomRamTop,
            hwRomRamSize: machine.hwRomRamSize,
            hwRomRamUsed: machine.hwRomRamUsed,
            hwRomRamFree: machine.hwRomRamFree,
            hwDeskAvailable: machine.hwDeskAvailable, // 1.17.0: the desk mode exists here
            hwAstro: machine.hwAstro, // 1.18.0: ASTROLABE, the f64 coprocessor (SPIKE): the machine computes it here
            hwCaps: machine.hwCaps, // 1.19.0: which optional units exist (docs/hardware/ABI_RULES.md)
            // The ROM chip's flat ABI (rom/sdk/rom.zig). Spread, not listed: the
            // ROM's exports ARE the surface, so a new entry point needs no host
            // change — and the host cannot silently omit one and leave an app
            // linking against a name that resolves to nothing.
            ...rom,
            beep: () => beep(), // boot-sector YM2149 tone (see novirus.zig)
            diskReadBlock: (block, dst) => diskReadBlock(block, dst), // drive: 512 B block -> RAM
            kosDriveRead: (unit, sector, count, dst) => kosDriveRead(unit, sector, count, dst), // KOS's C:
            kosFileOp: (req) => kosFileOp(req), // KOS's C: writes (table 1.10)
            hostAudioStreamStart: (rate) => hostAudioStreamStart(rate), // begin ring streaming
            hostAudioFeed: (ptr, len) => hostAudioFeed(ptr, len), // append samples to the ring
            hostAudioStreamStop: () => hostAudioStreamStop(), // silence the ring
            // The stereo stream and the stream's sample counter (table 1.27, libs/zig/audio_stereo.zig).
            hostAudioStreamStartStereo: (rate) => hostAudioStreamStart(rate, 2), // two rings, hard L / R
            hostAudioFeedStereo: (ptr, len) => hostAudioFeed(ptr, len & ~1, 2), // interleaved L,R frames
            hostAudioStreamPlayed: () => streamPlayed >>> 0, // samples played, the worklet's last audioState
            // The MP3 stream (table 1.11, libs/zig/players/mp3.zig): control, bytes, status.
            hostMp3Ctl: (op, arg) => hostMp3Ctl(op, arg),
            hostMp3Feed: (ptr, len) => hostMp3Feed(ptr, len),
            hostMp3Status: (which) => hostMp3Status(which),
            // The four Paula channels lent to the cart (HW 1.14.0): claim, chip RAM uploads,
            // timed register writes, release (apps/zig/demo_audio_paula.zig, docs/hardware/HW_API.md 5).
            hostPaulaClaim: (lead) => hostPaulaClaim(lead),
            hostPaulaUpload: (src, off, len) => hostPaulaUpload(src, off, len),
            hostPaulaWrite: (ptr, n) => hostPaulaWrite(ptr, n),
            hostPaulaRelease: () => hostPaulaRelease(),
            // The BARD queue (table 1.12, libs/zig/bard.zig): the cart's ring of timed commands.
            hostBardAttach: (block, lead) => hostBardAttach(block, lead),
            // BARD jobs (table 1.24, libs/zig/bard_job.zig): the page serves the cart's jobs after its frame.
            hostBardJob: (op, arg) => hostBardJob(op, arg),
            // The pointer's box (table 1.21, HW_API "The pointer's box"): where the cart's picture is,
            // for the board's mouse. The page's pointer is the host's own: nothing to do here.
            hostPointerBox: () => {},
            netOp: (req) => netOp(req), // ZIGNIC, the network card (table 1.22, docs/os/GEM_NET.md)
            // Free-running microseconds, u32 (wraps every ~71 min). A BENCHMARK aid
            // (the raytrace carts): carts stay frame-locked, never time-driven.
            // docs/project/DECISIONS.md 2026-10-10.
            hostMicros: () => Math.floor(performance.now() * 1000) >>> 0,
            // RETIRED imports, kept as no-ops. The env object is an ABI: every
            // cart ever built links against the names that existed when it was
            // packed, and a .zmd carries its wasm frozen inside it. Dropping a
            // name makes those disks fail to instantiate — so names leave the
            // surface as stubs, not as deletions. (Sample loading and playback
            // moved into the machine; see libs/zig/disk.zig.)
            audioPlay: () => {},
            audioStop: () => {},
            loadSample: () => {},
        }),
    };
    // What to boot. A disk in drive A powers on through KOS (site/js/kos-boot.js): the ROM's
    // POST, then the disk boots (its boot sector, its cart) or the desktop comes up over it.
    // ?disk=X.zmd inserts X; ?disk=none leaves the drive empty (the desktop); with neither
    // ?demo=X.wasm (a raw cart) nor ?menu (the menu cart), the machine powers up like the TV
    // it sits in: a channel's disk is in the drive (?channel=<tag>, else the first).
    const params = new URLSearchParams(window.location.search);
    let diskUrl = params.get("disk");
    if (diskUrl && diskUrl !== "none") diskUrl = siteUrl(diskUrl, "carts/");
    if (!diskUrl && !params.has("demo") && !params.has("menu")) {
        const tag = await firstChannel(params.get("channel"));
        if (tag) {
            diskUrl = "carts/demo-" + tag + ".zmd";
            currentTag = tag;
        }
    }
    if (diskUrl) {
        await kosPowerOn(diskUrl === "none" ? null : diskUrl, params);
        return start();
    }
    const demoWasm = siteUrl(params.get("demo") || "demo.wasm", "carts/");
    demo = (await instantiateCart(
        await fetch(demoWasm + BUST).then((r) => r.arrayBuffer()), demoWasm)).instance.exports;
    console.log("Open demo.wasm loaded");

    machine.hwInit();
    demo.boot();

    // ?step=N: run a cart at an intermediate state. site/TUTORIAL.html uses it to
    // boot the tutorial screen as it stands at each step of docs/guide/TUTORIAL.md, so
    // "what you should see" is literally what you see. It rides the existing
    // per-scene mode switch (setShadeMode) rather than adding an ABI point, and a
    // cart that ignores the mode simply runs as usual.
    // skipBoot first: the mode only reaches a RUNNING cart, and an embedded panel
    // does not want the boot ROM animation anyway.
    const stepArg = params.get("step");
    if (stepArg !== null) {
        const n = Number(stepArg);
        if (!Number.isInteger(n) || n < 1) {
            console.warn("?step must be a positive integer, got:", stepArg);
        } else {
            demo.skipBoot();
            if (!demo.setShadeMode || !demo.setShadeMode(n)) {
                console.warn("?step=" + n + ": this cart has no steps, running it whole");
            }
        }
    }

    // The sample is fed by the render loop once the running cart exposes its
    // buffer (after the boot ROM / immediately on a scene swap) — see the loop.
    start();
}


// --------------------------------------------------------------------------
// KOS's power-on (site/js/kos-boot.js): drive A is mounted first, so the system
// variables say what is in it; the POST runs as the "cart" until its request
// (ZMKos.BOOT_DRIVE) makes swapCart call kosBootDrive.
// --------------------------------------------------------------------------
let kosDrive = null; // { url, bootable, v2, cart } of the disk in drive A at power-on, or null
let kosDesktop = false; // the running cart is KOS's desktop (demo-gem.wasm) over drive A

async function kosPowerOn(url, params) {
    // ?c=kos-c.img: KOS's C: (docs/os/KOS_FAT.md F5) from a FAT image, as the board's SD card; none by
    // default, so the desktop shows no C: icon (its shell finds nothing to mount).
    const cUrl = params.get("c");
    if (cUrl && cUrl !== "none") {
        kosMountC(new Uint8Array(await fetch(siteUrl(cUrl, "disks/") + BUST).then((r) => r.arrayBuffer())));
        await kosMountCWrites();
    }
    netMount(); // ?net=peer: ZIGNIC over the scripted LAN (docs/os/GEM_NET.md)
    kosDrive = url ? { url, ...(await mountDisk(url)) } : null;
    if (!url) mountedDisk = null;
    ZMKos.power(rom, machine, kosDrive, mountedDisk, params.get("warm") === "1"); // ?warm=1: the reset button
    const frames = ZMKos.postFrames(params, rom);
    if (frames > 0) demo = ZMKos.postCart(rom, frames);
    else await kosBootDrive();
}

// Stages 7-9, 12: the disk's boot sector or cart, else the desktop over the disk (a data
// disk) or with the drive empty. The POST already showed: no cart shows its own boot screen.
async function kosBootDrive() {
    const d = kosDrive;
    const own = d && d.bootable; // a bootable disk, or a boot sector (it chainloads, swapCart req 2)
    const bytes = own ? d.cart : await fetch("carts/demo-gem.wasm" + BUST).then((r) => r.arrayBuffer());
    demo = (await instantiateCart(bytes, own ? d.url : "demo-gem.wasm (the desktop)")).instance.exports;
    machine.hwInit();
    demo.boot();
    if (demo.skipBoot) demo.skipBoot();
    if (own && window.armCartOsd) window.armCartOsd(currentTag || window.osdTagFromDiskUrl(d.url));
    heldDirs.clear(); heldKeys.clear(); // the POST had the keys: no releases for them
    diskApp = !!d && !own;              // a data disk: GEM's FLOPPY opens it
    diskDirSet = false;
    kosDesktop = !own;
    console.log(own ? `Drive A: ${d.url} boots` : d ? `Drive A: ${d.url} is a data disk: the desktop` : "Drive A is empty: the desktop");
}

// KOS's media change (docs/os/ZIGTOS_BOOT.md 4.1): drive A takes the disk at `url` (null:
// ejected) under the running cart, which is not reset; the drive reads the new disk from now
// on. The desktop opens a data disk (its FLOPPY, the listing handed again); KOS counts the
// change (sysvars.drive_a). The board's glass does the same (I / E on the shelf).
async function kosMedia(url) {
    const d = url ? await mountDisk(siteUrl(url, "carts/")) : null; // window.kosInsert("demo-x.zmd") still works
    if (!url) mountedDisk = null;
    if (kosDesktop) {
        diskApp = !!d && !d.bootable;
        diskDirSet = false;
    }
    if (rom && rom.kosMediaChange) rom.kosMediaChange(d ? 1 : 0);
}
window.kosInsert = (url) => kosMedia(url);
window.kosEject = () => kosMedia(null);

// --------------------------------------------------------------------------
// The desk mode (HW 1.17.0, docs/hardware/HW_API.md "Desk mode"): while the machine says so, canvas 0
// shows the 640x480 picture 1:1 where the board shows it, in the middle of the 800x600 frame
// (the plane canvases cover its lines 20..579, so 80 px in and 40 down, at 1 CSS px a pixel).
// Canvas 1, above it, holds the bars around it in REG_BACKGROUND's colour (hwDeskBars, as the
// board's scanout paints them) with a hole where the picture shows; the others are blank.
// Leaving it gives canvas 0 its raster size back and clears the bars.
// --------------------------------------------------------------------------
const DESK_W = 640, DESK_H = 480, DESK_HALF = DESK_W * (DESK_H / 2) * 4;
function deskView(contexts, planeDirty, fb_width, fb_height) {
    let active = false, image = null; // made on the first desk frame (a headless page has no ImageData)
    let bars = -1; // the colour canvas 1's bars hold, -1: none drawn
    const paintBars = (rgba) => { // RGBA little-endian: R in the low byte; alpha is not shown
        const ctx = contexts[1];
        if (!ctx || rgba === bars) return;
        bars = rgba;
        ctx.fillStyle = `rgb(${rgba & 255}, ${(rgba >>> 8) & 255}, ${(rgba >>> 16) & 255})`;
        ctx.fillRect(0, 0, fb_width, fb_height);
        // the picture's hole, in canvas 1's raster pixels (CSS 80, 40, 640x480 at 2 CSS rows a row)
        ctx.clearRect((fb_width - DESK_W) / 2, (fb_height - DESK_H / 2) / 2, DESK_W, DESK_H / 2);
    };
    const place = (on) => {
        const canvas = contexts[0].canvas;
        if (on && !image) image = new ImageData(DESK_W, DESK_H);
        canvas.width = on ? DESK_W : fb_width;
        canvas.height = on ? DESK_H : fb_height;
        for (const [k, v] of [["left", "80px"], ["top", "40px"], ["width", "640px"], ["height", "480px"]])
            canvas.style[k] = on ? v : "";
        for (let i = 1; i < contexts.length; i++) contexts[i].clearRect(0, 0, fb_width, fb_height);
        bars = -1;
        planeDirty.fill(false);
        active = on;
    };
    return {
        show() {
            const on = !!(machine.hwDeskActive && machine.hwDeskActive());
            if (on !== active) place(on);
            if (!on) return false;
            if (machine.hwDeskBars) paintBars(machine.hwDeskBars() >>> 0);
            for (let half = 0; half < 2; half++) {
                machine.hwRenderDesk(half);
                image.data.set(new Uint8Array(memory.buffer, machine.hwPhysicalPtr(), DESK_HALF), half * DESK_HALF);
            }
            contexts[0].putImageData(image, 0, 0);
            return true;
        },
    };
}

// --------------------------------------------------------------------------
// Render loop
// --------------------------------------------------------------------------
function start() {
    if (requestId) window.cancelAnimationFrame(requestId);

    const nb_planes = machine.hwPlanesNumber();
    const fb_width = machine.hwPhysWidth();
    const fb_height = machine.hwPhysHeight();
    const fb_len = fb_width * fb_height * 4;

    // The physical framebuffer lives at a fixed address in the shared memory,
    // which never grows (initial == max), so the view + ImageDatas are built ONCE.
    const pfbPtr = machine.hwPhysicalPtr();
    const fbView = new Uint8Array(memory.buffer, pfbPtr, fb_len);
    // HW 1.22.0: the machine's own mixer picture, shown instead of the canvas stack when a plane blends.
    const mixView = machine.hwMixPtr ? new Uint8Array(memory.buffer, machine.hwMixPtr(), fb_len) : null;

    const contexts = [];
    const imageDatas = [];
    for (let p = 0; p < nb_planes; p++) {
        const canvas = document.getElementById(p);
        canvas.width = fb_width;    // match the raster (800x280); CSS scales to 800x560
        canvas.height = fb_height;
        const ctx = canvas.getContext("2d");
        contexts.push(ctx);
        imageDatas.push(ctx.createImageData(fb_width, fb_height));
    }

    // Track which plane canvases currently hold pixels, so a plane that goes
    // from enabled -> disabled (e.g. a multi-plane scene returning to the menu)
    // gets its stale layer cleared ONCE, instead of leaving the old image on top.
    const planeDirty = new Array(nb_planes).fill(false);
    const desk = deskView(contexts, planeDirty, fb_width, fb_height);

    // The machine runs at a FIXED 60 Hz, whatever the display refreshes at. rAF
    // fires once per refresh, so on a 120 Hz ProMotion panel (or 144 Hz) a cart
    // that steps once per frame ran 2x (2.4x) too fast. Now a refresh only runs the
    // machine when a 60 Hz tick is due; the others keep the last picture. Carts that
    // pace by elapsed time are unaffected (dt now spans the skipped refreshes).
    const MACHINE_HZ = 60;
    const TICK_MS = 1000 / MACHINE_HZ;
    let last_timestamp = 0;
    let next_tick = 0;
    // The title shows both rates, averaged over ~0.5 s: how often the machine
    // ran, and how often the display refreshed. Written only when it changes.
    let rate_refreshes = 0, rate_ticks = 0, rate_since = 0, rate_shown = "";
    const showRates = function (timestamp, ticked) {
        if (rate_since === 0) rate_since = timestamp; // first frame: start the window here
        rate_refreshes++;
        if (ticked) rate_ticks++;
        const span = timestamp - rate_since;
        if (span < 500) return;
        const title = "ZigMachine — " + Math.round(rate_ticks * 1000 / span) + " fps · display " +
            Math.round(rate_refreshes * 1000 / span) + " Hz";
        if (title !== rate_shown) document.title = rate_shown = title;
        rate_refreshes = rate_ticks = 0;
        rate_since = timestamp;
    };
    const step = function (timestamp) {
        // The very first call is loop() itself, not rAF: it has no timestamp.
        if (timestamp === undefined) timestamp = performance.now();
        if (next_tick === 0) next_tick = timestamp;
        // 1 ms of slack for rAF jitter, so a 60 Hz display never skips a tick.
        const due = timestamp >= next_tick - 1;
        showRates(timestamp, due);
        if (!due) return;
        next_tick += TICK_MS;
        if (timestamp - next_tick > 250) next_tick = timestamp; // after a stall: resync, no burst
        if (last_timestamp === 0) last_timestamp = timestamp; // first tick: dt 0, not the page's age
        const elapsed_time = (timestamp - last_timestamp);
        last_timestamp = timestamp;

        // A swap unpacks the NEW cart into the cart RAM window (unpackCart), which
        // is the OLD cart's statics and stack. Running the old cart meanwhile reads
        // that half-written memory and traps. So during a swap, and after a trap,
        // the cart is not called and the canvases keep their last picture.
        if (swapping || cartTrapped) return;
        if (rom && rom.kosTick) rom.kosTick(); // KOS's frame counter (sysvars.frames)
        machine.hwClear();          // sealed: clear PFB + global HBL
        demo.frame(elapsed_time);   // open: scene draws into shared LFBs (+ overscan poke)

        // The VHS name card: fires once the booting cart is really running (past
        // the boot ROM / the channel snow). A no-op when nothing is armed.
        if (window.pollCartOsd) window.pollCartOsd();
        if (window.syncCartCursor) window.syncCartCursor(); // a cart that draws its own pointer hides ours

        // Cartridge swap: the menu boots a scene's floppy; a scene returns to the
        // menu. Async (fetch the disk) — the loop keeps running the current cart.
        if (!swapping && demo.pollCartRequest) {
            const req = demo.pollCartRequest();
            if (req !== 0) swapCart(req);
        }

        // Tell GEM whether an app-disk is inserted (idempotent; takes effect once
        // the cart is booted) so its FLOPPY icon opens the app.
        // 2: a FAT disk (KOS: the desktop shell reads it itself, docs/os/KOS_FAT.md).
        if (demo.insertDisk) demo.insertDisk(diskApp ? (mountedDisk && mountedDisk.fat ? 2 : 1) : 0);

        // Hand GEM the mounted disk's FAT directory for its FLOPPY window (once
        // booted): per file a 16-byte name + 1 type byte (0=program, 1=data).
        if (!diskDirSet && diskApp && mountedDisk && !mountedDisk.fat && demo.diskDirPtr &&
            demo.isBooted && demo.isBooted()) {
            // The record layout and the cap come FROM THE ROM, not from literals
            // here. They used to be `25` and `12` mirrored by hand against
            // desktop.zig, with a comment as the only contract — and the ROM's own
            // clamp had drifted to a THIRD number (/17), which would have admitted
            // 17 records into a 12-record buffer the moment the host stopped
            // capping. Ask, don't mirror.
            const ENT = (rom && rom.deskDirEntryBytes) ? rom.deskDirEntryBytes() : 25;
            const MAXF = (rom && rom.deskDirMaxFiles) ? rom.deskDirMaxFiles() : 12;
            const names = Object.keys(mountedDisk.files).slice(0, MAXF);
            const dir = new Uint8Array(memory.buffer, demo.diskDirPtr(), names.length * ENT);
            dir.fill(0);
            const ddv = new DataView(dir.buffer, dir.byteOffset, dir.byteLength);
            names.forEach((name, i) => {
                dir.set(text_encoder.encode(name).subarray(0, 16), i * ENT);
                dir[i * ENT + 16] = mountedDisk.files[name].type & 0xff;
                ddv.setUint32(i * ENT + 17, (mountedDisk.files[name].len || 0) >>> 0, true); // size
                ddv.setUint32(i * ENT + 21, (mountedDisk.date || 0) >>> 0, true); // date YYYYMMDD
            });
            demo.setDiskFileCount(names.length);
            diskDirSet = true;
        }

        // Song bridge: the active scene requests a tune BY NAME (zigos.requestSong);
        // the host just plays it. No per-scene playlist lives here.
        if (audioCtx && demo.pollSongRequest && demo.pollSongRequest()) {
            playSongByName(text_decoder.decode(
                new Uint8Array(memory.buffer, demo.songNamePtr(), demo.songNameLen())),
                demo.songTune ? demo.songTune() : 0);
        }
        // zg.sndhCall: the frame's calls to the RUNNING SNDH, after its song
        // request (a request made after them already discarded them, in the
        // cart). Drained every frame; without sound they are dropped, not kept.
        if (demo.pollSndhCalls) {
            const n = demo.pollSndhCalls();
            if (n && audioCtx) {
                const name = text_decoder.decode(
                    new Uint8Array(memory.buffer, demo.sndhCallNamePtr(), demo.sndhCallNameLen()));
                for (let i = 0; i < n; i++) sndhCallByName(name, demo.sndhCallD0(i));
            }
        }
        // zg.sfxPlay / sfxStop / ymWrite: effects over the MOD playing, after
        // the song request (libs/zig/sfx_queue.zig). Dropped without sound.
        if (demo.pollSfx) {
            const n = demo.pollSfx();
            if (n && audioCtx) postSfx(memory, demo.sfxEntriesPtr(), n);
        }
        // zg.bard (table 1.12): the frame's timed commands, off the cart's ring to the worklet.
        bardFrame();
        bardJobFrame(); // zg.bard.job (table 1.24): the jobs it posted, served after its frame as BARD would

        if (desk.show()) return; // the desk mode (HW 1.17.0): plane 0 at 640x480, no planes
        let anyPlane = false;
        // Blend modes (HW 1.22.0): stacked canvases only draw source-over, so when a plane asks for ADD /
        // SUB / MUL the machine folds each plane's PFB into its own picture (machine/video_blend.zig,
        // FRESCO's maths) and canvas 0 shows that alone.
        const mixing = mixView !== null && machine.hwMixActive() !== 0;
        if (mixing) machine.hwMixBegin();
        for (let i = 0; i < nb_planes; i++) {
            if (demo.isPlaneEnabled(i)) {
                anyPlane = true;
                machine.hwRenderPlane(i);       // sealed: composite LFB[i] -> PFB
                if (mixing) {
                    machine.hwMixPlane(i);
                    continue;
                }
                imageDatas[i].data.set(fbView); // single copy PFB -> plane i's canvas
                contexts[i].putImageData(imageDatas[i], 0, 0);
                planeDirty[i] = true;
            } else if (planeDirty[i]) {
                contexts[i].clearRect(0, 0, fb_width, fb_height); // blank the stale layer
                planeDirty[i] = false;
            }
        }
        // No plane enabled: an ST with empty bitplanes still shows colour 0, so
        // the PFB as hwClear() left it (background, borders, BEAM writes) is the
        // picture. A zero-bitplane screen (dhs_0pxl0reg) is nothing but this.
        if (mixing && anyPlane) {
            for (let i = 1; i < nb_planes; i++) if (planeDirty[i]) {
                contexts[i].clearRect(0, 0, fb_width, fb_height);
                planeDirty[i] = false;
            }
            imageDatas[0].data.set(mixView);
            contexts[0].putImageData(imageDatas[0], 0, 0);
            planeDirty[0] = true;
        }
        if (!anyPlane) {
            imageDatas[0].data.set(fbView);
            contexts[0].putImageData(imageDatas[0], 0, 0);
            planeDirty[0] = true;
        }
    };
    // The rAF chain must never die: an exception out of a cart used to stop
    // the loop for good, so no later swap could ever show a picture again.
    const loop = function (timestamp) {
        try {
            // Gamepads (site/js/gamepad.js): pad 1 = input(), pad 2 = input2() or merged (R83).
            if (typeof ZMPad !== "undefined" && cartCallable() && navigator.getGamepads) ZMPad.poll(navigator.getGamepads(), demo);
            step(timestamp);
        } catch (e) {
            cartTrapped = true;
            console.error(`ZigMachine: the running cart trapped (${e.message}). Press + / - or pick another disk.`, e);
        }
        requestId = window.requestAnimationFrame(loop);
    };
    loop();
}

window.document.body.onload = boot;

// Sound on by default: browsers block audio until a user gesture, so resume on the
// FIRST interaction anywhere (click / key / touch) — no need to find the button.
(function () {
    let started = false;
    const go = (e) => {
        if (started) return;
        // The Sound-on button has its own handler (main); skip it here so a single
        // tap doesn't start audio on pointerdown AND toggle it back off on click.
        if (e && e.target && e.target.closest && e.target.closest('.sound_button')) return;
        started = true;
        startAudio();
        const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
    };
    for (const ev of ["pointerdown", "keydown", "touchstart"]) window.addEventListener(ev, go);
})();

// Keys with no printable codepoint, sent to demo.key() in the Unicode PRIVATE
// USE AREA so they can never be mistaken for typed text. Mirrored by the K_*
// constants in apps/zig/scenes/st_replay.zig — a keyboard-driven app (the ST
// Replay panel) needs the function keys the original was built around.
const KEY_CODES = {
    F1: 0xE001, F2: 0xE002, F3: 0xE003, F4: 0xE004, F5: 0xE005,
    F6: 0xE006, F7: 0xE007, F8: 0xE008, F9: 0xE009, F10: 0xE00A,
    Insert: 0xE00B, Delete: 0xE00C,
    Undo: 0xE010, Help: 0xE011, Escape: 0xE012, Alt: 0xE013,
};
// The modifier keys, told apart by SIDE (evt.code, not evt.key): a game may bind
// left Ctrl and left Shift as buttons of their own (Rick Dangerous: fire up /
// dynamite). 0xE013 is ST Replay's K_ALT, so these start at 0xE014. Right Alt
// (AltGr, whose evt.key is "AltGraph" on many layouts) has its own code after
// them, 0xE018 (pt2-clone's play song); a cart that knows only Alt takes it as Alt.
const MOD_CODES = { ControlLeft: 0xE014, ShiftLeft: 0xE015, ControlRight: 0xE016, ShiftRight: 0xE017, AltRight: 0xE018 };
// Keys only a cart that OWNS the keyboard gets (an ABI addition, 2026-11-07, for SID-Wizard: Tab is its
// C64 CONTROL key, Home/PageUp/PageDown move in its tables): Tab keeps moving the page's focus for every
// other cart. A cart that does not know a code ignores it (the C ports' key maps, GEM's text fields take
// 32..126 only); the board's glass sends the same codes (fpga/glass/src/map.zig). 0xE020.. are the glass's own.
const OWNER_KEY_CODES = { Tab: 0xE019, Home: 0xE01A, End: 0xE01B, PageUp: 0xE01C, PageDown: 0xE01D };

window.document.body.addEventListener('keydown', function (evt) {
    if (!demo) return;
    // Stop the browser's default for keys we handle (Space scrolling the page,
    // Enter re-triggering the focused "Sound on" button, arrows scrolling).
    if (["Escape", "Enter", " ", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight"].includes(evt.key)) {
        evt.preventDefault();
    }
    // Does the cart own the keyboard? A GEM-style application binds every key
    // itself, so the host's own shortcuts below (Space/Enter = Fire, WASD =
    // movement, 1-7 = shading) must NOT fire — they are for navigating a demo
    // scene, and W would both Wipe and move the rate ladder. Carts that do not
    // declare it keep the old behaviour.
    const owns = demo.ownsKeyboard ? demo.ownsKeyboard() !== 0 : false;

    // + / - change channel, like the monitor buttons — never for an app that
    // owns the keyboard (GEM rename, ST Replay), which gets the keys instead.
    if (!owns && (evt.key === "+" || evt.key === "-")) {
        evt.key === "+" ? nextChannel() : previousChannel();
        return;
    }

    // Escape is NOT a host shortcut. It used to skip the boot screen and return
    // any running scene to the menu, which meant no screen could ever bind it —
    // ST Replay's "Esc = stop" rebooted the machine instead. It is now forwarded
    // like every other key (KEY_CODES below) and the MACHINE decides: the boot ROM
    // skips, a screen that handles keys owns it, and a plain scene cart falls back
    // to the menu. See apps/zig/demo_main.zig.
    // The ARROWS stay movement even for an owning app (ST Replay walks its rate
    // ladder with them); WASD does not, or W would wipe AND move at once.
    if ((!owns && evt.key == "w") || (evt.key == "ArrowUp")) demo.input(0);
    if ((!owns && evt.key == "s") || (evt.key === "ArrowDown")) demo.input(1);
    if ((!owns && evt.key === "a") || (evt.key === "ArrowLeft")) demo.input(2);
    if ((!owns && evt.key === "d") || (evt.key === "ArrowRight")) demo.input(3);
    // Enter/Space = Fire (5): launch the highlighted menu entry.
    if (!owns && (evt.key === "Enter" || evt.key === " ")) demo.input(5);

    // Keys 1-7 → the scene's own mode/song switch. Scenes OWN the behaviour
    // (shading, or a song request via zigos.requestSong); the host only forwards.
    if (!owns && "1234567".includes(evt.key) && demo.setShadeMode) demo.setShadeMode(Number(evt.key) - 1);

    // Text entry (GEM rename etc.): forward printable keys + Backspace/Enter to the
    // app via demo.key(codepoint). 8 = Backspace, 13 = Enter.
    if (demo.key) {
        if (evt.key === "Backspace") { evt.preventDefault(); demo.key(8); }
        else if (evt.key === "Enter") demo.key(13);
        else if (evt.key.length === 1) demo.key(evt.key.charCodeAt(0));
        else if (evt.code === "AltRight") { // before KEY_CODES: its evt.key is "Alt" (or "AltGraph")
            evt.preventDefault();
            if (!evt.repeat) demo.key(MOD_CODES.AltRight); // once a press (its release: keyUp)
        }
        else if (KEY_CODES[evt.key] !== undefined) {
            evt.preventDefault();
            if (!(evt.key === "Alt" && evt.repeat)) demo.key(KEY_CODES[evt.key]); // Alt is a toggle: once a press
        }
        else if (MOD_CODES[evt.code] !== undefined && !evt.repeat) demo.key(MOD_CODES[evt.code]);
        else if (owns && OWNER_KEY_CODES[evt.key] !== undefined) { evt.preventDefault(); demo.key(OWNER_KEY_CODES[evt.key]); }
    }
});

// Key RELEASE: optional on both sides. A cart that declares no inputRelease/keyUp
// is never called, so every existing disk behaves exactly as before. A scene that
// steers with a HELD key (the Union Demo hub) otherwise has to guess the release
// from the OS auto-repeat, and walks on after the key comes up.
// Direction codes are the same as demo.input (0 up, 1 down, 2 left, 3 right, 5 fire),
// with the same owns-keyboard rule as the keydown listener above.
function directionOf(key, owns) {
    if (key === "ArrowUp" || (!owns && key === "w")) return 0;
    if (key === "ArrowDown" || (!owns && key === "s")) return 1;
    if (key === "ArrowLeft" || (!owns && key === "a")) return 2;
    if (key === "ArrowRight" || (!owns && key === "d")) return 3;
    if (!owns && (key === "Enter" || key === " ")) return 5;
    return -1;
}
const heldDirs = new Set(); // directions this page has seen go down and not up
// The same for demo.keyUp's codes: a cart that owns the keyboard (a game: WASD,
// fire, Space...) must see those released on focus loss too, or they stay down.
const heldKeys = new Set();
function keyUpCode(key, code) {
    if (MOD_CODES[code] !== undefined) return MOD_CODES[code];
    if (OWNER_KEY_CODES[key] !== undefined) return OWNER_KEY_CODES[key];
    if (key === "Backspace") return 8;
    if (key === "Enter") return 13;
    if (key.length === 1) return key.charCodeAt(0);
    return KEY_CODES[key] !== undefined ? KEY_CODES[key] : -1;
}
// Bookkeeping only; the keydown listener above still sends demo.input. Repeats
// are counted too, so a key held across a cart swap (heldDirs cleared) is
// tracked again for blur.
window.document.body.addEventListener('keydown', function (evt) {
    if (!demo) return;
    const owns = demo.ownsKeyboard ? demo.ownsKeyboard() !== 0 : false;
    const dir = directionOf(evt.key, owns);
    if (dir >= 0) heldDirs.add(dir);
    const code = keyUpCode(evt.key, evt.code);
    if (code >= 0 && demo.keyUp) heldKeys.add(code);
});
// No release while a swap is in flight (the cart window holds the next cart being
// unpacked) or after a trap (that cart is never called again).
const cartCallable = () => demo && !swapping && !cartTrapped;
window.document.body.addEventListener('keyup', function (evt) {
    if (!demo) return;
    const owns = demo.ownsKeyboard ? demo.ownsKeyboard() !== 0 : false;
    const dir = directionOf(evt.key, owns);
    // A release the cart cannot take now stays in heldDirs: if the swap fails, the
    // old cart keeps running and swapCart hands it the release (releaseAll); if
    // the swap succeeds, heldDirs is cleared for the new cart.
    if (dir >= 0 && cartCallable()) {
        heldDirs.delete(dir);
        if (demo.inputRelease) demo.inputRelease(dir);
    }
    const code = keyUpCode(evt.key, evt.code);
    if (code >= 0 && cartCallable() && demo.keyUp) {
        heldKeys.delete(code);
        demo.keyUp(code);
    }
});
// Focus loss swallows the keyup: release everything still held.
function releaseAll() {
    if (typeof ZMPad !== "undefined" && cartCallable()) ZMPad.release(demo);
    if (cartCallable() && demo.inputRelease) for (const d of heldDirs) demo.inputRelease(d);
    heldDirs.clear();
    if (cartCallable() && demo.keyUp) for (const c of heldKeys) demo.keyUp(c);
    heldKeys.clear();
}
window.addEventListener('blur', releaseAll);
document.addEventListener('visibilitychange', () => { if (document.hidden) releaseAll(); });

// --------------------------------------------------------------------------
// Pointer input: map mouse events on the (scaled) canvas to the 320x200 visible
// area and forward to demo.pointer(x, y, buttons) — for GEM-style windowed apps.
// The physical framebuffer is 400x280 with a 40px border, so visible = phys - 40.
// --------------------------------------------------------------------------
(function () {
    const surface = window.document.getElementById("3"); // topmost stacked canvas
    surface.style.pointerEvents = "auto";   // re-enable: .overlay sets pointer-events:none
    // The decorative monitor bezel <img> has z-index:100 and sits OVER the canvas,
    // swallowing every click — make it click-through so events reach the surface.
    const bezel = window.document.querySelector(".monitor");
    if (bezel) bezel.style.pointerEvents = "none";
    surface.style.userSelect = "none";      // no text selection while dragging windows
    surface.draggable = false;              // stop the browser "grab the image" drag-ghost
    surface.addEventListener('dragstart', function (e) { e.preventDefault(); });
    // A cart that draws its own pointer (its drawsOwnPointer export, apps/zig/demo_main.zig)
    // gets no host cursor over the screen, as the board firmware skips its arrow for it. So does
    // every cart in the desk mode: the board has no picture to draw an arrow on there (bmain.c
    // returns from bdesk_frame before bcursor_draw), and GEM draws its own (deskarrow.zig).
    // Checked every frame (a property read): any swap path may change the cart or its mode.
    let hidden = false;
    window.syncCartCursor = function () {
        const desk = !!(machine && machine.hwDeskActive && machine.hwDeskActive());
        const hide = desk || !!(demo && demo.drawsOwnPointer && demo.drawsOwnPointer() !== 0);
        if (hide === hidden) return;
        hidden = hide;
        surface.style.cursor = hide ? "none" : "";
    };
    let buttons = 0;
    // Send PHYSICAL-VISIBLE coordinates (0..RASTER_VIS_WIDTH / 0..RASTER_VIS_HEIGHT):
    // for a medium screen those ARE the logical coords; a low-res scene halves x.
    // In the desk mode (HW 1.17.0) the picture is canvas 0, 640x480 at one CSS pixel a pixel,
    // centred on the same 800x560 surface (deskView: CSS (80, 40)): a raster row is two CSS
    // rows there, so y counts the surface's CSS rows and the coordinates come out 0..639 x
    // 0..479 (x is the raster's columns either way).
    function send(evt) {
        if (!demo || !demo.pointer || !machine) return;
        const r = surface.getBoundingClientRect();
        const desk = !!(machine.hwDeskActive && machine.hwDeskActive());
        const rows = desk ? 2 * machine.hwPhysHeight() : machine.hwPhysHeight(); // 560 CSS rows in the desk
        const top = desk ? (rows - DESK_H) / 2 : machine.hwBorderY();
        const px = (evt.clientX - r.left) * (machine.hwPhysWidth() / r.width) - machine.hwBorderX();
        const py = (evt.clientY - r.top) * (rows / r.height) - top;
        demo.pointer(Math.round(px), Math.round(py), buttons);
    }
    surface.addEventListener('mousemove', send);
    surface.addEventListener('mousedown', function (e) { buttons = 1; send(e); e.preventDefault(); });
    // Defer the release by one animation frame so a fast click (down+up within a
    // single frame) is still seen as "pressed" for at least one render.
    // The deferred release must itself be SENT: without a mousemove afterwards
    // the module would still believe the button is down (e.g. right after a
    // double-click), leaving an icon latched to the pointer until the next click.
    window.addEventListener('mouseup', function (e) {
        send(e);
        window.requestAnimationFrame(function () { buttons = 0; send(e); });
    });
    // Double-click: use the browser's own dblclick (honours the OS double-click
    // speed) and pulse buttons bit 1 (=2) so the app opens the item under the
    // cursor — frame-sampling can't reliably see two fast presses as two edges.
    surface.addEventListener('dblclick', function (e) {
        const save = buttons; buttons = 2; send(e); buttons = save;
    });
})();

// --------------------------------------------------------------------------
// Touch gamepad: on-screen D-pad + Fire + Esc for phones (no keyboard). Wired
// to the SAME demo.input(N) codes as keydown (0=up 1=down 2=left 3=right
// 5=fire/enter 6=esc). D-pad repeats while held so "hold-Left to slow" works;
// Fire/Esc are single-press. Purely page input — the sealed pipeline is untouched.
// Touch screens only: shown when ANY pointer is coarse (a finger), so a
// touch laptop keeps it and a mouse-only desktop does not. A media query, never
// the user agent. site/js/vkbd.js adds its "Full" keyboard button to it.
// --------------------------------------------------------------------------
(function () {
    const S = document.createElement("style");
    S.textContent = ".tpad{position:fixed;bottom:12px;left:0;right:0;display:none;" +
        "}@media (any-pointer:coarse){.tpad{display:flex}}.tpad{" +
        "justify-content:space-between;padding:0 14px;z-index:1000;pointer-events:none;" +
        "user-select:none;-webkit-user-select:none}" +
        ".tpad>div{display:grid;gap:6px;pointer-events:none}" +
        ".dpad{grid-template-columns:repeat(3,52px);grid-template-rows:repeat(3,52px)}" +
        ".tpad button{pointer-events:auto;touch-action:none;font:700 20px system-ui;" +
        "color:#eee;background:rgba(20,20,28,.55);border:1px solid rgba(255,255,255,.25);" +
        "border-radius:10px;width:52px;height:52px}.tpad button:active{background:rgba(90,120,200,.7)}" +
        ".act{align-content:end}.act button{width:64px;height:64px;border-radius:50%}";
    document.head.appendChild(S);

    const pad = document.createElement("div");
    pad.className = "tpad";
    // grid cells: ""=empty; [label,input,repeat] — a DIRECTION, sent as input().
    const D = { "↑": [0, 1], "←": [2, 1], "→": [3, 1], "↓": [1, 1], "⏎": [5, 0] };
    // Esc is not a direction, it is a KEY, and it is forwarded exactly as the
    // keyboard forwards it so the MACHINE decides what it means (see
    // demo_main.zig: the boot ROM skips, a screen that binds keys owns it, a
    // plain scene cart falls back to the menu).
    //
    // It used to call skipBoot() and send input(6) = Back straight from here,
    // which bypassed that decision AND ownsKeyboard — so Escape did different
    // things on a touchscreen and on a keyboard: in ST Replay it went back to
    // the menu instead of stopping playback.
    const KEYS = { "␛": KEY_CODES.Escape };
    function btn(label) {
        const b = document.createElement("button");
        b.textContent = label;
        const key = KEYS[label];
        const [code, repeat] = D[label] || [0, 0];
        let timer = null;
        const press = (e) => {
            e.preventDefault();
            if (!demo) return;
            if (key !== undefined) { if (demo.key) demo.key(key); return; }
            if (!demo.input) return;
            demo.input(code);
            if (repeat && timer === null) timer = setInterval(() => demo.input(code), 70);
        };
        const release = () => { if (timer !== null) { clearInterval(timer); timer = null; } };
        b.addEventListener("pointerdown", press);
        b.addEventListener("pointerup", release);
        b.addEventListener("pointercancel", release);
        b.addEventListener("pointerleave", release);
        return b;
    }
    const dpad = document.createElement("div");
    dpad.className = "dpad";
    for (const cell of ["", "↑", "", "←", "", "→", "", "↓", ""]) {
        dpad.appendChild(cell ? btn(cell) : document.createElement("span"));
    }
    const act = document.createElement("div");
    act.className = "act";
    act.appendChild(btn("␛"));
    act.appendChild(btn("⏎"));
    pad.appendChild(dpad);
    pad.appendChild(act);
    document.body.appendChild(pad);
})();

// --------------------------------------------------------------------------
// Audio: AudioWorklet running audio.wasm on the audio thread (unchanged). JS
// mirrors chip state into the demo module for the scene's oscilloscope.
// --------------------------------------------------------------------------
let audioCtx = null;
let audioNode = null;
let audioReady = null;
let streamRate = null;     // active stream scene's sample rate (set by the scene), or null
let streamStarted = false; // have we issued streamStart to the CURRENT audioNode yet?
let recentChunks = [];     // rolling copies of recent fed blocks, to pre-fill the ring on (re)start
let streamChannels = 1;    // 1: the mono ring; 2: the stereo stream's two (interleaved L,R feeds)
let streamPlayed = 0;      // the worklet's audioStreamPlayed(), from its last audioState (0 before sound)
// Stream messages posted to this audioNode (streamStart / streamStop / reset). The worklet echoes how
// many it has handled in its audioState: one posted before it handled the last of them carries the
// previous stream's count, so streamPlayed only takes an audioState whose epoch is ours.
let streamEpoch = 0;
function postStream(msg) {
    streamEpoch++;
    audioNode.port.postMessage(msg);
}
// The SNDH the worklet has (or is about to have) loaded, for zg.sndhCall:
// { name, gen, ready } where `ready` resolves once its loadSndh is POSTED, so a
// call chained on it reaches the worklet after the load. null = none.
let sndhResident = null;

function startAudio() {
    if (audioReady) return audioReady;
    audioReady = (async () => {
        audioCtx = new (window.AudioContext || window.webkitAudioContext)({ sampleRate: 44100 });
        // Sealed audio: two modules (machine-audio + demo-audio) share one memory
        // inside the worklet, mirroring the video seal.
        const [machineBytes, demoBytes] = await Promise.all([
            fetch("machine-audio.wasm" + BUST).then(r => r.arrayBuffer()),
            fetch("demo-audio.wasm" + BUST).then(r => r.arrayBuffer()),
        ]);
        if (!audioCtx.audioWorklet) {
            // AudioWorklet exists only in a secure context (https:// or localhost).
            console.warn("ZigMachine: sound needs https:// or localhost; this page was opened over plain http, so audio is off.");
            try { await audioCtx.close(); } catch (e) {}
            audioCtx = null;
            return;
        }
        // Does the browser honour the requested 44100 Hz? (A suspect for choppy streamed music.)
        console.log("audio: context sampleRate", audioCtx.sampleRate);
        await audioCtx.audioWorklet.addModule("js/audio-worklet-sealed.js" + BUST);
        streamEpoch = 0; // a new worklet has handled none
        audioNode = new AudioWorkletNode(audioCtx, "zig-audio-sealed", {
            numberOfInputs: 0,
            numberOfOutputs: 1,
            outputChannelCount: [2],
            processorOptions: { machineBytes: machineBytes, demoBytes: demoBytes },
        });
        await new Promise((resolve) => {
            audioNode.port.onmessage = (event) => {
                const msg = event.data;
                if (msg.type === "ready") { console.log("Audio worklet ready"); resolve(); }
                else if (msg.type === "error") console.error("Audio worklet error:", msg.message);
                // An SNDH can fail in ways only its own 68000 knows about, so say so.
                else if (msg.type === "sndhLoaded") {
                    const hex = (v) => "$" + (v >>> 0).toString(16);
                    console.log(msg.ok
                        ? `SNDH playing (${msg.len} bytes staged)`
                        : `SNDH REJECTED (${msg.len} bytes) stuckPc=${hex(msg.stuckPc)} trap=${hex(msg.trap)}`);
                }
                else if (msg.type === "sapLoaded") {
                    // demo_audio_sap.zig audioSapStatus: the refusal, or why the CPU stopped.
                    const refused = ["", "not a SAP", "no binary data", "a bad tag", "TYPE not B or C",
                        "STEREO (a second POKEY)", "a missing INIT/MUSIC/PLAYER", "a bad block"][msg.status & 0xFF];
                    const stop = ["", "a JAM", "an unstable opcode", "a call that never returned"][(msg.status >> 8) & 0xFF];
                    if (!msg.ok) console.error(`SAP REJECTED (${msg.len} bytes): ${refused}`);
                    else if (stop) console.error(`SAP STOPPED: ${stop}, opcode $${((msg.status >> 16) & 0xFF).toString(16)} at $${msg.stopPc.toString(16)}`);
                    else console.log(`SAP playing (${msg.len} bytes, ${msg.songs} songs)` +
                        (msg.unknown ? `; ${msg.unknown} writes to hardware nothing answers` : ""));
                }
                else if (msg.type === "hipLoaded") {
                    if (!msg.ok) console.error(`HIP REJECTED (${msg.len} bytes): not a Hippel module (bra table + TFMX song)`);
                    else if (!msg.active) console.error(`HIP STOPPED: its INIT never returned, stuckPc=$${(msg.stuckPc >>> 0).toString(16)}`);
                    else console.log(`HIP playing (${msg.len} bytes)` +
                        (msg.unknown ? `; ${msg.unknown} writes to hardware nothing answers` : ""));
                }
                else if (msg.type === "modLoaded" && !msg.ok) {
                    // Only 4-channel ProTracker plays (libs/zig/players/mod_format.zig).
                    const why = ["", "shorter than a MOD header", `not a 4-channel ProTracker MOD (tag "${msg.tag}")`,
                        "a song length of 0 or over 128"][msg.error] || `error ${msg.error}`;
                    console.error(`MOD REJECTED (${msg.len} bytes, ${msg.rejected} so far): ${why}`);
                }
                else if (msg.type === "xmLoaded" && !msg.ok) {
                    // libs/zig/players/xm_format.zig: the reasons, in its numbering (code()).
                    const why = ["", "shorter than an XM header", "not an Extended Module", "a version before 1.02",
                        "a bad header size", "not 1 to 12 channels", "a song length of 0 or over 256", "too many patterns",
                        "too many instruments", "too many samples", "a bad pattern", "a truncated file", "a speed of 0 or a BPM under 32",
                        "a bad instrument", "an order past the patterns", "too big for the song RAM beside the mixer"][msg.error] || `error ${msg.error}`;
                    console.error(`XM REJECTED (${msg.len} bytes, ${msg.rejected} so far): ${why}`);
                }
                else if (msg.type === "ktLoaded" && !msg.ok) {
                    // libs/zig/players/kt_read.zig code(), and 9 from demo_audio_kt.zig.
                    const why = ["", "not a klystrack song", "a version before 8 or after 27", "a truncated file",
                        "more than 16 channels", "too big for the song RAM", "a bad FX bus", "a bad wavetable",
                        "a bad pattern or program", "its FX delay lines do not fit the song RAM"][msg.error] || `error ${msg.error}`;
                    console.error(`KT REJECTED (${msg.len} bytes, ${msg.rejected} so far): ${why}`);
                }
                else if (msg.type === "vgmLoaded" && !msg.ok) {
                    console.error(`VGM REJECTED (${msg.len} bytes): ${msg.error}`);
                }
                else if (msg.type === "sidLoaded" && !msg.ok) {
                    console.error(`SID REJECTED (${msg.len} bytes): ${msg.error}`); // "RSID not supported": PSID only
                }
                else if (msg.type === "sfxMissed") {
                    console.warn(`zg.${msg.what} refused on the audio thread (${msg.refused} so far): ` +
                        (msg.what === "ymWrite" ? "an SNDH or a YM dump drives the YM"
                            : msg.what === "requestModVolume" ? "no MOD playing" : "no MOD playing, or a bad length / rate"));
                }
                else if (msg.type === "sndhMode") {
                    // zg.requestSndhMode (libs/zig/players/sndh_native.zig): 0 = refused, and a
                    // tune with no native driver answers 1 whatever was asked.
                    const name = ["refused", "the 68000 on Musashi", "native", "native, samples on PCM"];
                    if (msg.got === msg.asked) console.log(`SNDH mode ${msg.got}: ${name[msg.got]}`);
                    else console.warn(`zg.requestSndhMode(${msg.asked}): ` + (msg.got === 0
                        ? "no such mode, refused" : `no native driver for this tune, mode ${msg.got}: ${name[msg.got]}`));
                }
                else if (msg.type === "sndhCallMissed") {
                    const hex = (v) => "$" + (v >>> 0).toString(16);
                    console.warn(`zg.sndhCall(d0=${hex(msg.d0)}) found no SNDH playing` +
                        (msg.stuckPc ? `: INIT ran away at ${hex(msg.stuckPc)}` : ""));
                }
                else if (msg.type === "paulaRefused") {
                    console.warn(`audio: ${msg.what} refused, the cart holds the Paula channels (hostPaulaClaim)`);
                }
                else if (msg.type === "audioState") {
                    // These write through the running cart's pointers. During a swap
                    // those addresses belong to the cart being unpacked: skip.
                    if (swapping || cartTrapped || !demo) return;
                    if (demo && demo.getYmRegsPointer) {
                        new Uint8Array(memory.buffer, demo.getYmRegsPointer(), 16).set(msg.regs);
                    }
                    if (demo && demo.getAudioModePointer) {
                        new Uint8Array(memory.buffer, demo.getAudioModePointer(), 1)[0] = msg.mode;
                    }
                    if (msg.mp3 && !mp3Pending.length) mp3State = msg.mp3;
                    if (msg.streamEpoch === streamEpoch) streamPlayed = msg.streamPlayed >>> 0; // zg.audioStreamPlayed (table 1.27)
                    if (msg.bard && bardCart) bardPublish(new Uint32Array(memory.buffer), bardCart.block >>> 2, msg.bard);
                    if (demo && demo.getSongMsPointer) {
                        new Uint32Array(memory.buffer, demo.getSongMsPointer(), 1)[0] = msg.songMs | 0;
                    }
                    if (demo && demo.getScopesPointer && msg.scopes) {
                        const len = msg.scopes[0].length;
                        const flat = new Float32Array(memory.buffer, demo.getScopesPointer(), 4 * len);
                        for (let ch = 0; ch < 4; ch++) flat.set(msg.scopes[ch], ch * len);
                    }
                }
            };
        });
        // A processor that throws is DISABLED by the browser, and the exception
        // never reaches the console: the only symptom is that the sound stops.
        audioNode.onprocessorerror = (e) =>
            console.error("Audio worklet processor died — sound has stopped:", e);
        audioNode.connect(audioCtx.destination);
        await audioCtx.resume();
        flushPendingStream(); // a scene may have requested streaming before audio was enabled
        flushMp3(); // ...or started an MP3 stream and fed it
        flushPaulaClaim(); // ...or claimed the Paula channels (its uploads are in paulaCart.chip)
        flushBardOpen(); // ...or opened its BARD queue
    })();
    return audioReady;
}

async function main() {
    const button = document.querySelector('.sound_button');
    if (audioCtx) {
        try { await audioCtx.close(); } catch (e) {}
        audioCtx = null; audioNode = null; audioReady = null;
        sndhResident = null; // the SNDH died with the context
        streamStarted = false; // the ring player died with the context; re-arm for next start
        if (button) button.textContent = "Sound on";
        return;
    }
    await startAudio();
    // Don't force a track here — the active scene picks the music via
    // pollSongRequest (union main autoplays Sharpness Buzztone; music_debug uses
    // keys 1-3). Sound on just enables the audio engine.
    if (button) button.textContent = "Sound off";
}
window.main = main;

// `bpm`: the start tempo a cart asked for with zg.requestModBpm (0 = ProTracker's 125).
async function playMod(url, gen, bpm) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadMod", bytes: bytes, bpm: bpm || 0 }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}
// An FastTracker 2 .xm (libs/zig/players/xm.zig): the same request as a MOD, the
// worklet checks it and says so (xmLoaded: ok, or the refusal's reason).
async function playXm(url, gen, bpm) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadXm", bytes: bytes, bpm: bpm || 0 }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}
async function playYm(url, gen) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadYm", bytes: bytes }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}
// `d0` (optional): zg.sndhCall's fallback -- INIT runs with this d0, unclamped,
// instead of starting subtune `tune`.
async function playSndh(url, tune, gen, d0) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    const msg = { type: "loadSndh", bytes: bytes, tune: tune || 0 };
    if (d0 !== undefined) msg.d0 = d0;
    audioNode.port.postMessage(msg, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}

// An Atari 8-bit SAP: its own 6502 code on the machine's POKEY (libs/zig/players/sap_player.zig).
// `tune` counts from 1, 0 = the file's DEFSONG, as an SNDH's.
async function playSap(url, tune, gen) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadSap", bytes: bytes, tune: tune || 0 }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}

// A Jochen Hippel Amiga module (.hip): its own 68000 replay on an emulated Paula
// (libs/zig/players/hip_player.zig). `tune` counts from 1, 0 = the first song.
async function playHip(url, tune, gen) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadHip", bytes: bytes, tune: tune || 0 }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}

// A klystrack song (.kt): cyd's synth on the four Paula channels (libs/zig/players/kt.zig).
// The worklet checks it and says so (ktLoaded: ok, or the refusal's reason).
async function playKt(url, gen) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadKt", bytes: bytes }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}

// A Commodore 64 .sid (PSID): cRSID renders it (libs/zig/players/sid.zig); an RSID is refused
// (sidLoaded says why). `tune` counts from 1, 0 = the file's default.
async function playSid(url, tune, gen) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadSid", bytes: bytes, tune: tune || 0 }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}

// A Mega Drive .vgm / .vgz: our YM2612 + SN76489 render it (libs/zig/players/vgm.zig); vgmLoaded says why
// one is refused. A .vgz goes as it is: the engine inflates it.
async function playVgm(url, gen) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadVgm", bytes: bytes }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}

// Stop a raw sample by (re)loading a tiny silent buffer onto the channel — the
// sealed chip has no raw-stop, so this overwrites it with silence.
function stopRaw() {
    if (audioNode) audioNode.port.postMessage(
        { type: "loadRaw", bytes: new Uint8Array([128, 128, 128, 128]).buffer, rate: 12517, unsigned: true });
}

async function playRaw(url, rate, unsigned, gen) {
    await startAudio();
    if (!audioNode) return; // no audio in this context
    const bytes = await fetch(url).then(r => r.arrayBuffer());
    if (gen !== undefined && gen !== songGen) return; // a newer song request (or a stop) won
    audioNode.port.postMessage({ type: "loadRaw", bytes: bytes, rate: rate || 12517, unsigned: !!unsigned }, [bytes]);
    const b = document.querySelector('.sound_button'); if (b) b.textContent = "Sound off";
}
// Play a scene-requested music file BY NAME (a path under music/). The extension
// picks the player — the host keeps no per-scene playlist. Name comes from wasm
// (zigos.requestSong), so reject a path escape defensively.
// Every request bumps songGen; a fetch that resolves after a newer request (a
// stop included) is dropped, so a slow earlier song can never start over it.
let songGen = 0;
function playSongByName(name, tune) {
    const gen = ++songGen;
    sndhResident = null; // whatever this request is, it replaces the SNDH playing
    // "none" is the reserved stop request (zg.stopSong / zm_stop_song / stop_song):
    // the same player reset the machine does when a program ends.
    if (paulaCart) { console.warn(`song ${name} refused: the cart holds the Paula channels`); return; }
    if (name === "none") { if (audioNode) audioNode.port.postMessage({ type: "reset" }); return; }
    if (!name || name.includes("..") || name.startsWith("/")) return;
    const url = "music/" + name;
    // An effect queued after this request waits until its load is posted.
    if (name.endsWith(".mod")) songPosted = playMod(url, gen, tune).catch(() => {}); // a MOD's tune field is its start BPM
    else if (name.endsWith(".xm")) songPosted = playXm(url, gen, tune).catch(() => {}); // an XM's too
    else if (name.endsWith(".ymraw")) playYm(url, gen);
    // Only an SNDH has subtunes; `tune` counts from 1, 0 = the image's default.
    else if (name.endsWith(".sndh")) sndhResident = { name, gen, ready: playSndh(url, tune, gen) };
    else if (name.endsWith(".sap")) playSap(url, tune, gen);
    else if (name.endsWith(".hip")) playHip(url, tune, gen);
    else if (name.endsWith(".kt")) songPosted = playKt(url, gen).catch(() => {});
    else if (name.endsWith(".sid")) songPosted = playSid(url, tune, gen).catch(() => {}); // a subtune from 1, 0 = default
    else if (name.endsWith(".vgm") || name.endsWith(".vgz")) songPosted = playVgm(url, gen).catch(() => {});
    else if (name.endsWith(".raw")) playRaw(url, 12517, false, gen);
}
// zg.sndhCall(name, d0): INIT(d0) on the SNDH already playing, no fetch and no
// reload. If `name` is not that image, load it and let d0 be its first INIT
// (so a later call chains on this load). Posted after the load's own message,
// so the worklet always sees load -> call, in the cart's order.
function sndhCallByName(name, d0) {
    if (!name.endsWith(".sndh") || name.includes("..") || name.startsWith("/")) return;
    const r = sndhResident;
    if (r && r.name === name) {
        r.ready.then(() => {
            if (r.gen === songGen && audioNode) audioNode.port.postMessage({ type: "sndhCall", d0 });
        }).catch(() => {}); // a failed load already reported itself; one report is enough
        return;
    }
    const gen = ++songGen;
    sndhResident = { name, gen, ready: playSndh("music/" + name, 0, gen, d0) };
}

// zg.sfxPlay / sfxStop / ymWrite / requestModVolume / requestSndhMode: `n` 16-byte entries at `at` in the cart's
// memory (layout: libs/zig/sfx_queue.zig). A play's PCM is copied NOW, while
// the cart's pointer is good. Each message waits for the load of the song
// requested before it (songPosted), so an effect never lands on the tune it
// was not meant for, and sfxChain keeps them in the cart's order.
let songPosted = Promise.resolve();
let sfxChain = Promise.resolve();
function postSfx(mem, at, n) {
    const SONG_KINDS = [null, "loadSndh", "loadSap", "loadXm", "loadHip", "loadKt", "loadSid", "loadVgm"]; // requestSongBytes' kind -> message
    const dv = new DataView(mem.buffer, at, n * 16);
    const msgs = [];
    for (let i = 0; i < n; i++) {
        const o = i * 16, op = dv.getUint8(o), a = dv.getUint8(o + 1);
        if (op === 1) {
            const ptr = dv.getUint32(o + 4, true), len = dv.getUint32(o + 8, true);
            const bytes = new Uint8Array(mem.buffer, ptr, len).slice().buffer;
            msgs.push({ type: "sfxPlay", bytes, rate: dv.getUint32(o + 12, true), loop: a });
        } else if (op === 2) msgs.push({ type: "sfxStop", loopOnly: a });
        else if (op === 3) msgs.push({ type: "sfxYm", reg: a, val: dv.getUint8(o + 2) });
        else if (op === 4) msgs.push({ type: "modGain", q16: dv.getUint32(o + 8, true) }); // zg.requestModVolume
        else if (op === 5) msgs.push({ type: "sndhMode", mode: a }); // zg.requestSndhMode
        else if (op === 6) { // zg.samplePlay: the whole sample, played by the audio thread on its own
            const ptr = dv.getUint32(o + 4, true), len = dv.getUint32(o + 8, true);
            const bytes = new Uint8Array(mem.buffer, ptr, len).slice().buffer;
            msgs.push({ type: "samplePlay", bytes, rate: dv.getUint32(o + 12, true), loop: a });
            sndhResident = null; // the stream ring is written over the SNDH's 68000 RAM
        } else if (op === 7) msgs.push({ type: "sampleStop" });
        else if (op === 8) { // zg.requestSongBytes: a song image from the cart's own RAM (its disk)
            const ptr = dv.getUint32(o + 4, true), len = dv.getUint32(o + 8, true);
            const bytes = new Uint8Array(mem.buffer, ptr, len).slice().buffer;
            const type = SONG_KINDS[a];  // sfx_queue.zig SongKind
            if (!type) { console.warn(`requestSongBytes: unknown song kind ${a}, dropped`); continue; }
            ++songGen;           // a song still being fetched by name must not start over this one
            sndhResident = null; // not a named image: zg.sndhCall cannot reach it
            const tune = dv.getUint8(o + 2); // an XM's is its start BPM, as loadXm's bpm
            if (type === "loadKt") msgs.push({ type, bytes, tune: dv.getUint32(o + 12, true) }); // a .kt's start row: 32 bits
            else msgs.push(type === "loadXm" ? { type, bytes, bpm: tune } : { type, bytes, tune });
        }
    }
    const after = songPosted;
    sfxChain = sfxChain.then(() => after).then(() => {
        for (const m of msgs) if (audioNode) audioNode.port.postMessage(m, m.bytes ? [m.bytes] : []);
    }).catch(() => {}); // a failed song load already reported itself
}

// Boot-sector beep: a raw YM2149 tone (no song player). Exposed to the boot program
// as the `beep` import; the host stops it (beepStop) when the cart chainloads.
async function beep() {
    await startAudio();
    if (audioNode) audioNode.port.postMessage({ type: "beep" });
}
function beepStop() {
    if (audioNode) audioNode.port.postMessage({ type: "beepStop" });
}

// Streaming raw audio: a scene starts a ring player then feeds it chunks it pulls
// off the disk (see STREAM scene). The host only relays — the ring lives in the
// worklet (audio-worklet-sealed.js), fed at the play rate so it never fills.
// Remember the scene's stream request. We must NOT create the AudioContext here:
// that only succeeds inside a user gesture (Sound-on / first interaction), otherwise
// the browser opens it suspended and silent. startAudio() flushes this once audio is live.
function hostAudioStreamStart(rate, channels = 1) {
    if (channels !== streamChannels) recentChunks.length = 0; // the other layout's bytes: no pre-fill
    streamRate = rate;
    streamChannels = channels;
    streamStarted = false;
    streamPlayed = 0; // the new stream's counter starts at 0 (the next audioState says where it is)
    flushPendingStream(); // no-op until audio is enabled, then startAudio() calls it
}
// Issue streamStart to the worklet and pre-fill the ring from the most-recent audio so
// playback starts buffered (no underrun/noise even if the scene began streaming before
// the user turned sound on). Idempotent per audioNode via streamStarted.
function flushPendingStream() {
    if (streamRate === null || !audioNode || streamStarted) return;
    streamStarted = true;
    postStream({ type: "streamStart", rate: streamRate, channels: streamChannels });
    sndhResident = null; // the ring is written over the SNDH's 68000 RAM
    for (const chunk of recentChunks) {
        const bytes = chunk.slice().buffer;
        audioNode.port.postMessage({ type: "streamFeed", bytes, channels: streamChannels }, [bytes]);
    }
}
// Silence the stream: the machine asked the speaker to stop, which the looping
// ring will not do by itself.
function hostAudioStreamStop() {
    streamRate = null;
    streamStarted = false;
    streamPlayed = 0; // no stream: the counter reads 0, as the worklet's will
    streamChannels = 1; // a feed before the next start is the mono ring's (its pre-fill)
    recentChunks.length = 0; // nothing to pre-fill a restart with
    // A cart holding the Paula channels: its claim already silenced the ring, and song RAM is its chip RAM.
    if (audioNode && !paulaCart) postStream({ type: "streamStop" });
}
function hostAudioFeed(ptr, len, channels = 1) {
    if (len <= 0 || channels !== streamChannels) return; // a feed of the other layout than the stream started
    const src = new Uint8Array(memory.buffer, ptr, len); // live view into wasm memory
    recentChunks.push(src.slice()); // keep a copy for the ring pre-fill (transfer detaches)
    if (recentChunks.length > 32) recentChunks.shift(); // ~32 blocks = 16 KiB = half the ring
    if (!audioNode || !streamStarted) return; // audio not live / stream not started yet
    const bytes = src.slice().buffer; // transferable copy
    audioNode.port.postMessage({ type: "streamFeed", bytes, channels }, [bytes]);
}
// The MP3 stream (zg.mp3Ctl / mp3Feed / mp3Status). Until sound is on, the cart's controls and
// bytes wait here, in order (a start empties the queue: the stream begins again), so a cart that
// started before the gesture plays from its first byte; the cart sees "used" 0 meanwhile and
// stops feeding at a full ring, so the queue holds at most the ring (64 KiB) and one feed.
const mp3Pending = [];
let mp3State = [0, 0, 0]; // the worklet's audioMp3Status(0..2), from its last audioState
function hostMp3Ctl(op, arg) {
    if (op === 0) mp3Pending.length = 0;
    mp3Post({ type: "mp3Ctl", op: op >>> 0, arg: arg >>> 0 });
}
function hostMp3Feed(ptr, len) {
    if (len <= 0) return;
    const bytes = new Uint8Array(memory.buffer, ptr, Math.min(len, 32768)).slice().buffer;
    mp3Post({ type: "mp3Feed", bytes }, [bytes]);
}
function hostMp3Status(which) {
    return (mp3State[which] ?? 0) >>> 0;
}
function mp3Post(msg, transfer) {
    if (audioNode && !mp3Pending.length) audioNode.port.postMessage(msg, transfer || []);
    else mp3Pending.push([msg, transfer || []]);
}
function flushMp3() {
    if (!audioNode) return;
    for (const [msg, transfer] of mp3Pending.splice(0)) audioNode.port.postMessage(msg, transfer);
}
// A cart's Paula (HW 1.14.0). The claim is the loader's until sound is on, so it keeps a copy of
// chip RAM: uploads made before the worklet exists are posted with the claim. Writes before then
// are dropped, as hostAudioFeed's are: the cart's next trigger plays.
const PAULA_CHIP = 0x100000; // machine/sdk/audio.zig SONG_CAP: chip RAM is song RAM
let paulaCart = null; // { lead, chip } while the cart holds the channels
function hostPaulaClaim(lead) {
    paulaCart = { lead: lead >>> 0, chip: new Uint8Array(PAULA_CHIP) };
    flushPaulaClaim();
    return 1;
}
function flushPaulaClaim() {
    if (!paulaCart || !audioNode) return;
    const chip = paulaCart.chip.slice().buffer;
    audioNode.port.postMessage({ type: "paulaClaim", lead: paulaCart.lead, chip }, [chip]);
}
function hostPaulaUpload(src, off, len) {
    if (!paulaCart || len <= 0 || off + len > PAULA_CHIP || src + len > memory.buffer.byteLength) return;
    const bytes = new Uint8Array(memory.buffer, src, len);
    paulaCart.chip.set(bytes, off);
    if (!audioNode) return;
    const copy = bytes.slice().buffer;
    audioNode.port.postMessage({ type: "paulaUpload", off, bytes: copy }, [copy]);
}
function hostPaulaWrite(ptr, n) {
    if (!paulaCart || !audioNode || n <= 0 || ptr + 16 * n > memory.buffer.byteLength) return;
    const bytes = new Uint8Array(memory.buffer, ptr, 16 * n).slice().buffer;
    audioNode.port.postMessage({ type: "paulaWrite", bytes }, [bytes]);
}
function hostPaulaRelease() {
    if (!paulaCart) return;
    paulaCart = null;
    if (audioNode) audioNode.port.postMessage({ type: "paulaRelease" });
}
// The BARD queue (table 1.12, libs/zig/bard.zig): the cart's ring of timed commands, taken once a
// frame and posted to the worklet (apps/zig/demo_audio_sidlive.zig plays them at their samples);
// the worklet's position and events come back in its audioState. fpga/host/bardq_pump.c is the
// native host's and BARD's copy of bardDrain / bardPublish. Until sound is on nothing is taken: the
// cart's ring fills, and the cart's first batch plays once the worklet is up.
let bardCart = null; // { block, lead } while the cart's queue is open
function hostBardAttach(block, lead) {
    const u = new Uint32Array(memory.buffer);
    if (!block) { bardCart = null; if (audioNode) audioNode.port.postMessage({ type: "bardClose" }); return 0; }
    if (block & 15 || block + 64 > memory.buffer.byteLength || u[block >>> 2] !== 0x51424d5a) return 0;
    bardCart = { block, lead: lead >>> 0 };
    flushBardOpen();
    return 1;
}
function flushBardOpen() {
    if (bardCart && audioNode) audioNode.port.postMessage({ type: "bardOpen", lead: bardCart.lead });
}
function bardFrame() {
    if (!bardCart || !audioNode) return;
    const words = bardDrain(new Uint32Array(memory.buffer), bardCart.block >>> 2);
    if (words.length) audioNode.port.postMessage({ type: "bardCmds", words: words.buffer }, [words.buffer]);
}
// BARD jobs (table 1.24, libs/zig/bard_job.zig): on the board BARD serves the cart's jobs while the cart
// runs; here the page does, after the cart's frame, through the cart's own server (its bardJobServe
// export: the kernels BARD runs, so the same bytes), and at once when the cart waits on a job (a cart
// that waits inside the frame it posted in: BARD would have been working meanwhile). Without the
// export the cart serves its own jobs inside its frame (0: no coprocessor here).
let jobCart = false; // the cart's block is open
function hostBardJob(op, arg) {
    if (op === 0) { jobCart = !!arg && typeof demo.bardJobServe === "function"; return jobCart ? 1 : 0; }
    if (!jobCart) return 0;
    if (op === 3) { demo.bardJobServe(); return 1; } // WAIT: serve now
    return op === 1 ? 1 : 0; // KICK taken; POLL: not before the frame ends
}
function bardJobFrame() {
    if (jobCart) demo.bardJobServe();
}
// The ring's new commands as {t, addr, value, 0} words, the cart's tail moved past them. An entry
// is taken only when its seq is its index (a reader never takes half an entry).
function bardDrain(u, b) {
    const cap = u[b + 1], head = u[b + 4], out = [];
    let tail = u[b + 5];
    if (!cap || cap & (cap - 1) || (head - tail) >>> 0 > cap) return new Uint32Array(0);
    for (; tail !== head; tail = (tail + 1) >>> 0) {
        const e = b + 16 + 4 * (tail & (cap - 1));
        if (u[e + 3] !== tail) break;
        out.push(u[e], u[e + 1], u[e + 2], 0);
    }
    u[b + 5] = tail;
    return Uint32Array.from(out);
}
// The sound side's answer into the cart's block: its position, and each event (t, kind, arg) the
// ring has room for (else counted lost).
function bardPublish(u, b, st) {
    u[b + 7] = st.pos >>> 0;
    u[b + 8] = st.anchored ? 1 : 0;
    const cap = u[b + 1], evCap = u[b + 2], ev = st.events || [];
    for (let i = 0; i + 2 < ev.length; i += 3) {
        const head = u[b + 9];
        if (!evCap || (head - u[b + 10]) >>> 0 >= evCap) { u[b + 11] = (u[b + 11] + 1) >>> 0; continue; }
        const e = b + 16 + 4 * cap + 4 * (head % evCap);
        u[e] = ev[i]; u[e + 1] = ev[i + 1]; u[e + 2] = ev[i + 2]; u[e + 3] = head;
        u[b + 9] = (head + 1) >>> 0;
    }
}
window.playMod = playMod;
window.playYm = playYm;
window.playRaw = playRaw;
