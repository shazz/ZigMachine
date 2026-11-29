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
//
// BLEND (PEREGRINE, HW 1.22.0, machine/video_blend.zig is the spec): the sweep's layer may be mixed by
// another rule than source-over, `mode` (ALPHA 0, ADD 1, SUB 2, MUL 3), on the pairs of its span (the
// whole row if `full`, else the window's pairs 40..359; none unless `drawn`), ALPHA elsewhere. Per
// channel, with P = round(c a / 255) as above: ADD min(255, d + P), SUB max(0, d - P),
// MUL d (256 - a + P) >> 8. MUL's multiplier needs P, so the BLEND pipeline is two stages longer:
// 3 = c a, 4 = P registered, 5 = d times (256 - a) or (256 - a + P), 6 = the result written.
// BLEND 0 is KESTREL's 4-stage mixer, whose logic it leaves as it was.
`default_nettype none

module zm_video_mix #(
    parameter [23:0] TUBE = 24'h000000,    // black (site/css/crt.css .container), {B, G, R}
    parameter integer GATE = 0,            // 1: read pair m only once m < avail (PEREGRINE)
    parameter integer BLEND = 0            // 1: the blend modes (PEREGRINE)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,              // one clock: sweep the line buffer
    input  wire        first,              // over the tube, not the accumulator
    input  wire [9:0]  avail,              // GATE: the pairs below it may be read
    input  wire [1:0]  mode,               // BLEND: the sweep's rule on its span (held through the sweep)
    input  wire        drawn,              // ... the layer's plane drew this line
    input  wire        full,               // ... over the whole row, not the window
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
    wire       vb5, vb6;                   // BLEND's two more stages (0 without)
    wire [8:0] mb6;
    wire [47:0] mixed_b;
    assign busy = run || v1 || v2 || v3 || v4 || vb5 || vb6;
    // The stage that writes the accumulator, and the one before it (a free sweep ends on its gap).
    wire       vw = BLEND != 0 ? vb6 : v4, vw1 = BLEND != 0 ? vb5 : v3;
    wire [8:0] mw = BLEND != 0 ? mb6 : m4;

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
        done <= vw && (GATE != 0 ? mw == PAIRS - 1 : !vw1) && !rst;
    end

    // The accumulator line: D between the sweeps of one line.
    wire [47:0] acc_rdata, mixed;
    wire [47:0] mixed_w = BLEND != 0 ? mixed_b : mixed;
    zm_video_sdpram #(.AW(9), .DW(48)) u_acc (.clk(clk), .we({6{vw || ld_we}}), .waddr(vw ? mw : ld_addr),
        .wdata(vw ? mixed_w : ld_data), .raddr(run ? m : st_raddr), .rdata(acc_rdata));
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

    // --- BLEND: the six-stage pipeline (machine/video_blend.zig channel) ---
    generate
        if (BLEND != 0) begin : g_blend
            localparam integer WX0 = ZM_RASTER_BORDER_X / 2, WX1 = WX0 + ZM_RASTER_VIS_WIDTH / 2;
            // The pair's rule, decided at issue and carried with it: the span is the window's pairs or the row.
            wire       inspan = drawn && (full || (m >= WX0 && m < WX1));
            reg [1:0]  md1, md2, md3, md4, md5;
            reg        r5, r6;
            reg [8:0]  n5, n6;
            always @(posedge clk) begin
                {md1, md2, md3, md4, md5} <= {inspan ? mode : 2'd0, md1, md2, md3, md4};
                {r5, n5} <= {v4 && !rst, m4};
                {r6, n6} <= {r5 && !rst, n5};
            end
            assign {vb5, vb6, mb6} = {r5, r6, n6};
            for (i = 0; i < 6; i = i + 1) begin : bch
                wire [7:0] a = l_r[32 * (i / 3) + 24 +: 8];
                wire [7:0] c = l_r[32 * (i / 3) + 8 * (i % 3) +: 8];
                wire [7:0] d = dst[i * 8 +: 8];
                (* use_dsp = "yes" *) reg [15:0] pm;
                reg [7:0] a3, d3, a4, d4, p4, d5, p5;
                always @(posedge clk) begin
                    pm <= c * a;
                    {a3, d3} <= {a, d};
                end
                wire [16:0] r = pm + 17'd128;
                wire [16:0] p = (r + (r >> 8)) >> 8;      // round(pm / 255)
                always @(posedge clk) {a4, d4, p4} <= {a3, d3, p[7:0]};
                // d times (256 - a), or (256 - a + P) for MUL: at most 256, so the product is 16 bits + 1.
                wire [8:0] k = 9'd256 - {1'b0, a4} + (md4 == 2'd3 ? {1'b0, p4} : 9'd0);
                (* use_dsp = "yes" *) reg [16:0] ov;
                always @(posedge clk) begin
                    ov <= d4 * k;
                    {d5, p5} <= {d4, p4};
                end
                wire [8:0] add = {1'b0, d5} + {1'b0, p5};
                wire [8:0] sub = {1'b0, d5} - {1'b0, p5};
                reg [7:0] o;
                always @(posedge clk) case (md5)
                    2'd0: o <= p5 + ov[15:8];
                    2'd1: o <= add[8] ? 8'd255 : add[7:0];
                    2'd2: o <= sub[8] ? 8'd0 : sub[7:0];
                    default: o <= ov[15:8];
                endcase
                assign mixed_b[i * 8 +: 8] = o;
            end
        end else begin : g_alpha
            assign {vb5, vb6, mb6} = 11'd0;
            assign mixed_b = 48'd0;
        end
    endgenerate
endmodule

`default_nettype wire
