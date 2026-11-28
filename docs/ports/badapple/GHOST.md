# R93 ghost trail: the plan (Bad Apple!! grey, part 1)

Reference: a screenshot of an Amiga Bad Apple!! (Matt's, local: not in the repo): the finger shows a light-grey copy one frame behind,
plus a thin grey rim on the hand's leading edge. One frame of persistence, one grey. On the Amiga it is free: the player
double-buffers, so the previous frame still sits in the other buffer, and the display shows BOTH buffers as two
bitplanes: palette (now,before) 00 white, 01 grey, 1x black. No CPU, one extra plane fetched by the DMA.

## Ours: one 8-bit plane, two bits of the index

- Today (film.zig): plane 0, 8-bit chunky, palette 0 black / 1 white / 2 red (failure). The three codecs paint
  `fb` with @memset runs of 0/1: decoder.zig (spans, rows 100/106), tiles.zig (8x8 slots), polyfill.zig paintRow
  (rows 135/140, only rows whose crossings `changed`).
- New index = now | before<<1, i.e. 0 black, 1 white, 2 black-was-white (ghost), 3 white. Palette: 0 black,
  1 white, 2 ghost grey, 3 white; failure red moves to 4. NB the film is white on black in our palette, the Amiga
  picture is black on white: the ghost is the colour of where the SILHOUETTE was, so pick the grey between the two.
- Per frame: every pixel's index = (its old bit0 << 1) | new bit. A pixel's index only changes where the picture
  changed THIS frame or LAST frame. So: (1) remember last frame's changed rows/runs (spans: the edit list; tiles: the
  slot mask; polygons: the changed-row bitmap), (2) repaint those with before=now (the ghost ends), (3) paint this
  frame's runs with before=old bit0. Cost ~2x today's edits, still one plane (a second plane is ~0.59 Mc on KESTREL).
- Simplest correct version first: a row-level pass over the union of this and last frame's changed rows doing
  `idx = ((idx & 1) << 1) | new` per pixel; then narrow to runs if the board's Mc says so (worst frame today:
  spans 0.56 Mc read-ahead included).
- The codecs' stream formats do NOT change; only the paint step. Keep a `ghost` comptime/runtime switch (a key)
  so the plain 1-bit look stays.
- Tests: a 3-frame synthetic case per codec (pixel white->black->black reads 1, 2, 0); gate pins re-baselined on
  the synthetic film (tools/badapple/gen_film.py --synth) with the ghost on, the old pins kept for ghost off.
- Board check: the three LOCAL real-film carts (install_badapple3.sh after SPLIT=1 build_badapple.sh), OSD fps and
  missed=0, compare against the Amiga screenshot on the finger scene.
- Later (R93 part 2): a longer fade = more history bits (index = 3 bits, 2 greys), and real 4-grey anti-aliasing
  from the video (~2x stream; the polygon stream has the most room).
