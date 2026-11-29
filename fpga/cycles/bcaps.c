#include "bcaps.h"
#include "bcaps_word.h"
#include "vboard.h" /* zmv_status, zmv_reg, ZMV_BIT */
#include "zm_memmap.h"

/* FRESCO's blend modes (HW 1.22.0, rtl/video/zm_video_regs.v BLEND): a compositor built with them answers
 * register word 0 (RESOLUTION, NB_PLANES, BLEND) on its read-back, one without answers 0. Store a pattern
 * in BLEND, wait until the store has reached the compositor (the drain rule), read it back, restore. */
#define BLEND_PATTERN 0x5A5Au
static int blend_probe(struct w2c_env* e) {
    volatile uint16_t* blend = (volatile uint16_t*)(e->memory.data + ZM_HW_VIDEO_BASE + ZM_REG_BLEND);
    uint16_t was = *blend;
    *blend = BLEND_PATTERN;
    for (uint32_t i = 0; i < 100000u && !(zmv_status() & ZMV_BIT(DRAINED)); i++) {
    }
    int has = (zmv_reg(0) >> 16) == BLEND_PATTERN;
    *blend = was;
    return has;
}

void bcaps_boot(struct w2c_env* e) {
    uint32_t hw = blend_probe(e) ? BCAPS_HW_BLEND : 0u;
    w2c_machine_hwSetCaps(&e->machine, bcaps_declare(w2c_machine_hwCaps(&e->machine), hw));
}
