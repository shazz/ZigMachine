// zm_blit_poly (Verilator) against the racer's emitter (tests/polyspan_ref over apps/zig/scenes/racer/poly.zig):
// plays a polygon script into the RTL and compares every span it emits, in order, with the oracle's trace.
// Bit-exact or it fails at the first differing span. Prints the clocks, polygons, spans and edge setups.
//
//   polyspan_tb <script> <trace>      ZM_POLY_STALL=1: s_ready low every other clock (backpressure)
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "Vzm_blit_poly.h"
#include "verilated.h"

static Vzm_blit_poly* d;
static unsigned long long clocks = 0;

static void tick() {
    d->clk = 0;
    d->eval();
    d->clk = 1;
    d->eval();
    clocks++;
}

static std::vector<std::string> lines(const char* path) {
    std::ifstream f(path);
    std::vector<std::string> v;
    for (std::string l; std::getline(f, l);)
        if (!l.empty()) v.push_back(l);
    return v;
}

int main(int argc, char** argv) {
    if (argc < 3) return fprintf(stderr, "usage: polyspan_tb <script> <trace>\n"), 2;
    Verilated::commandArgs(argc, argv);
    d = new Vzm_blit_poly;
    const bool stall = getenv("ZM_POLY_STALL") != nullptr;
    auto script = lines(argv[1]);
    auto trace = lines(argv[2]);
    size_t at = 0, polys = 0, spans = 0;
    d->rst = 1;
    tick();
    d->rst = 0;
    for (const auto& l : script) {
        std::istringstream s(l);
        std::string tag;
        int ymin, ymax, w, c, n;
        if (!(s >> tag >> ymin >> ymax >> w >> c >> n) || tag != "p") continue;
        for (int k = 0; k < n; k++) {
            int x, y;
            s >> x >> y;
            d->v_we = 1, d->v_idx = k, d->v_x = x, d->v_y = y;
            tick();
        }
        d->v_we = 0;
        d->n = n, d->y_min = ymin, d->y_max = ymax, d->w = w, d->colour = c, d->start = 1;
        tick();
        d->start = 0;
        unsigned long long guard = clocks + 2000000;
        while (d->busy || d->s_valid) {
            d->s_ready = stall ? (clocks & 1) : 1;
            d->eval();
            if (d->s_valid && d->s_ready) {
                char got[64];
                snprintf(got, sizeof got, "s %d %d %d %d", (int16_t)d->s_y, (int16_t)d->s_x0, (int16_t)d->s_x1, d->s_c);
                if (at >= trace.size() || trace[at] != got) {
                    printf("MISMATCH polygon %zu (%s): rtl '%s', model '%s'\n", polys, l.c_str(), got,
                           at < trace.size() ? trace[at].c_str() : "<end>");
                    return 1;
                }
                at++, spans++;
            }
            tick();
            if (clocks > guard) return printf("HANG polygon %zu (%s)\n", polys, l.c_str()), 1;
        }
        if (at >= trace.size() || trace[at] != "e") {
            printf("MISSING spans after polygon %zu (%s): model '%s'\n", polys, l.c_str(),
                   at < trace.size() ? trace[at].c_str() : "<end>");
            return 1;
        }
        at++, polys++;
    }
    printf("bit-exact: %zu polygons, %zu spans, %llu clocks\n", polys, spans, clocks);
    delete d;
    return 0;
}
