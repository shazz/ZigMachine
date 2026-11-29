/* tests/vu/: the VU bench's start (tests/test_vu_bench.py): a stack at the top of the testbench's RAM,
 * .bss cleared, main(), its result to the testbench's exit register. No trap handler: a trap hangs and
 * the testbench's timeout ends the run. */
    .section .text.start
    .globl _start
_start:
    la sp, __stack_top
    la t0, __bss_start
    la t1, __bss_end
1:  bgeu t0, t1, 2f
    sw zero, 0(t0)
    addi t0, t0, 4
    j 1b
2:  call main
    li t0, 0xf0000000
    sw a0, 0(t0)
3:  j 3b
