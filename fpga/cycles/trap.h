#ifndef ZM_TRAP_H
#define ZM_TRAP_H

#include <stdint.h>

extern uint32_t zm_misaligned[2]; /* emulated misaligned loads, stores */
extern uint32_t zm_zmx_emulated;  /* ZM-X ops run as their twin (a core without ZM-X) */

int zm_zmx_probe(void); /* 1: the core has ZM-X; 0: trap.c emulates it */
int zm_zmx2_probe(void); /* the same for ZM-X v2 (PEREGRINE) */

void trap_install(void);
void zm_trap(uint32_t* regs);

#endif
