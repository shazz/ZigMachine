/* A cart's D$ refills on several ZIGGY D$ geometries at once (R85, tools/dcache_trace.py).
 *
 * dcache_trace.py compiles a native host whose cart.c calls dt_load() on every wasm load and
 * dt_copy() on every memory.copy, and dt_frame() at each cart frame. Each geometry below is a
 * VexRiscv DataCache as GenZm builds it: 32-byte lines, write-through and no write-allocate (a
 * store never refills, so stores are not traced), a refill per load miss, the victim way taken
 * from a free-running rotation (DataCache's waysAllocator turns every idle cycle: modelled as a
 * xorshift, i.e. random). Not seen: the C stack of the wasm2c code (spills), the machine and ROM
 * modules, the firmware; and ZIGGY's per-frame whole-D$ flush (cycles/vplan.c) is ZM_DT_FLUSH=1
 * (the default), so a frame's refills are what that frame reuses, not what a cache that never
 * flushed would. Output at exit: one line a geometry, refills and loads a frame over the frames
 * after ZM_DT_SKIP (default 60, the boot). tests/test_dcache_model.py pins the model. */
#ifndef ZM_DCACHE_MODEL_H
#define ZM_DCACHE_MODEL_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const char* name;
    uint32_t bytes, ways, sets;
    uint32_t* tag; /* sets * ways, line address + 1 (0 = invalid) */
    uint64_t refills;
} dt_cache;

static dt_cache dt_geo[] = {
    {"D4", 4096, 1}, {"D16w2", 16384, 2}, {"D32w2", 32768, 2}, {"D32w4", 32768, 4}, {"D64w4", 65536, 4},
};
#define DT_N (sizeof dt_geo / sizeof dt_geo[0])
static uint64_t dt_loads, dt_frames, dt_skip = 60;
static uint32_t dt_rng = 0x2545f491u, dt_on, dt_flush = 1;

static void dt_report(void) {
    uint64_t n = dt_frames > dt_skip ? dt_frames - dt_skip : 0;
    for (unsigned g = 0; g < DT_N && n; g++)
        fprintf(stderr, "DT %s refills/frame %.1f loads/frame %.1f frames %llu\n", dt_geo[g].name,
                (double)dt_geo[g].refills / n, (double)dt_loads / n, (unsigned long long)n);
}

static void dt_init(void) {
    const char* s = getenv("ZM_DT_SKIP");
    const char* f = getenv("ZM_DT_FLUSH");
    if (s) dt_skip = strtoull(s, NULL, 10);
    if (f) dt_flush = (uint32_t)atoi(f);
    for (unsigned g = 0; g < DT_N; g++) {
        dt_geo[g].sets = dt_geo[g].bytes / 32u / dt_geo[g].ways;
        dt_geo[g].tag = calloc(dt_geo[g].bytes / 32u, sizeof(uint32_t));
    }
    dt_on = 1;
    atexit(dt_report);
}

static inline uint32_t dt_next(void) {
    dt_rng ^= dt_rng << 13, dt_rng ^= dt_rng >> 17, dt_rng ^= dt_rng << 5;
    return dt_rng;
}

static inline void dt_line(uint32_t line, int counted) {
    for (unsigned g = 0; g < DT_N; g++) {
        dt_cache* c = &dt_geo[g];
        uint32_t* set = c->tag + (line & (c->sets - 1u)) * c->ways;
        unsigned w = 0;
        while (w < c->ways && set[w] != line + 1u) w++;
        if (w < c->ways) continue;
        set[c->ways == 1 ? 0 : dt_next() % c->ways] = line + 1u;
        c->refills += (uint64_t)counted;
    }
}

static inline void dt_load(uint32_t addr, uint32_t n) {
    if (!dt_on) dt_init();
    int counted = dt_frames >= dt_skip;
    dt_loads += (uint64_t)counted;
    dt_line(addr >> 5, counted);
    if (((addr + n - 1u) >> 5) != (addr >> 5)) dt_line((addr + n - 1u) >> 5, counted); /* a line-crossing load */
}

static inline void dt_copy(uint32_t src, uint32_t n) { /* memmove reads its source a word at a time */
    for (uint32_t a = src & ~3u; a < src + n; a += 4u) dt_load(a, 4u);
}

static inline void dt_frame(void) {
    if (!dt_on) dt_init();
    dt_frames++;
    if (dt_flush)
        for (unsigned g = 0; g < DT_N; g++) memset(dt_geo[g].tag, 0, dt_geo[g].bytes / 32u * sizeof(uint32_t));
}

#endif
