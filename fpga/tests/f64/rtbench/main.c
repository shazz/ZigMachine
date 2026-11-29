/* tests/f64/rtbench: REPORT, for Q16.16, f32 and f64, the cycles of N samples and their rays. */
#include <stdint.h>
#define DEV ((volatile uint32_t*)0xf0000000u)
#define N 256u
volatile uint32_t zmx_traps;
uint32_t rt_run(uint32_t mode, uint32_t n);
int main(void) {
    uint32_t fs = 1u << 13;
    __asm__ volatile("csrs mstatus, %0" ::"r"(fs));
    for (uint32_t m = 0; m < 3; m++) {
        uint32_t t = DEV[1], rays = rt_run(m, N);
        DEV[2] = DEV[1] - t;
        DEV[2] = rays;
    }
    return 0;
}
