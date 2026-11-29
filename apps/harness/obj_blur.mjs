// apps/harness/obj_headless.mjs, check 6: the RADIAL BLUR (B / V / N, obj/blurctl.zig).
// The glow is plane 0 (under the object's plane 1), so the object's own pixels must be the
// same with the blur on or off; the glow is a brightness ramp, only in rows 24..175.
//   OFF         plane 0 empty; the object rows are the old pictures (checked in 1 and 5)
//   FEEDBACK    glow pinned at frame 60 and 120 (the streaks build over frames)
//   MULTIPASS   glow pinned at frame 60
//   V, N        the centre and the strength change the glow; B x5 is OFF again, glow gone (B x3, x4: the TC modes, obj_blur_tc.mjs)
import { OBJ_Y0, OBJ_Y1, W, H, key } from "./obj_machine.mjs";
import { PINS_BLUR } from "./obj_pins.mjs";

const glowHash = (S) => S.hashOf(S.glow());
const lit = (g) => g.reduce((n, v) => n + (v ? 1 : 0), 0);

export async function checkBlur({ boot, press, fail, OUT }) {
    const frames = async (keys, n) => {
        const S = await boot();
        for (const k of keys) press(S, k);
        const got = [];
        for (let f = 1; f <= n; f++) { S.frame(); if (f % 60 === 0) got.push(glowHash(S)); }
        return { S, got };
    };
    const off = await frames("", 120);
    if (lit(off.S.glow()) !== 0) fail("blur OFF: the glow plane is not empty");
    const fb = await frames("b", 120), mp = await frames("bb", 120);
    for (const [name, r, want] of [["FEEDBACK", fb, PINS_BLUR.feedback], ["MULTIPASS", mp, PINS_BLUR.multipass]]) {
        const g = r.S.glow();
        if (lit(g) < 500) fail(`blur ${name}: the glow is empty (${lit(g)} pixels)`);
        if (g.some((v, i) => v && (i < OBJ_Y0 * W || i >= OBJ_Y1 * W))) fail(`blur ${name}: glow outside rows ${OBJ_Y0}..${OBJ_Y1 - 1}`);
        if (JSON.stringify(r.got) !== JSON.stringify(want)) fail(`blur ${name}: glow hashes ${JSON.stringify(r.got)}, pinned ${JSON.stringify(want)}`);
        if (OUT) await r.S.shot(`${OUT}/obj_blur_${name.toLowerCase()}.png`);
    }
    if (fb.got[1] === mp.got[1]) fail("blur: FEEDBACK and MULTIPASS give the same glow");
    // the object plane is untouched by the blur
    if (off.S.hash() !== fb.S.hash() || off.S.hash() !== mp.S.hash()) fail("blur: the object plane differs with the blur on");
    // V and N change the glow; the strength moves the streaks
    const base = mp.got[0];
    const v = await frames("bbv", 60), vv = await frames("bbvv", 60), n = await frames("bbn", 60);
    if (new Set([base, v.got[0], vv.got[0], n.got[0]]).size !== 4) fail("blur: V (object / light centre) and N (strength) do not change the glow");
    // B x5 is OFF again (x3 and x4 are the TC modes, obj_blur_tc.mjs) and the glow plane is wiped
    const S = (await frames("bbbbb", 30)).S;
    if (lit(S.glow()) !== 0) fail("blur: B five times does not leave the glow plane empty");
    // the blur's HUD line (rows 0..7) and its help (192..199) are drawn
    const S2 = (await frames("b", 3)).S;
    if (!S2.rows(0, 8).some((x) => x) || !S2.rows(192, H).some((x) => x)) fail("blur: no status line at the top or no help at the bottom");
}
