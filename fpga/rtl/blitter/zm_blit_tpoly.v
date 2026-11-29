// POLY's front (HW 1.21.0, PEREGRINE's CHISEL S2: R85): the polygon list's words, from zm_blit_tfetch's FIFO
// (10 a record: n | colour << 8, then the 9 vertices x | y << 16), into zm_blit_poly, whose spans go on to the
// texture walker (zm_blit_tex) as AFFINE spans of the texel (colour, 0). A record whose n is not 3..9 draws
// nothing (machine/blitter_poly.zig Rec.read). The rows are the clip's [cy0, cy1) and the pixels end at cx1
// (the walker clips the left edge, as for AFFINE). One polygon at a time: its vertices load while the
// generator is idle, so the next record's words wait in the FIFO until this polygon's last span left.
`default_nettype none

module zm_blit_tpoly (
    input  wire               clk,
    input  wire               rst,
    input  wire               go,
    input  wire [15:0]        npoly,
    input  wire signed [17:0] cy0, cy1, cx1,
    input  wire               q_valid,
    input  wire [31:0]        q_word,
    output wire               q_pop,
    output wire               sp_valid,      // a span: row sp_y, pixels [sp_x0, sp_x1), colour sp_c
    input  wire               sp_ready,
    output wire signed [15:0] sp_y, sp_x0, sp_x1,
    output wire [7:0]         sp_c,
    output wire               fin            // every record done (until the next go)
);
    localparam [2:0] IDLE = 0, HDR = 1, VTX = 2, GO = 3, WAIT = 4, RUN = 5, NEXT = 6, FIN = 7;
    reg [2:0] st;
    reg [15:0] left;
    reg [3:0] n, k;
    reg [7:0] c;
    wire g_busy;
    assign q_pop = (st == HDR || st == VTX) && q_valid;
    assign fin = st == FIN;
    zm_blit_poly g (.clk(clk), .rst(rst), .v_we(st == VTX && q_valid), .v_idx(k), .v_x(q_word[15:0]),
        .v_y(q_word[31:16]), .start(st == GO && n >= 4'd3 && n <= 4'd9), .n(n), .y_min(cy0[15:0]),
        .y_max(cy1[15:0]), .w(cx1[15:0]), .colour(c), .busy(g_busy), .s_valid(sp_valid), .s_ready(sp_ready),
        .s_y(sp_y), .s_x0(sp_x0), .s_x1(sp_x1), .s_c(sp_c));

    always @(posedge clk) begin
        if (rst) st <= IDLE;
        else case (st)
            IDLE: if (go) begin left <= npoly; st <= npoly == 16'd0 ? FIN : HDR; end
            HDR: if (q_valid) begin
                n <= q_word[7:0] > 8'd15 ? 4'd0 : q_word[3:0]; c <= q_word[15:8]; k <= 4'd0; st <= VTX;
            end
            VTX: if (q_valid) begin k <= k + 4'd1; if (k == 4'd8) st <= GO; end
            GO: st <= n >= 4'd3 && n <= 4'd9 ? WAIT : NEXT;
            WAIT: st <= RUN;                          // the generator's busy rises a clock after its start
            RUN: if (!g_busy && !sp_valid) st <= NEXT;
            NEXT: begin left <= left - 16'd1; st <= left == 16'd1 ? FIN : HDR; end
            default: if (go) begin left <= npoly; st <= npoly == 16'd0 ? FIN : HDR; end   // FIN: until the next op
        endcase
    end
endmodule
