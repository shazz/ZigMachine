/* The capability word on the board (docs/hardware/ABI_RULES.md §5): bcaps_word.h's declaration, set in the
 * machine after host_boot_machine and bdesk_boot (hwSetCaps also sets the desk bit: it is passed back as
 * bdesk_boot left it) and before the cart boots. */
#ifndef ZM_BCAPS_H
#define ZM_BCAPS_H
#include "host.h"

void bcaps_boot(struct w2c_env* e);

#endif
