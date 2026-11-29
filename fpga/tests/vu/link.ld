/* tests/vu/: the VU bench in the VU's program window (tests/tb/vu_tb.cpp: 4 MiB at 0x40000000), the stack at the top of
   its 16 KiB scratchpad (0x9E000000, the tightly coupled port: no bus, no cache), as the SoC's VU runs it. */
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
    __stack_top = 0x9E004000;
}
