// apps/harness/obj_headless.mjs, check 6b: the TRUE-COLOUR radial blur (B x3 TC FEEDBACK, B x4 TC MULTIPASS;
// obj/blurtc.zig + blur565.zig, ZM-X v3 avg565 / add565s / scale565 through rom.wasm's twins).
// The glow is plane 2 (RGB565, ABOVE the object's plane 1) in FRESCO's ADD mode, so the glow adds light to the
// object instead of sitting behind it; plane 0 (the 8-bit glow) is off. Pinned: the raw glow plane at frames 60 and
// 120 and the machine's composited picture at frame 60 (what the board shows).
import { OBJ_Y0, OBJ_Y1, W, H, TC_PLANE, key } from "./obj_machine.mjs";
import { PINS_BLUR } from "./obj_pins.mjs";

const ADD = 1;
const lit = (g) => g.reduce((n, v) => n + (v ? 1 : 0), 0);
const sum565 = (g) => g.reduce((n, v) => n + (v >> 11) + ((v >> 5) & 63) / 2 + (v & 31), 0);

export async function checkBlurTc({ boot, press, fail, BREAK, OUT }) {
    // Run `keys`, then `n` frames; the last is the mixer's. Returns the machine, the raw glow and the picture hashes.
    const run = async (keys, n, at = [60, 120]) => {
        const S = await boot();
        for (const k of keys) press(S, k);
        if (BREAK === "tc" && keys.length >= 3) S.setBlend(TC_PLANE, 0); // --break tc: the glow plane left in ALPHA (opaque over the object)
        const got = []; let pic = null;
        for (let f = 1; f <= n; f++) {
            if (f === 60) { pic = S.mixFrame(); } else S.frame();
            if (at.includes(f)) got.push(S.hashOf(S.tcGlow()));
        }
        return { S, got, pic, picHash: pic ? S.hashOf(pic) : null };
    };
    const off = await run("", 60), off120 = await run("", 120);
    const tf = await run("bbb", 120), tm = await run("bbbb", 120);
    for (const [name, r, want] of [["TC FEEDBACK", tf, PINS_BLUR.tc_feedback], ["TC MULTIPASS", tm, PINS_BLUR.tc_multipass]]) {
        const g = r.S.tcGlow();
        if (r.S.blendOf(TC_PLANE) !== ADD) fail(`blur ${name}: plane ${TC_PLANE} is not in ADD mode (REG_BLEND nibble ${r.S.blendOf(TC_PLANE)})`);
        if (!r.S.demo.isPlaneEnabled(TC_PLANE) || r.S.demo.isPlaneEnabled(0)) fail(`blur ${name}: want the TC plane on and the 8-bit glow plane off`);
        if (lit(r.S.glow()) !== 0) fail(`blur ${name}: the 8-bit glow plane is not empty`);
        if (lit(g) < 500) fail(`blur ${name}: the TC glow is empty (${lit(g)} pixels)`);
        if (g.some((v, i) => v && (i < OBJ_Y0 * W || i >= OBJ_Y1 * W))) fail(`blur ${name}: TC glow outside rows ${OBJ_Y0}..${OBJ_Y1 - 1}`);
        if (new Set(g).size < 20) fail(`blur ${name}: ${new Set(g).size} colours: the object's colours are not feeding the layer`);
        if (JSON.stringify(r.got) !== JSON.stringify(want?.glow)) fail(`blur ${name}: TC glow hashes ${JSON.stringify(r.got)}, pinned ${JSON.stringify(want?.glow)}`);
        if (r.picHash !== want?.picture) fail(`blur ${name}: composited picture ${r.picHash}, pinned ${want?.picture}`);
        if (OUT) await r.S.mixShot(`${OUT}/obj_blur_${name.toLowerCase().replace(" ", "_")}.png`, r.pic);
    }
    if (tf.got[1] === tm.got[1]) fail("blur: TC FEEDBACK and TC MULTIPASS give the same glow");
    // the ADD brightens: the composited picture is no darker than the same frame without the glow, and lighter where it glows
    const plain = off.S.hashOf(off.pic);
    if (plain === tm.picHash) fail("blur: the composited picture with the TC glow equals the one without it");
    const S0 = off.S, base = new Uint8Array(off.pic), withG = new Uint8Array(tm.pic);
    let darker = 0, lighter = 0;
    const PW = S0.machine.hwPhysWidth(); // the 320x200 window sits at (40, 40) of the 400x280 raster; the HUD rows differ with the blur's status line
    for (let y = 40 + OBJ_Y0; y < 40 + OBJ_Y1; y++) for (let x = 40; x < 40 + W; x++) for (let c = 0; c < 3; c++) {
        const i = 4 * (y * PW + x) + c;
        if (withG[i] < base[i]) darker++; else if (withG[i] > base[i]) lighter++;
    }
    if (darker > 0 || lighter < 1000) fail(`blur TC MULTIPASS: ADD must only brighten (${darker} darker, ${lighter} lighter channels)`);
    // the object plane is untouched; the glow is BRIGHTER than the 8-bit one's would be dim: it carries light
    if (off120.S.hash() !== tf.S.hash() || off120.S.hash() !== tm.S.hash()) fail("blur: the object plane differs with the TC blur on");
    if (sum565(tm.S.tcGlow()) <= 0) fail("blur TC MULTIPASS: no light in the glow");
    // V and N change it; B x5 is OFF again with the TC plane off and empty
    const v = await run("bbbbv", 60, [60]), n = await run("bbbbn", 60, [60]);
    if (new Set([tm.got[0], v.got[0], n.got[0]]).size !== 3) fail("blur: V (centre) and N (strength) do not change the TC glow");
    const o5 = await run("bbbbb", 30, [30]);
    if (o5.S.demo.isPlaneEnabled(TC_PLANE) || lit(o5.S.tcGlow()) !== 0) fail("blur: B five times does not turn the TC glow off and empty");
    const again = await run("bbbbbb", 30, [30]);
    if (!again.S.demo.isPlaneEnabled(0)) fail("blur: B six times (the cycle again) does not bring FEEDBACK's glow plane back");
}
