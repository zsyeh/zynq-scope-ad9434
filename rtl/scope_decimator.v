`timescale 1ns / 1ps
//==============================================================================
// Module: scope_decimator
// Description:
//   Synchronizes CH1 (clk_div_ch1) and CH2 (clk_div_ch2) 4-sample/cycle streams
//   into the unified PL processing clock domain (clk_sys) via async FIFOs,
//   and performs programmable timebase decimation:
//     - Mode 0: Normal Decimate (point decimation)
//     - Mode 1: Boxcar Average (noise reduction)
//     - Mode 2: Peak-Detect (emits Min/Max pairs across each decimation window)
//   Also exposes undecimated synchronized streams (raw_ch1/raw_ch2) for the
//   zero-miss parallel trigger engine.
//==============================================================================

module scope_decimator #(
    parameter integer FIFO_ADDR_W = 9  // 512 x 64-bit async FIFO per channel
)(
    input  wire        clk_sys,
    input  wire        rst_sys_n,

    // CH1 input (clk_div_ch1 domain)
    input  wire        clk_div_ch1,
    input  wire        rst_div_ch1_n,
    input  wire [63:0] ch1_in_data,
    input  wire        ch1_in_valid,

    // CH2 input (clk_div_ch2 domain)
    input  wire        clk_div_ch2,
    input  wire        rst_div_ch2_n,
    input  wire [63:0] ch2_in_data,
    input  wire        ch2_in_valid,

    // Configuration (clk_sys domain)
    input  wire [1:0]  cfg_ch_en,       // bit0=CH1, bit1=CH2
    input  wire        cfg_signed_fmt,  // 0=offset binary, 1=signed 2's comp
    input  wire [16:0] cfg_decim_ratio, // 1..65536 (0 treated as 1)
    input  wire [1:0]  cfg_decim_mode,  // 0=Decimate, 1=Boxcar Avg, 2=Peak-Detect
    input  wire        cfg_stat_clr,

    // Raw synchronized full-rate stream (clk_sys domain, for trigger & stats)
    output wire [63:0] raw_ch1_data,
    output wire [63:0] raw_ch2_data,
    output wire        raw_valid,

    // Decimated output stream (clk_sys domain, 4x16-bit or 2x{max,min})
    output reg  [63:0] dec_ch1_data,
    output reg  [63:0] dec_ch2_data,
    output reg         dec_valid,

    // Async FIFO overflow status (clk_sys domain)
    output reg         ch1_fifo_ovf,
    output reg         ch2_fifo_ovf
);

    //--------------------------------------------------------------------------
    // 1. Dual-Channel Async FIFOs -> clk_sys
    //--------------------------------------------------------------------------
    wire        f1_empty, f2_empty;
    wire        f1_ovf_wr, f2_ovf_wr;
    wire [63:0] f1_dout, f2_dout;
    wire        f1_valid, f2_valid;

    wire both_ready = (cfg_ch_en == 2'b11) ? (!f1_empty && !f2_empty) :
                      (cfg_ch_en == 2'b01) ? (!f1_empty) :
                      (cfg_ch_en == 2'b10) ? (!f2_empty) : 1'b0;

    wire f1_rd_en = both_ready && cfg_ch_en[0];
    wire f2_rd_en = both_ready && cfg_ch_en[1];

    async_fifo #(
        .DATA_WIDTH (64),
        .ADDR_WIDTH (FIFO_ADDR_W)
    ) u_fifo_ch1 (
        .wr_clk      (clk_div_ch1),
        .wr_rst_n    (rst_div_ch1_n),
        .wr_en       (ch1_in_valid),
        .wr_data     (ch1_in_data),
        .wr_full     (),
        .wr_overflow (f1_ovf_wr),
        .rd_clk      (clk_sys),
        .rd_rst_n    (rst_sys_n),
        .rd_en       (f1_rd_en),
        .rd_data     (f1_dout),
        .rd_valid    (f1_valid),
        .rd_empty    (f1_empty)
    );

    async_fifo #(
        .DATA_WIDTH (64),
        .ADDR_WIDTH (FIFO_ADDR_W)
    ) u_fifo_ch2 (
        .wr_clk      (clk_div_ch2),
        .wr_rst_n    (rst_div_ch2_n),
        .wr_en       (ch2_in_valid),
        .wr_data     (ch2_in_data),
        .wr_full     (),
        .wr_overflow (f2_ovf_wr),
        .rd_clk      (clk_sys),
        .rd_rst_n    (rst_sys_n),
        .rd_en       (f2_rd_en),
        .rd_data     (f2_dout),
        .rd_valid    (f2_valid),
        .rd_empty    (f2_empty)
    );

    // Sync overflow flags to clk_sys
    (* ASYNC_REG = "TRUE" *) reg f1_ovf_s1, f1_ovf_s2;
    (* ASYNC_REG = "TRUE" *) reg f2_ovf_s1, f2_ovf_s2;

    always @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
            f1_ovf_s1    <= 1'b0; f1_ovf_s2 <= 1'b0;
            f2_ovf_s1    <= 1'b0; f2_ovf_s2 <= 1'b0;
            ch1_fifo_ovf <= 1'b0;
            ch2_fifo_ovf <= 1'b0;
        end else begin
            f1_ovf_s1 <= f1_ovf_wr; f1_ovf_s2 <= f1_ovf_s1;
            f2_ovf_s1 <= f2_ovf_wr; f2_ovf_s2 <= f2_ovf_s1;
            if (cfg_stat_clr) begin
                ch1_fifo_ovf <= 1'b0;
                ch2_fifo_ovf <= 1'b0;
            end else begin
                if (f1_ovf_s2) ch1_fifo_ovf <= 1'b1;
                if (f2_ovf_s2) ch2_fifo_ovf <= 1'b1;
            end
        end
    end

    // Drive raw buses directly from BRAM DOA_REG outputs (avoids high-fanout cfg_ch_en mux)
    assign raw_ch1_data = f1_dout;
    assign raw_ch2_data = f2_dout;
    assign raw_valid    = (cfg_ch_en == 2'b11) ? (f1_valid && f2_valid) :
                          (cfg_ch_en == 2'b01) ? f1_valid :
                          (cfg_ch_en == 2'b10) ? f2_valid : 1'b0;

    //--------------------------------------------------------------------------
    // 2. Helper comparison functions (support offset-binary or signed 16-bit)
    //--------------------------------------------------------------------------
    function [15:0] min16;
        input [15:0] a;
        input [15:0] b;
        input        is_signed;
        begin
            if (is_signed)
                min16 = ($signed(a) < $signed(b)) ? a : b;
            else
                min16 = (a < b) ? a : b;
        end
    endfunction

    function [15:0] max16;
        input [15:0] a;
        input [15:0] b;
        input        is_signed;
        begin
            if (is_signed)
                max16 = ($signed(a) > $signed(b)) ? a : b;
            else
                max16 = (a > b) ? a : b;
        end
    endfunction

    // Unpack 4 samples per channel
    wire [15:0] c1_s0 = raw_ch1_data[15:0];
    wire [15:0] c1_s1 = raw_ch1_data[31:16];
    wire [15:0] c1_s2 = raw_ch1_data[47:32];
    wire [15:0] c1_s3 = raw_ch1_data[63:48];

    wire [15:0] c2_s0 = raw_ch2_data[15:0];
    wire [15:0] c2_s1 = raw_ch2_data[31:16];
    wire [15:0] c2_s2 = raw_ch2_data[47:32];
    wire [15:0] c2_s3 = raw_ch2_data[63:48];

    // Stage-1 registered 2-sample pairs (1 comparator level -> fast on -1 speed grade)
    reg        st1_valid;
    reg [63:0] st1_c1_raw, st1_c2_raw;
    reg [15:0] st1_c1_avg, st1_c2_avg;
    reg [15:0] st1_c1_min01, st1_c1_max01, st1_c1_min23, st1_c1_max23;
    reg [15:0] st1_c2_min01, st1_c2_max01, st1_c2_min23, st1_c2_max23;
    reg [15:0] st1_c1_avg01, st1_c1_avg23, st1_c2_avg01, st1_c2_avg23;

    // Stage-2 registered 4-sample beat min/max (breaks 2-level comparator tree)
    reg        st2_valid;
    reg [63:0] st2_c1_raw, st2_c2_raw;
    reg [15:0] st2_c1_min, st2_c1_max, st2_c1_avg;
    reg [15:0] st2_c2_min, st2_c2_max, st2_c2_avg;
    reg [15:0] st2_c1_min01, st2_c1_max01, st2_c1_min23, st2_c1_max23;
    reg [15:0] st2_c2_min01, st2_c2_max01, st2_c2_min23, st2_c2_max23;
    reg [15:0] st2_c1_avg01, st2_c1_avg23, st2_c2_avg01, st2_c2_avg23;

    wire [15:0] c1_min01 = min16(c1_s0, c1_s1, cfg_signed_fmt);
    wire [15:0] c1_max01 = max16(c1_s0, c1_s1, cfg_signed_fmt);
    wire [15:0] c1_min23 = min16(c1_s2, c1_s3, cfg_signed_fmt);
    wire [15:0] c1_max23 = max16(c1_s2, c1_s3, cfg_signed_fmt);

    wire [15:0] c2_min01 = min16(c2_s0, c2_s1, cfg_signed_fmt);
    wire [15:0] c2_max01 = max16(c2_s0, c2_s1, cfg_signed_fmt);
    wire [15:0] c2_min23 = min16(c2_s2, c2_s3, cfg_signed_fmt);
    wire [15:0] c2_max23 = max16(c2_s2, c2_s3, cfg_signed_fmt);

    // Sums for boxcar average
    wire signed [17:0] c1_sum4_s = $signed({{2{c1_s0[15]}}, c1_s0}) + $signed({{2{c1_s1[15]}}, c1_s1}) +
                                   $signed({{2{c1_s2[15]}}, c1_s2}) + $signed({{2{c1_s3[15]}}, c1_s3});
    wire        [17:0] c1_sum4_u = {2'b00, c1_s0} + {2'b00, c1_s1} + {2'b00, c1_s2} + {2'b00, c1_s3};

    wire signed [17:0] c2_sum4_s = $signed({{2{c2_s0[15]}}, c2_s0}) + $signed({{2{c2_s1[15]}}, c2_s1}) +
                                   $signed({{2{c2_s2[15]}}, c2_s2}) + $signed({{2{c2_s3[15]}}, c2_s3});
    wire        [17:0] c2_sum4_u = {2'b00, c2_s0} + {2'b00, c2_s1} + {2'b00, c2_s2} + {2'b00, c2_s3};

    wire signed [16:0] c1_sum01_s = $signed({c1_s0[15], c1_s0}) + $signed({c1_s1[15], c1_s1});
    wire signed [16:0] c1_sum23_s = $signed({c1_s2[15], c1_s2}) + $signed({c1_s3[15], c1_s3});
    wire        [16:0] c1_sum01_u = {1'b0, c1_s0} + {1'b0, c1_s1};
    wire        [16:0] c1_sum23_u = {1'b0, c1_s2} + {1'b0, c1_s3};

    wire signed [16:0] c2_sum01_s = $signed({c2_s0[15], c2_s0}) + $signed({c2_s1[15], c2_s1});
    wire signed [16:0] c2_sum23_s = $signed({c2_s2[15], c2_s2}) + $signed({c2_s3[15], c2_s3});
    wire        [16:0] c2_sum01_u = {1'b0, c2_s0} + {1'b0, c2_s1};
    wire        [16:0] c2_sum23_u = {1'b0, c2_s2} + {1'b0, c2_s3};

    always @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
            st1_valid    <= 1'b0;
            st1_c1_raw   <= 64'd0;
            st1_c2_raw   <= 64'd0;
            st1_c1_avg   <= 16'd0; st1_c2_avg <= 16'd0;
            st1_c1_min01 <= 16'd0; st1_c1_max01 <= 16'd0;
            st1_c1_min23 <= 16'd0; st1_c1_max23 <= 16'd0;
            st1_c2_min01 <= 16'd0; st1_c2_max01 <= 16'd0;
            st1_c2_min23 <= 16'd0; st1_c2_max23 <= 16'd0;
            st1_c1_avg01 <= 16'd0; st1_c1_avg23 <= 16'd0;
            st1_c2_avg01 <= 16'd0; st1_c2_avg23 <= 16'd0;

            st2_valid    <= 1'b0;
            st2_c1_raw   <= 64'd0;
            st2_c2_raw   <= 64'd0;
            st2_c1_min   <= 16'd0; st2_c1_max <= 16'd0; st2_c1_avg <= 16'd0;
            st2_c2_min   <= 16'd0; st2_c2_max <= 16'd0; st2_c2_avg <= 16'd0;
            st2_c1_min01 <= 16'd0; st2_c1_max01 <= 16'd0;
            st2_c1_min23 <= 16'd0; st2_c1_max23 <= 16'd0;
            st2_c2_min01 <= 16'd0; st2_c2_max01 <= 16'd0;
            st2_c2_min23 <= 16'd0; st2_c2_max23 <= 16'd0;
            st2_c1_avg01 <= 16'd0; st2_c1_avg23 <= 16'd0;
            st2_c2_avg01 <= 16'd0; st2_c2_avg23 <= 16'd0;
        end else begin
            // Stage 1
            st1_valid    <= raw_valid;
            st1_c1_raw   <= raw_ch1_data;
            st1_c2_raw   <= raw_ch2_data;
            st1_c1_min01 <= c1_min01; st1_c1_max01 <= c1_max01;
            st1_c1_min23 <= c1_min23; st1_c1_max23 <= c1_max23;
            st1_c2_min01 <= c2_min01; st1_c2_max01 <= c2_max01;
            st1_c2_min23 <= c2_min23; st1_c2_max23 <= c2_max23;
            st1_c1_avg   <= cfg_signed_fmt ? c1_sum4_s[17:2] : c1_sum4_u[17:2];
            st1_c2_avg   <= cfg_signed_fmt ? c2_sum4_s[17:2] : c2_sum4_u[17:2];
            st1_c1_avg01 <= cfg_signed_fmt ? c1_sum01_s[16:1] : c1_sum01_u[16:1];
            st1_c1_avg23 <= cfg_signed_fmt ? c1_sum23_s[16:1] : c1_sum23_u[16:1];
            st1_c2_avg01 <= cfg_signed_fmt ? c2_sum01_s[16:1] : c2_sum01_u[16:1];
            st1_c2_avg23 <= cfg_signed_fmt ? c2_sum23_s[16:1] : c2_sum23_u[16:1];

            // Stage 2 (1-level reduction from Stage 1 pairs)
            st2_valid    <= st1_valid;
            st2_c1_raw   <= st1_c1_raw;
            st2_c2_raw   <= st1_c2_raw;
            st2_c1_min01 <= st1_c1_min01; st2_c1_max01 <= st1_c1_max01;
            st2_c1_min23 <= st1_c1_min23; st2_c1_max23 <= st1_c1_max23;
            st2_c2_min01 <= st1_c2_min01; st2_c2_max01 <= st1_c2_max01;
            st2_c2_min23 <= st1_c2_min23; st2_c2_max23 <= st1_c2_max23;
            st2_c1_avg01 <= st1_c1_avg01; st2_c1_avg23 <= st1_c1_avg23;
            st2_c2_avg01 <= st1_c2_avg01; st2_c2_avg23 <= st1_c2_avg23;
            st2_c1_avg   <= st1_c1_avg;
            st2_c2_avg   <= st1_c2_avg;
            st2_c1_min   <= min16(st1_c1_min01, st1_c1_min23, cfg_signed_fmt);
            st2_c1_max   <= max16(st1_c1_max01, st1_c1_max23, cfg_signed_fmt);
            st2_c2_min   <= min16(st1_c2_min01, st1_c2_min23, cfg_signed_fmt);
            st2_c2_max   <= max16(st1_c2_max01, st1_c2_max23, cfg_signed_fmt);
        end
    end

    //--------------------------------------------------------------------------
    // 3. Stage-2 Decimation / Boxcar / Peak-Detect Engine
    //--------------------------------------------------------------------------
    wire [16:0] eff_ratio  = (cfg_decim_ratio == 17'd0) ? 17'd1 : cfg_decim_ratio;

    reg [14:0] beat_cnt;
    reg [1:0]  pack_idx;     // 0..3 for normal/avg, 0..1 for peak-detect pairs
    reg        half_phase;   // for 2x decimation

    reg [15:0] win_c1_min, win_c1_max;
    reg [15:0] win_c2_min, win_c2_max;
    reg [31:0] acc_c1, acc_c2;

    reg [63:0] pack_c1, pack_c2;
    reg [16:0] ratio_prev;
    reg [1:0]  mode_prev;

    // Pre-registered quasi-static decimation parameters (eliminates high-fanout
    // priority encoder + barrel-shift path on -1 speed grade)
    reg [14:0] beat_limit_r;
    reg [3:0]  avg_shift_r;
    reg        ratio_is_1_r;
    reg        ratio_is_2_r;
    reg        cfg_changed_r;

    // Shift amount for boxcar average when beat_limit+1 is power-of-2
    function [3:0] clog2_beats;
        input [14:0] bl;
        begin
            if      (bl[14]) clog2_beats = 4'd14;
            else if (bl[13]) clog2_beats = 4'd13;
            else if (bl[12]) clog2_beats = 4'd12;
            else if (bl[11]) clog2_beats = 4'd11;
            else if (bl[10]) clog2_beats = 4'd10;
            else if (bl[9])  clog2_beats = 4'd9;
            else if (bl[8])  clog2_beats = 4'd8;
            else if (bl[7])  clog2_beats = 4'd7;
            else if (bl[6])  clog2_beats = 4'd6;
            else if (bl[5])  clog2_beats = 4'd5;
            else if (bl[4])  clog2_beats = 4'd4;
            else if (bl[3])  clog2_beats = 4'd3;
            else if (bl[2])  clog2_beats = 4'd2;
            else if (bl[1])  clog2_beats = 4'd1;
            else             clog2_beats = 4'd0;
        end
    endfunction

    wire [14:0] beat_limit_w = (eff_ratio <= 17'd4) ? 15'd0 : (eff_ratio[16:2] - 15'd1);

    always @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
            ratio_prev    <= 17'd1;
            mode_prev     <= 2'd0;
            beat_limit_r  <= 15'd0;
            avg_shift_r   <= 4'd0;
            ratio_is_1_r  <= 1'b1;
            ratio_is_2_r  <= 1'b0;
            cfg_changed_r <= 1'b0;
        end else begin
            ratio_prev    <= eff_ratio;
            mode_prev     <= cfg_decim_mode;
            beat_limit_r  <= beat_limit_w;
            avg_shift_r   <= clog2_beats(beat_limit_w + 15'd1);
            ratio_is_1_r  <= (eff_ratio <= 17'd1);
            ratio_is_2_r  <= (eff_ratio == 17'd2);
            cfg_changed_r <= (eff_ratio != ratio_prev) || (cfg_decim_mode != mode_prev);
        end
    end

    wire [15:0] next_c1_min = (beat_cnt == 15'd0) ? st2_c1_min : min16(win_c1_min, st2_c1_min, cfg_signed_fmt);
    wire [15:0] next_c1_max = (beat_cnt == 15'd0) ? st2_c1_max : max16(win_c1_max, st2_c1_max, cfg_signed_fmt);
    wire [15:0] next_c2_min = (beat_cnt == 15'd0) ? st2_c2_min : min16(win_c2_min, st2_c2_min, cfg_signed_fmt);
    wire [15:0] next_c2_max = (beat_cnt == 15'd0) ? st2_c2_max : max16(win_c2_max, st2_c2_max, cfg_signed_fmt);

    wire [31:0] ext_c1_avg = cfg_signed_fmt ? {{16{st2_c1_avg[15]}}, st2_c1_avg} : {16'd0, st2_c1_avg};
    wire [31:0] ext_c2_avg = cfg_signed_fmt ? {{16{st2_c2_avg[15]}}, st2_c2_avg} : {16'd0, st2_c2_avg};
    wire [31:0] next_acc_c1 = (beat_cnt == 15'd0) ? ext_c1_avg : (acc_c1 + ext_c1_avg);
    wire [31:0] next_acc_c2 = (beat_cnt == 15'd0) ? ext_c2_avg : (acc_c2 + ext_c2_avg);

    wire [15:0] boxcar_c1 = cfg_signed_fmt ? ($signed(next_acc_c1) >>> avg_shift_r) : (next_acc_c1 >> avg_shift_r);
    wire [15:0] boxcar_c2 = cfg_signed_fmt ? ($signed(next_acc_c2) >>> avg_shift_r) : (next_acc_c2 >> avg_shift_r);

    always @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
            dec_ch1_data <= 64'd0;
            dec_ch2_data <= 64'd0;
            dec_valid    <= 1'b0;
            beat_cnt     <= 15'd0;
            pack_idx     <= 2'd0;
            half_phase   <= 1'b0;
            win_c1_min   <= 16'd0; win_c1_max <= 16'd0;
            win_c2_min   <= 16'd0; win_c2_max <= 16'd0;
            acc_c1       <= 32'd0; acc_c2     <= 32'd0;
            pack_c1      <= 64'd0; pack_c2    <= 64'd0;
        end else begin
            dec_valid  <= 1'b0;

            if (cfg_changed_r) begin
                beat_cnt   <= 15'd0;
                pack_idx   <= 2'd0;
                half_phase <= 1'b0;
            end else if (st2_valid) begin
                if (ratio_is_1_r) begin
                    // 1x Full-rate bypass
                    dec_ch1_data <= st2_c1_raw;
                    dec_ch2_data <= st2_c2_raw;
                    dec_valid    <= 1'b1;
                end else if (ratio_is_2_r) begin
                    // 2x Decimation
                    if (cfg_decim_mode == 2'd2) begin
                        // Peak-Detect 2x: emit {max23, min23, max01, min01} every beat
                        dec_ch1_data <= {st2_c1_max23, st2_c1_min23, st2_c1_max01, st2_c1_min01};
                        dec_ch2_data <= {st2_c2_max23, st2_c2_min23, st2_c2_max01, st2_c2_min01};
                        dec_valid    <= 1'b1;
                    end else begin
                        // Normal (s0, s2) or Boxcar (avg01, avg23): 2 samples/beat -> pack 2 beats
                        if (!half_phase) begin
                            pack_c1[31:0] <= (cfg_decim_mode == 2'd1) ?
                                             {st2_c1_avg23, st2_c1_avg01} :
                                             {st2_c1_raw[47:32], st2_c1_raw[15:0]};
                            pack_c2[31:0] <= (cfg_decim_mode == 2'd1) ?
                                             {st2_c2_avg23, st2_c2_avg01} :
                                             {st2_c2_raw[47:32], st2_c2_raw[15:0]};
                            half_phase <= 1'b1;
                        end else begin
                            dec_ch1_data <= (cfg_decim_mode == 2'd1) ?
                                            {st2_c1_avg23, st2_c1_avg01, pack_c1[31:0]} :
                                            {st2_c1_raw[47:32], st2_c1_raw[15:0], pack_c1[31:0]};
                            dec_ch2_data <= (cfg_decim_mode == 2'd1) ?
                                            {st2_c2_avg23, st2_c2_avg01, pack_c2[31:0]} :
                                            {st2_c2_raw[47:32], st2_c2_raw[15:0], pack_c2[31:0]};
                            dec_valid  <= 1'b1;
                            half_phase <= 1'b0;
                        end
                    end
                end else begin
                    // >= 4x Decimation (beat_limit_r >= 0)
                    win_c1_min <= next_c1_min;
                    win_c1_max <= next_c1_max;
                    win_c2_min <= next_c2_min;
                    win_c2_max <= next_c2_max;
                    acc_c1     <= next_acc_c1;
                    acc_c2     <= next_acc_c2;

                    if (beat_cnt == beat_limit_r) begin
                        beat_cnt <= 15'd0;
                        if (cfg_decim_mode == 2'd2) begin
                            // Peak-Detect: pack 2 {max, min} pairs per 64-bit word
                            if (pack_idx[0] == 1'b0) begin
                                pack_c1[31:0] <= {next_c1_max, next_c1_min};
                                pack_c2[31:0] <= {next_c2_max, next_c2_min};
                                pack_idx      <= 2'd1;
                            end else begin
                                dec_ch1_data <= {next_c1_max, next_c1_min, pack_c1[31:0]};
                                dec_ch2_data <= {next_c2_max, next_c2_min, pack_c2[31:0]};
                                dec_valid    <= 1'b1;
                                pack_idx     <= 2'd0;
                            end
                        end else begin
                            // Normal (s0) or Boxcar Average: pack 4 samples per 64-bit word
                            case (pack_idx)
                                2'd0: begin
                                    pack_c1[15:0]  <= (cfg_decim_mode == 2'd1) ? boxcar_c1 : st2_c1_raw[15:0];
                                    pack_c2[15:0]  <= (cfg_decim_mode == 2'd1) ? boxcar_c2 : st2_c2_raw[15:0];
                                    pack_idx       <= 2'd1;
                                end
                                2'd1: begin
                                    pack_c1[31:16] <= (cfg_decim_mode == 2'd1) ? boxcar_c1 : st2_c1_raw[15:0];
                                    pack_c2[31:16] <= (cfg_decim_mode == 2'd1) ? boxcar_c2 : st2_c2_raw[15:0];
                                    pack_idx       <= 2'd2;
                                end
                                2'd2: begin
                                    pack_c1[47:32] <= (cfg_decim_mode == 2'd1) ? boxcar_c1 : st2_c1_raw[15:0];
                                    pack_c2[47:32] <= (cfg_decim_mode == 2'd1) ? boxcar_c2 : st2_c2_raw[15:0];
                                    pack_idx       <= 2'd3;
                                end
                                2'd3: begin
                                    dec_ch1_data   <= {(cfg_decim_mode == 2'd1) ? boxcar_c1 : st2_c1_raw[15:0], pack_c1[47:0]};
                                    dec_ch2_data   <= {(cfg_decim_mode == 2'd1) ? boxcar_c2 : st2_c2_raw[15:0], pack_c2[47:0]};
                                    dec_valid      <= 1'b1;
                                    pack_idx       <= 2'd0;
                                end
                            endcase
                        end
                    end else begin
                        beat_cnt <= beat_cnt + 15'd1;
                    end
                end
            end
        end
    end

endmodule
