// The machine's mix (machine/audio/engine.zig + ym.zig), on the units of
// zm_audio_pcm (2^-23 of full scale):
//   bus = Paula channels + YM; clamped to [-1, 1]; 16-bit = floor(bus x 32768),
//   +1.0 saturating to 32767.
// The YM term is ym.zig's `mix x 0.33` with jt49's DAC in place of ym.zig's
// table: each channel at most 0.33 of full scale, positive only (as on the ST
// and in the machine, a DC offset). With jt49's sum over the sample period
// `ym_sum` (0..765 a YM clock) and its YM clock count `ym_cnt`:
//   ym = ym_sum / ym_cnt x 0.33 / 255 = (ym_sum x K[ym_cnt]) >> 8,
//   K[c] = round(0.33 x 2^31 / (255 c)), tabled for c = 40..47 (48 kHz takes 41
// or 42 YM clocks a sample, 44.1 kHz 45 or 46); any other count mixes no YM
// and pulses `bad_cnt`.
// The POKEY term is machine/audio/pokey.zig's renderAdd: the mean of its mix
// (0..60) over the sample, / 60, so four channels at volume 15 are full scale,
// positive only, on both sides. With zm_audio_pokey's `pk_sum` and `pk_cnt`:
//   pokey = pk_sum / pk_cnt / 60 = (pk_sum x KP[pk_cnt]) >> 8,
//   KP[c] = round(2^31 / (60 c)), tabled for c = 38..43 (44.1 kHz takes 40 or 41
// machine cycles a sample on either clock); any other count mixes no POKEY.
// Two clocks from `start` to `valid`, one multiplier. PIPE = 1 (PEREGRINE's 111.1 MHz sys clock): the bus
// sums are registered before the clamp, three clocks, the same samples (pcm_l/pcm_r are read at the same clock).
`default_nettype none

module zm_audio_mix #(
    parameter PIPE = 0
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    input  wire signed [27:0] pcm_l,
    input  wire signed [27:0] pcm_r,
    input  wire [15:0]        ym_sum,
    input  wire [6:0]         ym_cnt,
    input  wire [11:0]        pk_sum,
    input  wire [5:0]         pk_cnt,
    output reg                valid = 1'b0,
    output reg  [15:0]        out_l = 16'd0,
    output reg  [15:0]        out_r = 16'd0,
    output reg                bad_cnt = 1'b0
);
    reg [16:0] k;
    always @(*) begin
        case (ym_cnt)
            7'd40: k = 17'd69477;  7'd41: k = 17'd67783;  7'd42: k = 17'd66169;  7'd43: k = 17'd64630;
            7'd44: k = 17'd63161;  7'd45: k = 17'd61758;  7'd46: k = 17'd60415;  7'd47: k = 17'd59130;
            default: k = 17'd0;
        endcase
    end

    reg [19:0] kp;
    always @(*) begin
        case (pk_cnt)
            6'd38: kp = 20'd941879;  6'd39: kp = 20'd917728;  6'd40: kp = 20'd894785;
            6'd41: kp = 20'd872961;  6'd42: kp = 20'd852176;  6'd43: kp = 20'd832358;
            default: kp = 20'd0;
        endcase
    end

    // The 2^-23 bus, clamped, to 16 bits: an arithmetic shift is the floor.
    function [15:0] to16(input signed [28:0] bus);
        reg signed [28:0] c;
        begin
            c = (bus > 29'sd8388608) ? 29'sd8388608 : (bus < -29'sd8388608) ? -29'sd8388608 : bus;
            to16 = (c == 29'sd8388608) ? 16'h7FFF : c[23:8];
        end
    endfunction

    reg  [32:0] ym_p = 33'd0;
    reg  [31:0] pk_p = 32'd0;
    wire signed [28:0] pk = $signed({5'd0, pk_p[31:8]});
    reg         stage = 1'b0, stage2 = 1'b0;
    reg  signed [28:0] sum_l = 29'sd0, sum_r = 29'sd0;   // PIPE: the bus, a clock before its clamp
    wire signed [28:0] ym = $signed({4'd0, ym_p[32:8]});
    always @(posedge clk) begin
        if (rst) begin
            {valid, stage, stage2, bad_cnt} <= 0;
        end else begin
            stage <= start;
            bad_cnt <= start && k == 17'd0 && ym_cnt != 7'd0;
            stage2 <= stage;
            valid <= PIPE ? stage2 : stage;
            if (start) begin
                ym_p <= ym_sum * k;
                pk_p <= pk_sum * kp;
            end
            if (stage) begin
                sum_l <= pcm_l + ym + pk;
                sum_r <= pcm_r + ym + pk;
            end
            if (PIPE ? stage2 : stage) begin
                out_l <= PIPE ? to16(sum_l) : to16(pcm_l + ym + pk);
                out_r <= PIPE ? to16(sum_r) : to16(pcm_r + ym + pk);
            end
        end
    end
endmodule

`default_nettype wire
