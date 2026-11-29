// CHISEL S2 (R85 improvement 6, phase B step 1): a convex polygon to flat spans, in hardware.
// Bit-exact with the racer's emitter (apps/zig/scenes/racer/poly.zig, Emitter.walk in fill mode), which the
// cart's CPU and the AFFINE sink share today: vertices Q4 (1/16 px); a row y covers the polygon where its
// centre y + 0.5 falls; a span is the pixels whose centre lies in [left, right). Each edge is walked from its
// upper end with ONE slope (one exact divide an edge, @divTrunc, then << 4 wrapped and clamped to +-2^26),
// so two polygons sharing an edge meet with no gap and no double row.
//
// Load the n vertices (3..9) through the v_* port, pulse start; spans come out on a valid/ready stream,
// top to bottom, one every 4 clocks between edge setups. An edge setup is the divide (34 clocks, radix 2) + 6.
// Standalone for now: phase B step 2 feeds the AFFINE walker (zm_blit_tex) from this stream.
module zm_blit_poly (
    input  wire               clk,
    input  wire               rst,
    input  wire               v_we,           // vertex v_idx = (v_x, v_y), Q4
    input  wire        [3:0]  v_idx,
    input  wire signed [15:0] v_x,
    input  wire signed [15:0] v_y,
    input  wire               start,          // n, the clip rows [y_min, y_max) and the width w are read here
    input  wire        [3:0]  n,
    input  wire signed [15:0] y_min,
    input  wire signed [15:0] y_max,
    input  wire signed [15:0] w,
    input  wire        [7:0]  colour,
    output wire               busy,
    output reg                s_valid,        // a span: row s_y, pixels [s_x0, s_x1), colour s_c
    input  wire               s_ready,
    output reg  signed [15:0] s_y,
    output reg  signed [15:0] s_x0,
    output reg  signed [15:0] s_x1,
    output reg         [7:0]  s_c
);
    localparam IDLE = 4'd0, SCAN = 4'd1, INIT = 4'd2, ROW = 4'd3, DIV = 4'd4, E1 = 4'd5, OUT = 4'd6, LOAD = 4'd7,
               E2 = 4'd8, E3 = 4'd9, S1 = 4'd10, E0 = 4'd11, S2 = 4'd12;
    reg [3:0] st = IDLE;
    assign busy = st != IDLE;

    reg signed [15:0] vx [0:15], vy [0:15];   // 9 used; 16 so an idle index never reads out of bounds
    always @(posedge clk) if (v_we) begin vx[v_idx] <= v_x; vy[v_idx] <= v_y; end

    // the first row whose centre is at or below y (Q4): (y - 8 + 15) >> 4
    function signed [15:0] first_row(input signed [15:0] y);
        first_row = ($signed({{2{y[15]}}, y}) + 18'sd7) >>> 4;
    endfunction

    reg [3:0] nv, i, top, bot, ia, ib;
    reg signed [15:0] ymn, ymx, wd, y, yc, aend, bend;
    reg [7:0] c;
    reg signed [31:0] ax, adx, bx, bdx;

    // the edge being set up: side (0 = a, walking forward; 1 = b, backward), from vertex p to vertex q
    reg side;
    reg [3:0] ip, iq;
    wire [3:0] a_next = ia + 4'd1 == nv ? 4'd0 : ia + 4'd1;
    wire [3:0] b_next = ib == 4'd0 ? nv - 4'd1 : ib - 4'd1;
    reg signed [15:0] px, py, qx, qy;   // the edge's ends, registered at LOAD (no array mux in the maths)
    wire signed [16:0] h = qy - py;
    wire signed [31:0] dxq = qx - px;
    wire signed [31:0] num = dxq <<< 12;                                        // (qx - px) << 12, an i32

    // the exact divide @divTrunc(num, h): magnitudes, radix 2, the sign at the end
    reg [31:0] dq, dr;
    reg [16:0] dd;
    reg [5:0] dn;
    reg dneg;
    wire [32:0] dtrial = {dr[30:0], dq[31]} - {16'd0, dd};

    // the slope and the edge's x at row y (poly.zig edge()), over four clocks: E0-E1 the slope, E2 the two
    // products (DSP48 registers), E3 the sum
    reg signed [31:0] q_signed;                                                 // the signed quotient (E0)
    wire signed [31:0] sh4 = q_signed <<< 4;                                    // wraps, as Zig's i32 << 4
    wire signed [31:0] clamped = sh4 > 32'sd67108864 ? 32'sd67108864 : sh4 < -32'sd67108864 ? -32'sd67108864 : sh4;
    wire signed [15:0] first = first_row(py);
    wire signed [31:0] frac = (first <<< 4) + 32'sd8 - py;
    reg signed [31:0] slope, p_base, p_step, frac_r;
    reg signed [15:0] first_r, dy;
    reg late;                                                                   // y > first: the start is stepped
    wire signed [31:0] x_at = ($signed({{16{px[15]}}, px}) <<< 12) + p_base + (late ? p_step : 32'sd0);

    // a row's span, over three clocks: S1 the rounded ends, S2 the clip to [0, w), then ROW's emit
    wire signed [31:0] l = ax < bx ? ax : bx, r = ax < bx ? bx : ax;
    reg signed [31:0] l0, r0;
    reg rowed;                                                                  // l0 / r0 are this row's
    reg signed [31:0] x0, x1;                                                   // compared at 32 bits, as the
                                                                                // emitter's i32s (a far left edge)

    always @(posedge clk) begin
        if (rst) begin
            st <= IDLE; s_valid <= 1'b0;
        end else case (st)
            IDLE: if (start) begin
                nv <= n; ymn <= y_min; ymx <= y_max; wd <= w; c <= colour;
                top <= 4'd0; bot <= 4'd0; i <= 4'd1; st <= SCAN;
            end
            SCAN: begin   // the first strict minimum and maximum of y
                if (vy[i] < vy[top]) top <= i;
                if (vy[i] > vy[bot]) bot <= i;
                i <= i + 4'd1;
                if (i + 4'd1 >= nv) st <= INIT;
            end
            INIT: begin
                y <= first_row(vy[top]) > ymn ? first_row(vy[top]) : ymn;
                aend <= first_row(vy[top]) > ymn ? first_row(vy[top]) : ymn;
                bend <= first_row(vy[top]) > ymn ? first_row(vy[top]) : ymn;
                yc <= first_row(vy[bot]) < ymx ? first_row(vy[bot]) : ymx;
                ia <= top; ib <= top; rowed <= 1'b0; st <= ROW;
            end
            ROW: begin
                if (y >= yc) st <= IDLE;
                else if (aend <= y || bend <= y) begin
                    side <= !(aend <= y);
                    ip <= aend <= y ? ia : ib;
                    iq <= aend <= y ? a_next : b_next;
                    st <= LOAD;
                end else if (!rowed) st <= S1;
                else if (x1 > x0) begin
                    s_valid <= 1'b1; s_y <= y; s_x0 <= x0[15:0]; s_x1 <= x1[15:0]; s_c <= c; st <= OUT;
                end else begin
                    ax <= ax + adx; bx <= bx + bdx; y <= y + 16'sd1; rowed <= 1'b0;
                end
            end
            S1: begin l0 <= (l + 32'sd32767) >>> 16; r0 <= (r + 32'sd32767) >>> 16; st <= S2; end
            S2: begin x0 <= l0 < 0 ? 32'sd0 : l0; x1 <= r0 > wd ? wd : r0; rowed <= 1'b1; st <= ROW; end
            OUT: if (s_ready) begin
                s_valid <= 1'b0; ax <= ax + adx; bx <= bx + bdx; y <= y + 16'sd1; rowed <= 1'b0; st <= ROW;
            end
            LOAD: begin px <= vx[ip]; py <= vy[ip]; qx <= vx[iq]; qy <= vy[iq]; dn <= 6'd0; st <= DIV; end
            DIV: begin
                if (dn == 6'd0) begin   // load: |num| / |h|
                    dq <= num[31] ? -num : num; dr <= 32'd0; dd <= h[16] ? -h : h; dneg <= num[31] ^ h[16];
                    dn <= h > 0 ? 6'd1 : 6'd33;
                end else if (dn <= 6'd32) begin
                    if (!dtrial[32]) begin dr <= dtrial[31:0]; dq <= {dq[30:0], 1'b1}; end
                    else begin dr <= {dr[30:0], dq[31]}; dq <= {dq[30:0], 1'b0}; end
                    dn <= dn + 6'd1;
                end else st <= E0;
            end
            E0: begin q_signed <= dneg ? -$signed(dq) : $signed(dq); st <= E1; end
            E1: begin slope <= clamped; first_r <= first; frac_r <= frac; dy <= y - first; st <= E2; end
            E2: begin p_base <= (slope >>> 4) * frac_r; p_step <= slope * dy; late <= y > first_r; st <= E3; end
            E3: begin   // h <= 0: a flat or upward edge, x = px << 12, no step
                if (!side) begin
                    ax <= h > 0 ? x_at : $signed({{16{px[15]}}, px}) <<< 12; adx <= h > 0 ? slope : 32'sd0;
                    aend <= first_row(qy); ia <= iq;
                end else begin
                    bx <= h > 0 ? x_at : $signed({{16{px[15]}}, px}) <<< 12; bdx <= h > 0 ? slope : 32'sd0;
                    bend <= first_row(qy); ib <= iq;
                end
                st <= ROW;
            end
            default: st <= IDLE;
        endcase
    end
endmodule
