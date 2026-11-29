/* tests/vu/: the VU bench in the testbench's 4 MiB of RAM (tests/tb/dcache_tb.cpp), the stack at its top. */
OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS
{
    .text 0x40000000 : { *(.text.start) *(.text*) }
    .rodata : { *(.rodata*) *(.srodata*) }
    .vu_track : ALIGN(16) { *(.data.vu_track) }
    .data : { *(.data*) *(.sdata*) }
    .bss (NOLOAD) : ALIGN(16) { __bss_start = .; *(.sbss*) *(.bss*) *(COMMON); . = ALIGN(4); __bss_end = .; }
    /DISCARD/ : { *(.riscv.attributes) *(.comment) *(.eh_frame*) }
    __stack_top = 0x40400000;
}
