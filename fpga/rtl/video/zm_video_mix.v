// Plane mixer: what the browser shows, built from the compositor's line buffer.
//
// The browser stacks one canvas per enabled plane (site/js/sealed-loader.js);
// canvas k holds the PFB as it is after plane k's pass, and Chrome draws them
// bottom first, source-over, onto the (black) tube. In premultiplied 8-bit
// arithmetic, exactly as Skia does it (tools/video_dump/vmix.c is the oracle):
//     P = round(c * a / 255)            putImageData premultiplies
//     D = P + (D * (256 - a) >> 8)      each canvas drawn over the last
// So after a plane's pass over a line, one SWEEP folds the line buffer into the
// accumulator line: D = over(L, D), D starting from the tube on the line's
// first sweep of the frame (`first`). The compositor fills the accumulator
// from the frame buffer's picture row before the sweep, and writes it back
// after (zm_video_rowio.v); between sweeps it is the picture's row y.
//
// TUBE is black on the board and in the browser alike (Matt, 2026-10-20): the old #121010
// behind the planes showed dark grey inside black borders on HDMI (ancool).
//
// A sweep reads one pair (two pixels) a clock, 400 clocks, from pair 0 up. The
// accumulator's other ports (`ld_*` writes, `st_*` reads) belong to the row
// I/O while no sweep runs.
//
// GATE (PEREGRINE, zm_video_comp.v OVERLAP bit 0): the sweep runs behind the painter instead of
// after it, reading pair m only once m < `avail` (every pair below it is final in the line
// buffer), so a pass's paint and mix overlap. The pipeline never stalls, only the issue does:
// each stage is a plain shift, so the data stays with its valid bit. GATE 0 is KESTREL's sweep.
`default_nettype none

module zm_video_mix #(
    parameter [23:0] TUBE = 24'h000000,    // black (site/css/crt.css .container), {B, G, R}
    parameter integer GATE = 0             // 1: read pair m only once m < avail (PEREGRINE)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,              // one clock: sweep the line buffer
    input  wire        first,              // over the tube, not the accumulator
    input  wire [9:0]  avail,              // GATE: the pairs below it may be read
    output wire        busy,
    output reg         done,               // one clock: the sweep's last write landed
    output wire [8:0]  lb_raddr,
    input  wire [63:0] lb_rdata,           // the clock after lb_raddr
    // the accumulator, pair -> {pixel 2x+1 BGR, pixel 2x BGR}, for the row I/O
    input  wire        ld_we,
    input  wire [8:0]  ld_addr,
    input  wire [47:0] ld_data,
    input  wire [8:0]  st_raddr,
    output wire [47:0] st_rdata            // the clock after st_raddr
);
`include "zm_video_memmap.vh"

    localparam integer PAIRS = ZM_RASTER_WIDTH / 2;
    reg        run = 1'b0;
    reg [8:0]  m;
    reg        f_r;
    // Pipeline: 1 = L and accumulator data out of the block RAMs, 2 = the same
    // registered (a block RAM's clock-to-out plus the LUT multipliers missed the
    // 125 MHz comp clock by 1.9 ns as one stage), 3 = products, 4 = result written.
    reg        v1, v2, v3, v4;
    reg [8:0]  m1, m2, m3, m4;
    assign lb_raddr = m;
    assign busy = run || v1 || v2 || v3 || v4;

    wire       adv;                        // this clock reads pair m
    generate
        if (GATE != 0) begin : g_gate
            assign adv = run && {1'b0, m} < avail;
        end else begin : g_free
            assign adv = run;
        end
    endgenerate

    always @(posedge clk) begin
        if (rst) run <= 1'b0;
        else if (start) {run, m, f_r} <= {1'b1, 9'd0, first};
        else if (adv) begin
            m <= m + 9'd1;
            if (m == PAIRS - 1) run <= 1'b0;
        end
        {v1, m1} <= {adv && !rst, m};
        {v2, m2} <= {v1 && !rst, m1};
        {v3, m3} <= {v2 && !rst, m2};
        {v4, m4} <= {v3 && !rst, m3};
        // A gated sweep has bubbles, so its end is the last pair leaving stage 4, not a gap.
        done <= v4 && (GATE != 0 ? m4 == PAIRS - 1 : !v3) && !rst;
    end

    // The accumulator line: D between the sweeps of one line.
    wire [47:0] acc_rdata, mixed;
    zm_video_sdpram #(.AW(9), .DW(48)) u_acc (.clk(clk), .we({6{v4 || ld_we}}), .waddr(v4 ? m4 : ld_addr),
        .wdata(v4 ? mixed : ld_data), .raddr(run ? m : st_raddr), .rdata(acc_rdata));
    assign st_rdata = acc_rdata;
    reg [63:0] l_r;
    reg [47:0] dst;
    always @(posedge clk) {l_r, dst} <= {lb_rdata, f_r ? {TUBE, TUBE} : acc_rdata};

    // Six channels: 2 pixels x {R, G, B}. Stage 3 registers the products.
    genvar i;
    generate
        for (i = 0; i < 6; i = i + 1) begin : ch
            wire [7:0] a = l_r[(i / 3) * 32 + 24 +: 8];
            wire [7:0] c = l_r[(i / 3) * 32 + (i % 3) * 8 +: 8];
            wire [7:0] d = dst[i * 8 +: 8];
            // In DSPs: as LUTs, d * (256 - a) alone took the whole 8 ns clock.
            (* use_dsp = "yes" *) reg [15:0] pm;
            (* use_dsp = "yes" *) reg [16:0] ov;
            always @(posedge clk) begin
                pm <= c * a;
                ov <= d * (9'd256 - {1'b0, a});
            end
            // round(pm / 255), exact for pm <= 255 * 255
            wire [16:0] r = {1'b0, pm} + 17'd128;
            wire [16:0] p = (r + (r >> 8)) >> 8;
            reg [7:0] o;
            always @(posedge clk) o <= p[7:0] + ov[15:8];
            assign mixed[i * 8 +: 8] = o;
        end
    endgenerate
endmodule

`default_nettype wire
