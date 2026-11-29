#include "bcaps.h"

#include <stdio.h>

#include "bcaps_word.h"
#include "vboard.h" /* zmv_status, zmv_reg, ZMV_BIT */
#include "zm_memmap.h"

/* FRESCO's blend modes (HW 1.22.0, rtl/video/zm_video_regs.v BLEND): a compositor built with them answers
 * register word 0 (RESOLUTION, NB_PLANES, BLEND) on its read-back, one without answers 0. Store a pattern
 * in BLEND and read word 0 back until it shows (the snoop delivers the store a few cycles later; DRAINED is
 * not trusted on its own), at most PROBE_READS times (~4 ms on a compositor that never answers), restore. */
#define BLEND_PATTERN 0x5A5Au
#define PROBE_READS 20000u
static int blend_probe(struct w2c_env* e) {
    volatile uint16_t* blend = (volatile uint16_t*)(e->memory.data + ZM_HW_VIDEO_BASE + ZM_REG_BLEND);
    uint16_t was = *blend;
    *blend = BLEND_PATTERN;
    int has = 0;
    for (uint32_t i = 0; i < PROBE_READS && !has; i++) has = (zmv_reg(0) >> 16) == BLEND_PATTERN;
    *blend = was;
    return has;
}

void bcaps_boot(struct w2c_env* e) {
    int blend = blend_probe(e);
    printf("ZM BLEND %d\n", blend); /* beside ZM ZMX2 / ZMX3: a false 0 would clear fresco_blend silently */
    w2c_machine_hwSetCaps(&e->machine, bcaps_declare(w2c_machine_hwCaps(&e->machine), blend ? BCAPS_HW_BLEND : 0u));
}
