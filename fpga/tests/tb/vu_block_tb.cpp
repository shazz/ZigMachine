// Verilator driver for the VU block (tests/test_vu_block.py, tests/vu/block_top.py): the real core, its map, fence,
// registers and posted bridge, the HP2 share and the DDR model, with this file as ZIGGY on VU_WINDOW. The DDR model is
// loaded from zm_ddr.init (the run directory: the snapshot's cart memory at 0, the VU's program at PROG).
// Usage: vu_block_tb <prog> <psize> <lin> <job> [runs]: PROG/PSIZE/LIN set, CTRL.RUN, then `runs` kicks of JOB, each
// polled until DONE moves (FREE written with DONE at once: every list drawn). Prints "DONE <k> CYCLES <n>" per job,
// "FAULT <word>" if the VU faulted, then writes the DDR model to vu_ddr.out and exits 0 (2: a timeout, 3: a fault).
#include <cstdint>
#include <cstdio>
#include <cstdlib>

#include "Vvu_block.h"
#include "verilated.h"

namespace {

constexpr uint32_t kWindow = 0x95000000u;  // soc/zm_vu.py VU_WINDOW
enum : uint32_t { CTRL, PROG, PSIZE, LIN, JOB, HEAD, DONE, FREE, CYCLES, FAULT, ID };
const uint64_t kTimeout = std::getenv("ZM_TB_CYCLES") ? std::strtoull(std::getenv("ZM_TB_CYCLES"), nullptr, 0) : 50000000;

Vvu_block* top;
uint64_t cycle = 0;

void tick() {
    top->sys_clk = 0;
    top->eval();
    top->sys_clk = 1;
    top->eval();
    cycle++;
}

uint32_t access(uint32_t word, bool we, uint32_t v = 0) {
    top->adr = (kWindow >> 2) + word, top->we = we, top->dat_w = v, top->sel = 0xF, top->cti = 0, top->bte = 0;
    top->cyc = top->stb = 1;
    do tick();
    while (!top->ack && cycle < kTimeout);
    uint32_t r = top->dat_r;
    top->cyc = top->stb = 0;
    tick();
    return r;
}

}  // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 5) return std::printf("usage: vu_block_tb <prog> <psize> <lin> <job> [runs]\n"), 3;
    top = new Vvu_block;
    top->err = 0, top->dump = 0, top->sys_rst = 1;
    for (int i = 0; i < 16; i++) tick();
    top->sys_rst = 0;
    access(PROG, true, std::strtoul(argv[1], nullptr, 0));
    access(PSIZE, true, std::strtoul(argv[2], nullptr, 0));
    access(LIN, true, std::strtoul(argv[3], nullptr, 0));
    uint32_t job = std::strtoul(argv[4], nullptr, 0), runs = argc > 5 ? std::strtoul(argv[5], nullptr, 0) : 1;
    access(CTRL, true, 1);
    int code = 0;
    for (uint32_t k = 1; k <= runs && !code; k++) {
        uint64_t t0 = cycle;
        access(JOB, true, job);
        while (access(DONE, false) < k && cycle < kTimeout) {
            uint32_t f = access(FAULT, false);
            if (f >> 31) {
                std::printf("FAULT %#x\n", f);
                code = 3;
                break;
            }
        }
        if (!code && cycle >= kTimeout) code = 2;
        if (!code) std::printf("DONE %u CYCLES %llu\n", k, (unsigned long long)(cycle - t0));
        access(FREE, true, k);
    }
    top->dump = 1;
    tick();
    top->dump = 0;
    tick();
    std::printf("EXIT %d CYCLES %llu\n", code, (unsigned long long)cycle);
    delete top;
    return code;
}
