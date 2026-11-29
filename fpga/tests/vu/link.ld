/* tests/vu/: the VU's program in its program window (tests/tb/vu_tb.cpp: 4 MiB at 0x40000000), the stack at its top,
   behind the D$: the scratchpad (0x9E000000) measured no faster for the stack (PEREGRINE_VU.md section 6), so the SoC's
   VU has none. */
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
