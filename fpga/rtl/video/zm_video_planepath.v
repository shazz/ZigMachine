// The plane path: per-plane frame latches -> line geometry -> line fetch ->
// painter. Split out of zm_video_comp only to keep each file readable; the
// pieces are documented in their own modules. The fetch buffer holds 64-bit
// beats from the 8-byte boundary below the line's first byte; the painter reads
// 32-bit words from the 4-byte boundary, so word w is beat (w + addr[2]) / 2.
`default_nettype none

module zm_video_planepath #(
    parameter integer BLEND = 0           // zm_video_comp.v BLEND: the painter's true-colour key
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          latch,
    input  wire          start,
    input  wire [1:0]    plane,            // registered; `wplane` is the latch's write slot
    input  wire [1:0]    wplane,
    input  wire [8:0]    py,
    input  wire [1023:0] regs,
    input  wire          cop_flick,
    input  wire          lb_we,            // the copper's LBASE (zm_video_copper.v -> zm_video_latch.v)
    input  wire [20:0]   lb_val,
    input  wire [8:0]    lb_row,
    output wire [7:0]    lmode,            // the plane's latched mode and stride (zm_video_copper.v)
    output wire [15:0]   lstride,
    output wire          done,
    output wire          rd_req_valid,
    input  wire          rd_req_ready,
    output wire [31:0]   rd_req_addr,
    output wire [9:0]    rd_req_len,
    input  wire          rd_rsp_valid,
    input  wire [63:0]   rd_rsp_data,
    output wire          fb_we,
    output wire [7:0]    fb_waddr,
    output wire [63:0]   fb_wdata,
    output wire [7:0]    fb_raddr,         // the fetch buffer holds 64-bit beats
    input  wire [63:0]   fb_rdata,
    output wire [7:0]    pal_raddr,
    input  wire [31:0]   pal_rdata,
    output wire          lb_we_lo, lb_we_hi,
    output wire [8:0]    lb_addr,
    output wire [31:0]   lb_data,
    output wire          paint_on,         // one clock: the painter starts (zm_video_paint.v `front`)
    output wire [8:0]    lb_front,
    output wire          overflow
);
`include "zm_video_memmap.vh"

    wire [7:0] mode, seed;
    assign lmode = mode;
    assign lstride = stride;
    wire [31:0] base;
    wire [15:0] stride, hpos, hs, seen, upd_seen;
    wire [8:0] lrow;
    wire top_open, bot_open, upd, upd_top, upd_bot;
    assign upd_seen = regs[ZM_REG_RES_FLICKER * 8 +: 16];
    zm_video_latch u_latch (
        .clk(clk), .latch(latch), .wplane(wplane), .plane(plane), .regs(regs), .upd(upd), .upd_seen(upd_seen),
        .upd_top(upd_top), .upd_bot(upd_bot), .lb_we(lb_we), .lb_val(lb_val), .lb_row(lb_row),
        .mode(mode), .base(base), .stride(stride), .hpos(hpos), .hs(hs), .seen(seen), .lrow(lrow), .seed(seed), .top_open(top_open), .bot_open(bot_open));

    wire fetch_start, fetch_done, paint_start, paint_done;
    wire [31:0] fetch_addr;
    wire [10:0] fetch_len;
    wire [9:0] ncols, dst0;
    wire single, wrap, ov, band, band_open, hit, flick, tc;
    wire [15:0] s0;
    wire [7:0] nbase;
    zm_video_plane u_plane (
        .clk(clk), .rst(rst), .start(start), .py(py), .mode(mode), .base(base), .lrow(lrow), .stride(stride),
        .hpos(hpos), .hs(hs), .seen(seen), .seed(seed), .top_open(top_open), .bot_open(bot_open),
        .res(regs[ZM_REG_RESOLUTION * 8 +: 8]), .hs_live(regs[(ZM_REG_HSCROLL + plane * 2) * 8 +: 16]),
        .flicker(regs[ZM_REG_RES_FLICKER * 8 +: 16]), .cop_flick(cop_flick), .upd(upd), .upd_top(upd_top), .upd_bot(upd_bot),
        .fetch_start(fetch_start), .fetch_addr(fetch_addr), .fetch_len(fetch_len), .fetch_done(fetch_done),
        .paint_start(paint_start), .ncols(ncols), .dst0(dst0), .single(single), .wrap(wrap), .ov(ov),
        .band(band), .band_open(band_open), .hit(hit), .flick(flick), .tc(tc), .s0(s0), .nbase(nbase),
        .paint_done(paint_done), .done(done));

    assign paint_on = paint_start;

    zm_video_fetch u_fetch (
        .clk(clk), .rst(rst), .start(fetch_start), .addr(fetch_addr), .nbytes(fetch_len),
        .done(fetch_done), .overflow(overflow), .rd_req_valid(rd_req_valid),
        .rd_req_ready(rd_req_ready), .rd_req_addr(rd_req_addr), .rd_req_len(rd_req_len),
        .rd_rsp_valid(rd_rsp_valid), .rd_rsp_data(rd_rsp_data), .buf_we(fb_we), .buf_waddr(fb_waddr),
        .buf_wdata(fb_wdata));

    // The painter's word index -> the buffer's beat, and the half, one clock later with the data.
    wire [7:0] word_raddr;
    wire [8:0] word = {1'b0, word_raddr} + {8'd0, fetch_addr[2]};
    reg half;
    always @(posedge clk) half <= word[0];
    assign fb_raddr = word[8:1];
    wire [31:0] word_rdata = half ? fb_rdata[63:32] : fb_rdata[31:0];

    zm_video_paint #(.KEY(BLEND)) u_paint (
        .clk(clk), .rst(rst), .start(paint_start), .ncols(ncols), .align(fetch_addr[1:0]),
        .single(single), .dst0(dst0), .wrap(wrap), .tc(tc), .fade(regs[(ZM_REG_TC_FADE + plane) * 8 +: 8]),
        .ofs({regs[(ZM_REG_TC_OFS_B + plane) * 8 +: 8], regs[(ZM_REG_TC_OFS_G + plane) * 8 +: 8],
              regs[(ZM_REG_TC_OFS_R + plane) * 8 +: 8]}), .key_en(regs[ZM_REG_BLEND * 8 + plane * 4 + 2]),
        .key(regs[ZM_REG_TC_KEY * 8 +: 16]), .stride(stride), .s0(s0), .ov(ov), .band(band),
        .band_open(band_open), .hit(hit), .flick(flick), .nbase(nbase), .fb_raddr(word_raddr),
        .fb_rdata(word_rdata), .pal_raddr(pal_raddr), .pal_rdata(pal_rdata), .lb_we_lo(lb_we_lo),
        .lb_we_hi(lb_we_hi), .lb_addr(lb_addr), .lb_data(lb_data), .front(lb_front), .done(paint_done));
endmodule

`default_nettype wire
