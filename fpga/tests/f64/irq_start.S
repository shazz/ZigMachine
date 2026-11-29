/* tests/f64/ with interrupts (tests/test_f64.py, dcache_tb's ZM_TB_IRQ): tests/zmx/start.S, plus a timer
 * interrupt taken every few dozen cycles anywhere in the program, an FP command in flight included. The
 * handler touches no FP register and no fflags: it clears the interrupt, counts it and returns to the
 * interrupted instruction. A synchronous trap is counted and skipped, as start.S does. */
    .section .text.start
    .globl _start
_start:
    la sp, __stack_top
    la t0, irq_trap
    csrw mtvec, t0
    li t0, 1 << 13 /* mstatus.FS = Initial */
    csrs mstatus, t0
    li t0, 1 << 7 /* mie.MTIE */
    csrs mie, t0
    csrsi mstatus, 8 /* mstatus.MIE */
    call main
    csrci mstatus, 8
    li t0, 0xf0000000
    sw a0, 0(t0)
1:  j 1b

    .align 4
irq_trap:
    csrw mscratch, t0
    addi sp, sp, -16
    sw t1, 0(sp)
    csrr t0, mcause
    bltz t0, 2f
    csrr t0, mepc /* a trap: skip the instruction, count it */
    addi t0, t0, 4
    csrw mepc, t0
    la t0, zmx_traps
    j 3f
2:  li t0, 0xf0000000 /* the interrupt: clear it, count it */
    sw zero, 52(t0)
    la t0, f64_irqs
3:  lw t1, 0(t0)
    addi t1, t1, 1
    sw t1, 0(t0)
    lw t1, 0(sp)
    addi sp, sp, 16
    csrr t0, mscratch
    mret
