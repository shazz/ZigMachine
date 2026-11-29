/* tests/vu/: the VU's program in its program window (0x40000000: tests/tb/vu_tb.cpp, soc/zm_vu.py), the stack right
   after .bss, behind the D$ (the scratchpad measured no faster: PEREGRINE_VU.md section 6). __vu_end is the window's
   footprint: the cart's memory the program takes (PSIZE). 16 KiB of stack: the job's high-water mark is 4,060 bytes. */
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
    __stack_top = ALIGN(__bss_end + 0x4000, 16);
    __vu_end = __stack_top;
}
