/* The board firmware's report to the ARM (bboard.c): the glass's cart state
 * codes (fpga/glass/src/map.zig CART_*, gen/glass_map.py) and the heartbeat. */
#ifndef ZM_BBOARD_H
#define ZM_BBOARD_H

#include <stdint.h>

enum { ZM_CART_RESET = 0, ZM_CART_BOOTING = 1, ZM_CART_RUNNING = 2, ZM_CART_TRAPPED = 3, ZM_CART_ARG_SHIFT = 8 };

void board_state(uint32_t state);
void board_beat(uint32_t frames);
/* The sys clock (bclock.h): measured against the VBL on the board, before the first board_micros();
 * a no-op where the build names ZM_SYS_MHZ (the sim). Traps on no VBL or an off-grid clock. */
void board_clock_boot(void);
/* The measured sys clock in MHz x 10 (1111 at 111.1 MHz) for KOS's POST banner (rom/kos/banner.zig),
 * 0 where nothing is measured (a build naming ZM_SYS_MHZ: the sim), so its POST equals the browser's. */
uint32_t board_mhz10(void);

#endif
