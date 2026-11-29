/* tests/test_bcaps.py: what this image flavour's firmware declares (cycles/bcaps_word.h) from a machine
 * that says every unit: REPORT the word. */
#include "bcaps_word.h"

volatile uint32_t zmx_traps; /* tests/zmx/start.S's trap counter */

int main(void) {
    *(volatile uint32_t*)0xf0000008u = bcaps_declare(0xffu);
    return 0;
}
