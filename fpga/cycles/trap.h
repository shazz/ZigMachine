#ifndef ZM_TRAP_H
#define ZM_TRAP_H

#include <stdint.h>

extern uint32_t zm_misaligned[2]; /* emulated misaligned loads, stores */
extern uint32_t zm_zmx_emulated;  /* ZM-X ops run as their twin (a core without ZM-X) */

int zm_zmx_probe(void); /* 1: the core has ZM-X; 0: trap.c emulates it */
int zm_zmx2_probe(void); /* the same for ZM-X v2 (PEREGRINE) */
int zm_zmx3_probe(void); /* the same for ZM-X v3 (PEREGRINE's RGB565 ops) */

/* PEREGRINE's images (ZM_FPU=2, -march=rv32imfd): "ZM F64 1", or "ZM F64 0" and a stop when the core
 * has no D (KESTREL), before any D instruction could die in an unnamed trap. Nothing in other images. */
#if defined(__riscv_flen) && __riscv_flen == 64
void zm_f64_check(void);
#else
#define zm_f64_check() ((void)0)
#endif

void trap_install(void);
void zm_trap(uint32_t* regs);

#endif
