/* The data bus a 64-bit D$ shows the SoC (vexgen ZmDBus64.scala, tests/test_f64.py): the same 32-bit
 * Wishbone as a 32-bit D$, beat for beat, so the posted-store bridge, the prefetch refill, the video snoop
 * and the IO fence (soc/zm_board_mem.py) see nothing new. Built without D it runs on any cart core (the
 * reference shape), with BUS_D (-march=rv32imfd) it also checks fld/fsd.
 *
 * REPORT lines: one per check, its measured value; exit = the number of failed checks. */
#include <stdint.h>

#define DEV ((volatile uint32_t*)0xf0000000u)
enum { EXIT, CYCLES, REP, WRITES = 8, READS, BEATS, DEV24 = 6, DEV28 = 7, DEV24_READS = 11, DEV28_READS };

volatile uint32_t zmx_traps; /* tests/zmx/start.S's trap counter */
static volatile uint32_t lines[16 * 8] __attribute__((aligned(32)));
static volatile uint64_t cell __attribute__((aligned(8)));
static uint32_t failed;

static void expect(uint32_t got, uint32_t want) {
    DEV[REP] = got;
    failed += got != want;
}

/* d(reads, beats) of touching 16 fresh lines, less what reading the counters costs. */
static void refills(void) {
    uint32_t r0 = DEV[READS], b0 = DEV[BEATS], r1 = DEV[READS], b1 = DEV[BEATS], sink = 0;
    for (int i = 0; i < 16; i++) sink += lines[i * 8 + (i & 7)];
    uint32_t r2 = DEV[READS], b2 = DEV[BEATS];
    expect((r2 - r1) - (r1 - r0), 16);     /* one access a line */
    expect((b2 - b1) - (b1 - b0), 16 * 8); /* each an 8-beat burst */
    DEV[REP] = sink;
}

static void io_words(void) {
    uint32_t a0 = DEV[DEV24_READS], b0 = DEV[DEV28_READS], sink = 0;
    for (int i = 0; i < 10; i++) sink += DEV[DEV28];
    sink += DEV[DEV24] + DEV[DEV24] + DEV[DEV24];
    expect(DEV[DEV24_READS] - a0, 3); /* the neighbour of +28 in its 64-bit word: never touched */
    expect(DEV[DEV28_READS] - b0, 10);
    DEV[REP] = sink;
}

static void stores(void) {
    uint32_t w0 = DEV[WRITES];
    lines[0] = 1;
    *(volatile uint16_t*)&lines[1] = 2;
    *((volatile uint8_t*)&lines[2] + 3) = 3;
    expect(DEV[WRITES] - w0, 3); /* a word, a half, a byte: one beat each */
    expect(lines[0] + lines[1] + (lines[2] >> 24), 6);
}

#ifdef BUS_D
static void doubles(void) {
    double d;
    uint32_t w0 = DEV[WRITES];
    __asm__ volatile("fcvt.d.w %0, %1\n\tfsd %0, 0(%2)" : "=&f"(d) : "r"(-3), "r"(&cell) : "memory");
    expect(DEV[WRITES] - w0, 2); /* fsd: two beats, low word first */
    expect((uint32_t)(cell >> 32), 0xc0080000u);
    ((volatile uint32_t*)&cell)[1] = 0x40080000u; /* the high word alone: -3.0 becomes 3.0 */
    __asm__ volatile("fld %0, 0(%1)" : "=f"(d) : "r"(&cell) : "memory");
    int32_t back;
    __asm__ volatile("fcvt.w.d %0, %1, rtz" : "=r"(back) : "f"(d));
    expect((uint32_t)back, 3);
    DEV[DEV24] = 0x11111111u, DEV[DEV28] = 0x22222222u;
    uint32_t a0 = DEV[DEV24_READS], b0 = DEV[DEV28_READS];
    __asm__ volatile("fld %0, 24(%1)\n\tfsd %0, 0(%2)" : "=&f"(d) : "r"(DEV), "r"(&cell) : "memory");
    expect(DEV[DEV24_READS] - a0 + DEV[DEV28_READS] - b0, 2); /* an IO fld: each word once */
    expect((uint32_t)cell ^ (uint32_t)(cell >> 32), 0x33333333u);
    uint32_t t0 = zmx_traps;
    __asm__ volatile("fld %0, 4(%1)" : "=f"(d) : "r"(&cell) : "memory"); /* 4 mod 8: must trap */
    expect(zmx_traps - t0, 1);
}
#endif

int main(void) {
    refills();
    io_words();
    stores();
#ifdef BUS_D
    doubles();
#endif
    return (int)failed;
}
