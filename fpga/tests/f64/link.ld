/* tests/f64/: tests/dcache/link.ld with the stack at the top of the testbench's 4 MiB (the vectors are ~1.6 MB). */
OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS
{
    .text 0x40000000 : { *(.text.start) *(.text*) }
    .rodata : { *(.rodata*) *(.srodata*) }
    .data : { *(.data*) *(.sdata*) *(.sbss*) *(.bss*) *(COMMON) }
    /DISCARD/ : { *(.riscv.attributes) *(.comment) }
    __stack_top = 0x40400000;
}
