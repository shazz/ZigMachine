// Verilator harness for PEREGRINE's VU core (docs/hardware/studies/PEREGRINE_VU.md, tests/test_vu_bench.py): the
// VU netlist (vexgen `vu ... tcm`) on the VU's own map, the memories it has in the SoC:
//   [0, 16 MiB)          the cart's memory at the cart's offsets (cached), loaded from the optional image file
//   0x40000000, 4 MiB    the VU's program image (the ELF; cached, behind the I$)
//   0x9E000000, 16 KiB   the scratchpad on the tightly coupled port (ZmTcm.scala: no bus, no cache)
//   0xf0000000           the device of tests/tb/dcache_tb.cpp: +0 exit, +4 cycles, +8 REPORT, +24 the job's address,
//                        +28 the runs of the job (the warm figure: the last of them), +32 1: bin by band (R103)
//   0x9F000000           VU_REGS as the SoC's VU sees them (soc/zm_vu_regs.py), for apps/zig/racer_vu_serve.zig: JOB = the
//                        job's address, HEAD = the runs, FREE = DONE (each list freed at once), CYCLES; the run ends when
//                        DONE reaches the runs
// Usage: vu_tb <elf> [store wait [read wait [cart image [job address [dump [runs [bands]]]]]]]: a data-bus write is held `store wait` extra cycles (2 =
// the board's posted stores, 18 = a blocking DDR write), the first beat of a read `read wait` (32: a ~48-cycle miss).
// `dump`: the cart's memory is written there at the end (the whole-frame test compares it with the cart's own).
// Prints REPORT lines, "TCM <bytes>" (the scratchpad's high-water mark from its top: the stack's depth), then "EXIT <code> CYCLES <n>"; exits with the program's code (2 on a timeout).
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <vector>

#include "VVexRiscv.h"
#include "verilated.h"

namespace {

constexpr uint32_t kCart = 0, kCartSize = 16u << 20, kProg = 0x40000000, kProgSize = 4u << 20;
constexpr uint32_t kTcm = 0x9E000000, kTcmSize = 16u << 10, kDev = 0xf0000000, kRegs = 0x9F000000;
const uint64_t kTimeout = std::getenv("ZM_TB_CYCLES") ? std::strtoull(std::getenv("ZM_TB_CYCLES"), nullptr, 0) : 4000000;

std::vector<uint8_t> cart(kCartSize), prog(kProgSize), tcm(kTcmSize);
uint64_t cycle = 0;
uint32_t store_wait = 0, read_wait = 0, job = 0, runs = 1, bands = 0, done = 0;
// ZM_TB_BEAT=<n> (env): n more cycles on EVERY bus beat, I and D (soc/zm_vu.py VuMap's registered stage is 1)
const uint32_t kBeat = std::getenv("ZM_TB_BEAT") ? (uint32_t)std::strtoul(std::getenv("ZM_TB_BEAT"), nullptr, 0) : 0;
int exit_code = -1;

uint8_t* at(uint32_t a) {
    if (a - kCart < kCartSize) return &cart[a - kCart];
    if (a - kProg < kProgSize) return &prog[a - kProg];
    return nullptr;
}

bool load(const char* path, bool elf) {
    std::ifstream f(path, std::ios::binary);
    std::vector<uint8_t> e((std::istreambuf_iterator<char>(f)), {});
    if (!elf) return e.size() <= kCartSize && (std::memcpy(cart.data(), e.data(), e.size()), true);
    if (e.size() < 52 || std::memcmp(e.data(), "\x7f" "ELF", 4) != 0) return false;
    uint32_t phoff, phnum = 0;
    std::memcpy(&phoff, &e[28], 4);
    std::memcpy(&phnum, &e[44], 2);
    for (uint32_t i = 0; i < phnum; i++) {
        const uint8_t* ph = &e[phoff + 32 * i];
        uint32_t type, off, paddr, filesz;
        std::memcpy(&type, ph, 4), std::memcpy(&off, ph + 4, 4);
        std::memcpy(&paddr, ph + 12, 4), std::memcpy(&filesz, ph + 16, 4);
        if (type != 1) continue;  // PT_LOAD
        for (uint32_t b = 0; b < filesz; b++)
            if (uint8_t* p = at(paddr + b)) *p = e[off + b];
    }
    return true;
}

uint32_t read(uint32_t a) {
    if (a == kDev + 4) return (uint32_t)cycle;
    if (a == kDev + 24) return job;
    if (a == kDev + 28) return runs;
    if (a == kDev + 32) return bands;
    if (a == kRegs + 4 * 4) return job;     // JOB
    if (a == kRegs + 4 * 5) return runs;    // HEAD
    if (a == kRegs + 4 * 7) return done;    // FREE: every list drawn at once
    if (a == kRegs + 4 * 8) return (uint32_t)cycle;
    uint32_t v = 0;
    if (uint8_t* p = at(a)) std::memcpy(&v, p, 4);
    return v;
}

void write(uint32_t a, uint32_t v, unsigned sel) {
    if (a == kDev) exit_code = (int)v;
    if (a == kDev + 8) std::printf("REPORT %u\n", v);
    if (a == kRegs + 4 * 6 && (done = v) >= runs) exit_code = 0;  // DONE
    uint8_t* p = at(a);
    for (int b = 0; p && b < 4; b++)
        if (sel >> b & 1) p[b] = (uint8_t)(v >> (8 * b));
}

struct Bus {
    bool ack = false, busy = false;
    uint32_t miso = 0, held = 0, beat = 0;
};

template <typename Cyc, typename Stb, typename We, typename Adr, typename Sel, typename Mosi>
void port(Bus& p, uint32_t wait, Cyc cyc, Stb stb, We we, Adr adr, Sel sel, Mosi mosi) {
    if (p.ack) {
        p.ack = false;
        return;
    }
    if (!cyc) p.busy = false;
    if (!(cyc && stb)) return;
    if (p.beat++ < kBeat) return;  // both buses: the I-bus goes through the map too
    if (we && p.held++ < wait) return;
    if (!we && !p.busy && p.held++ < read_wait) return;
    p.held = 0, p.beat = 0;
    p.busy = true;
    uint32_t a = (uint32_t)adr << 2;
    if (we) write(a, mosi, sel);
    else p.miso = read(a);
    p.ack = true;
}

// The scratchpad: a synchronous RAM (the address in EXECUTE, the word in MEMORY), aliased in its 16 KiB.
uint32_t tcm_port(VVexRiscv& cpu, uint32_t last) {
    if (!cpu.dTcm_enable) return last;
    uint32_t o = (cpu.dTcm_address & (kTcmSize - 1)) & ~3u;
    if (cpu.dTcm_write_enable) {
        for (int b = 0; b < 4; b++)
            if (cpu.dTcm_write_mask >> b & 1) tcm[o + b] = (uint8_t)(cpu.dTcm_write_data >> (8 * b));
        return last;
    }
    uint32_t v;
    std::memcpy(&v, &tcm[o], 4);
    return v;
}

}  // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 2 || !load(argv[1], true)) return std::printf("usage: vu_tb <elf> [store wait [read wait [cart]]]\n"), 3;
    store_wait = argc > 2 ? (uint32_t)std::strtoul(argv[2], nullptr, 0) : 0;
    read_wait = argc > 3 ? (uint32_t)std::strtoul(argv[3], nullptr, 0) : 0;
    if (argc > 4 && !load(argv[4], false)) return std::printf("vu_tb: cannot load %s\n", argv[4]), 3;
    job = argc > 5 ? (uint32_t)std::strtoul(argv[5], nullptr, 0) : 0;
    runs = argc > 7 ? (uint32_t)std::strtoul(argv[7], nullptr, 0) : 1;
    bands = argc > 8 ? (uint32_t)std::strtoul(argv[8], nullptr, 0) : 0;
    VVexRiscv cpu;
    cpu.externalResetVector = kProg;
    cpu.timerInterrupt = cpu.softwareInterrupt = cpu.externalInterruptArray = 0;
    Bus ib, db;
    uint32_t tcm_q = 0;
    for (; cycle < kTimeout && exit_code < 0; cycle++) {
        cpu.reset = cycle < 16;
        cpu.iBusWishbone_ACK = ib.ack, cpu.iBusWishbone_DAT_MISO = ib.miso, cpu.iBusWishbone_ERR = 0;
        cpu.dBusWishbone_ACK = db.ack, cpu.dBusWishbone_DAT_MISO = db.miso, cpu.dBusWishbone_ERR = 0;
        cpu.dTcm_read_data = tcm_q;
        cpu.clk = 0;
        cpu.eval();
        port(ib, 0, cpu.iBusWishbone_CYC, cpu.iBusWishbone_STB, cpu.iBusWishbone_WE, cpu.iBusWishbone_ADR,
             cpu.iBusWishbone_SEL, cpu.iBusWishbone_DAT_MOSI);
        port(db, store_wait, cpu.dBusWishbone_CYC, cpu.dBusWishbone_STB, cpu.dBusWishbone_WE, cpu.dBusWishbone_ADR,
             cpu.dBusWishbone_SEL, cpu.dBusWishbone_DAT_MOSI);
        tcm_q = tcm_port(cpu, tcm_q);
        cpu.clk = 1;
        cpu.eval();
    }
    uint32_t low = 0;
    while (low < kTcmSize && tcm[low] == 0) low++;
    std::printf("TCM %u\n", kTcmSize - low);
    std::printf("EXIT %d CYCLES %llu\n", exit_code, (unsigned long long)cycle);
    if (argc > 6 && argv[6][0]) std::ofstream(argv[6], std::ios::binary).write((const char*)cart.data(), (std::streamsize)cart.size());
    return exit_code < 0 ? 2 : exit_code;
}
