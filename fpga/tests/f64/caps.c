/* tests/test_bcaps.py: what this image flavour's firmware declares (cycles/bcaps_word.h) from a machine
 * that says every unit: REPORT the word on a compositor without blend modes, then on one with them. */
#include "bcaps_word.h"

volatile uint32_t zmx_traps; /* tests/zmx/start.S's trap counter */

int main(void) {
    *(volatile uint32_t*)0xf0000008u = bcaps_declare(0x5ffu, 0);
    *(volatile uint32_t*)0xf0000008u = bcaps_declare(0x5ffu, BCAPS_HW_BLEND);
    return 0;
}
