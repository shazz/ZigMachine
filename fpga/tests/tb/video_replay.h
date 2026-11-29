// Replays one recorded frame (video_dump.h) through a top that has the
// compositor's ports (video_drive.h), in the machine's own order: the BG pass
// of every line (hwClear), then, for each enabled plane, LATCH and a PLANE pass
// of every line folded into the picture (hwRenderPlane), or a MIX pass of every
// line when no plane is enabled; then PRESENT.
//
// Before every pass it plays the CPU: it writes, through the CPU port, each
// register / palette / BEAM word whose value differs from what the machine held
// when it computed that pass of that line. With `check_passes` it then reads
// the PFB row the pass left in memory and compares all 800 pixels with the
// machine's. The words the compositor writes itself (BACKGROUND, BEAM_COUNT,
// BEAM_DROPPED, FRAME) are checked against the machine's next state record
// instead of being overwritten unseen. `check_picture` compares the picture
// the frame built with the browser's (f<N>.mix).
//
// With `fuse`, a frame whose clear cannot differ line to line (no global HBL
// handler, no BEAM writes) is cleared as cycles/vseq.c does it: one CLEAR, then
// the first layer's passes taken with `fill` paint each line over its colour.
//
// With `line_major`, every enabled plane is one line-major group, as
// cycles/vseq_group.c runs the planes below the first handler plane: all of them
// LATCHed, then per line each plane's pass, the later ones `hold`, all but the
// last `keep`. Each pass still gets the state the machine consumed for it, so
// any frame tests the RTL's side (the rows never leave the line buffer and the
// accumulator); which planes may form a group is tools/video_order.py's
// question. The PFB row is compared after the group's last pass (none with
// `nopfb`, which stores the picture only), the picture as always. `lm_break`
// sends a wrong bit on the held passes (1 `fill`, 2 `first`), or 3 compares the
// PFB of a `nopfb` frame (a hashed frame left with it on): each must be caught.
#pragma once
#include <cstdio>
#include <cstring>

#include "video_dump.h"  // first: the memmap macros video_drive.h uses
#include "video_drive.h"

namespace vd {

// The register words the compositor stores (zm_video_regs.v IMPL; 3, 5, 6, 7: the TC fade, HW 1.16.0).
const int kRegWords[] = {0, 1, 3, 5, 6, 7, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 25, 26, 30, 31};
// ... and the ones it writes itself.
const int kOwnWords[] = {ZM_REG_BACKGROUND / 4, ZM_REG_BEAM_COUNT / 4, ZM_REG_BEAM_DROPPED / 4, ZM_REG_FRAME / 4};

template <typename RigT> struct Replay {
    RigT& rig;
    const Frame* f = nullptr;
    bool check_passes = true;
    bool fuse = false;  // CLEAR + `fill` where the clear allows it (vseq.c)
    bool fused = false; // ... and this frame was
    bool line_major = false, nopfb = false;  // every enabled plane as one group; no PFB store
    int lm_break = 0;  // a wrong bit on the held passes (1 fill, 2 first), 3 nopfb on a compared frame
    int word0 = -1;    // --readback0: 1 = word 0 reads back as the machine's (BLEND, the boot probe), 0 = reads 0
    uint32_t dbase = Mem::kFb0;  // the picture this frame builds (zm_video_comp alone)
    uint32_t pal[PAL_WORDS] = {}, beam[BEAM_WORDS] = {};  // what the RTL RAMs hold
    long bad_pixels = 0, bad_regs = 0, bad_picture = 0;
    long max_pass = 0, frame_clocks = 0, max_line = 0;  // clocks
    long line_clocks[LINES] = {};

    explicit Replay(RigT& r) : rig(r) {}

    // A register word goes to the RTL when the machine's value differs from what the replay last
    // wrote (or from the RTL's own, for the words it writes back): as the CPU, which stores only what
    // it changes. Not against the RTL's current value: the copper list (zm_video_copper.v) writes
    // HSCROLL itself, and the machine's state does not show it on a line with no handler.
    uint32_t reg_sent[REG_WORDS] = {};
    bool reg_fresh = true;  // the frame's first apply writes every word
    void apply_regs(const State& s) {
        for (int w : kRegWords) {
            bool own = false;
            for (int o : kOwnWords) own |= o == w;
            uint32_t want = s[size_t(w)], was = own ? rig.reg_read(w) : reg_sent[w];
            // The TC fade words are four planes' bytes (HW 1.16.0): the CPU stores the bytes it
            // changes, so a lane only the copper wrote is never rewritten from here.
            uint32_t be = 0;
            for (int b = 0; b < 4; b++) be |= ((want ^ was) >> (8 * b) & 0xFF) ? 1u << b : 0u;
            bool bytes = w == ZM_REG_TC_FADE / 4 || w == ZM_REG_TC_OFS_R / 4 || w == ZM_REG_TC_OFS_G / 4 ||
                         w == ZM_REG_TC_OFS_B / 4;
            if (reg_fresh || was != want) rig.cpu_write(uint32_t(w) * 4, want, reg_fresh || !bytes ? 0xFu : be);
            reg_sent[w] = want;
        }
        reg_fresh = false;
    }
    void apply_ram(const State& s, int first, int n, uint32_t* shadow, uint32_t off) {
        for (int i = 0; i < n; i++) {
            if (shadow[i] == s[size_t(first + i)]) continue;
            shadow[i] = s[size_t(first + i)];
            rig.cpu_write(off + uint32_t(i) * 4, shadow[i]);
        }
    }
    void check_own(const State& want, int y) {
        for (int w : kOwnWords) {
            uint32_t got = rig.reg_read(w);
            if (got == want[size_t(w)] || ++bad_regs > 10) continue;
            std::printf("FAIL line %d: register word %d = %08x, machine %08x\n", y, w, got, want[size_t(w)]);
        }
    }
    // The TC fade words a copper REG writes (HW 1.16.0): at the frame's end the RTL's read-back must be
    // what the machine left in memory, as cycles/vseq_group.c copies them back.
    void check_copyback(const State& want) {
        for (int w : {ZM_REG_TC_FADE / 4, ZM_REG_TC_OFS_R / 4, ZM_REG_TC_OFS_G / 4, ZM_REG_TC_OFS_B / 4}) {
            uint32_t got = rig.reg_read(w);
            if (got == want[size_t(w)] || ++bad_regs > 10) continue;
            std::printf("FAIL frame end: register word %d = %08x, machine %08x\n", w, got, want[size_t(w)]);
        }
        // HW 1.22.0: a BLEND compositor answers word 0 (RESOLUTION, BLEND) for cycles/bcaps.c's probe; others 0.
        uint32_t got0 = word0 < 0 ? 0 : rig.reg_read(0), want0 = word0 > 0 ? want[0] : 0;
        if (word0 >= 0 && got0 != want0 && ++bad_regs <= 10)
            std::printf("FAIL frame end: word 0 reads back %08x, expected %08x\n", got0, want0);
    }
    void compare(int k, int y) {
        if (!check_passes) return;
        const uint32_t* want = f->row(k, y);
        for (int x = 0; x < ROW; x++) {
            uint32_t got = rig.mem.word_at(uint32_t(ZM_OFF_PFB + (y * ROW + x) * 4));
            if (got == want[x]) continue;
            if (++bad_pixels <= 10)
                std::printf("FAIL pass %d line %d x %d: rtl %08x machine %08x\n", k, y, x, got, want[x]);
        }
    }
    static uint32_t half(const State& s, uint32_t off) { return s[size_t(off / 4)] >> (off % 4 * 8) & 0xFFFF; }
    // vseq.c's test: nothing can change between the clear's lines.
    bool clearable() const {
        const State& s = *f->consumed(0, 0);
        return half(s, ZM_REG_GLOBAL_HBL_ID) == 0 && half(s, ZM_REG_BEAM_COUNT) == 0;
    }
    void clear_fused() {
        apply_regs(*f->consumed(0, 0));
        rig.command(5, 0, 0);
        if (f->end[0]) check_own(*f->end[0], LINES - 1);
    }
    void pass(int op, int p, int y, bool first, bool fill = false, unsigned ext = 0) {
        long c = rig.command(op, p, y, op != 0, first, fill, ext);
        line_clocks[y] += c;
        if (c > max_pass) max_pass = c;
    }
    void bg_line(int y) {
        apply_regs(*f->consumed(0, y));
        apply_ram(*f->consumed(0, y), BEAM0, BEAM_WORDS, beam, ZM_OFF_BEAM_TABLE);
        pass(0, 0, y, false);
        // The machine's state just after this line: next line's PRE, or the end.
        StateP next = y + 1 < LINES ? f->pre[0][y + 1] : f->end[0];
        if (next) check_own(*next, y);
        compare(0, y);
    }
    void plane_line(int p, int y, bool first, bool fill) {
        const int k = p + 1;
        const State& s = *f->consumed(k, y);
        apply_regs(s);
        apply_ram(s, PAL0 + p * ZM_PAL_ENTRIES, ZM_PAL_ENTRIES, pal + p * ZM_PAL_ENTRIES, ZM_OFF_PAL + p * ZM_PAL_BYTES);
        pass(1, p, y, first, fill);
        compare(k, y);
    }
    // The planes in g, line-major: g0 loads (or fills) and folds first, the others hold.
    void group_frame(unsigned g, bool fill) {
        int top = -1;
        for (int p = 0; p < ZM_NB_PLANES; p++)
            if ((g >> p) & 1) apply_regs(*f->start[p + 1]), rig.command(2, p, 0), top = p;
        for (int y = 0; y < LINES; y++) {
            bool g0 = true;
            for (int p = 0; p <= top; p++) {
                if (!((g >> p) & 1)) continue;
                const State& s = *f->consumed(p + 1, y);
                apply_regs(s);
                apply_ram(s, PAL0 + p * ZM_PAL_ENTRIES, ZM_PAL_ENTRIES, pal + p * ZM_PAL_ENTRIES,
                          ZM_OFF_PAL + p * ZM_PAL_BYTES);
                unsigned ext = (g0 ? 0u : 1u) | (p != top ? 2u : 0u) | (p == top && nopfb ? 4u : 0u);
                bool first = g0 || lm_break == 2, fl = fill && (g0 || lm_break == 1);
                pass(1, p, y, first, fl, ext);
                g0 = false;
            }
            if (!nopfb || lm_break == 3) compare(top + 1, y);
        }
    }
    // WRITEBACK (HW 1.9.0): the palettes the compositor holds at the frame's end, out to the region,
    // must be the machine's (its copper lists wrote them in memory as it went).
    void check_writeback(const State& end) {
        // A plane no pass reads gets its palette here, as the snoop would have given it on the board.
        for (int p = 0; p < ZM_NB_PLANES; p++)
            if (!((f->planes >> p) & 1))
                apply_ram(end, PAL0 + p * ZM_PAL_ENTRIES, ZM_PAL_ENTRIES, pal + p * ZM_PAL_ENTRIES,
                          ZM_OFF_PAL + p * ZM_PAL_BYTES);
        rig.command(6, 0, 0);
        for (int i = 0; i < PAL_WORDS; i++) {
            uint32_t got = rig.mem.word_at(uint32_t(ZM_OFF_PAL + i * 4)), want = end[size_t(PAL0 + i)];
            if (got == want || ++bad_regs > 10) continue;
            std::printf("FAIL writeback palette word %d = %08x, machine %08x\n", i, got, want);
        }
    }
    void check_picture() {
        for (int y = 0; y < LINES; y++)
            for (int x = 0; x < ROW; x++) {
                uint32_t got = rig.mem.word_at(dbase + uint32_t(y * ROW + x) * 4);
                const uint8_t* m = &f->mix[(size_t(y) * ROW + size_t(x)) * 3];
                uint32_t want = uint32_t(m[0]) | uint32_t(m[1]) << 8 | uint32_t(m[2]) << 16;
                if (got == want || ++bad_picture > 5) continue;
                std::printf("FAIL picture line %d x %d: rtl %06x browser %06x\n", y, x, got, want);
            }
    }
    void run() {
        std::memcpy(rig.mem.bytes.data(), f->mem.data(), std::min(f->mem.size(), size_t(Mem::kFb0)));
        // The dump holds this frame's cleared PFB: poison it, so every row must come from a pass.
        std::memset(rig.mem.bytes.data() + ZM_OFF_PFB, 0xA5, ZM_PFB_BYTES);
        std::memset(line_clocks, 0, sizeof line_clocks);
        reg_fresh = true;
        long t0 = rig.cycles;
        fused = fuse && clearable();
        if (fused) clear_fused();
        else
            for (int y = 0; y < LINES; y++) bg_line(y);
        unsigned g = line_major ? f->planes : 0;
        if (g) group_frame(g, fused);
        bool first = g == 0;
        StateP last = f->end[0];
        for (int p = 0; p < ZM_NB_PLANES; p++) {
            if (!((f->planes >> p) & 1)) continue;
            if (f->end[p + 1]) last = f->end[p + 1];
            if ((g >> p) & 1) continue;
            apply_regs(*f->start[p + 1]);
            rig.command(2, p, 0);
            for (int y = 0; y < LINES; y++) plane_line(p, y, first, first && fused);
            first = false;
        }
        if (first)  // no plane enabled: the loader shows the cleared PFB on canvas 0
            for (int y = 0; y < LINES; y++) {
                pass(3, 0, y, true, fused);
                if (fused) compare(0, y);  // the clear's row, painted by this pass
            }
        rig.command(4, 0, 0);
        if (last) check_own(*last, LINES - 1);  // the passes after the clear wrote none of them
        if (last) check_writeback(*last), check_copyback(*last);
        frame_clocks = rig.cycles - t0;
        for (long c : line_clocks) max_line = c > max_line ? c : max_line;
    }
};

}  // namespace vd
