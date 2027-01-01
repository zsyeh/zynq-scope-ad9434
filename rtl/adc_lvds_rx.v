`timescale 1ns / 1ps
//==============================================================================
// Module: adc_lvds_rx
// Description:
//   High-speed 12-bit SDR LVDS receiver for AD9434BCPZ-500 (250 / 500 MSPS).
//   Architecture (7-Series SelectIO):
//     - DCO+/-  -> IBUFDS -> BUFIO (250/500 MHz) + BUFR /4 (62.5/125 MHz)
//     - D[11:0] -> IBUFDS -> IDELAYE2 (VAR_LOAD, per-bit 5-bit tap 0..31)
//                         -> ISERDESE2 (SDR, DATA_WIDTH=4, NETWORKING)
//     - INV_MASK parameter corrects PCB differential polarity swaps (CH1 D5)
//     - Outputs 4 parallel samples per clk_div packed into 64-bit (4 x 16-bit)
//     - Per-sample clipping/overflow detection (0x000/0xFFF or -2048/+2047)
//     - Hardware test-pattern checker (Checkerboard / PN9 / Midscale) for
//       automated IDELAYE2 eye-window calibration.
//==============================================================================

module adc_lvds_rx #(
    parameter [11:0]  INV_MASK        = 12'h000,
    parameter         IODELAY_GROUP   = "ADC_IODELAY_GRP",
    parameter integer INIT_IDELAY_TAP = 18
)(
    // Control clock domain (PS/PL AXI-Lite clock, e.g. 125 MHz)
    input  wire        ctrl_clk,
    input  wire        ctrl_rst_n,

    // Physical LVDS inputs
    input  wire        dco_p,
    input  wire        dco_n,
    input  wire [11:0] d_p,
    input  wire [11:0] d_n,

    // Dynamic IDELAYE2 tap programming (in ctrl_clk domain)
    input  wire [11:0] delay_ld,       // 1-cycle load pulse per bit
    input  wire [4:0]  delay_tap_in,   // 5-bit tap value (0..31)
    output wire [59:0] delay_tap_out,  // 12 x 5-bit current tap readback

    // Configuration (in ctrl_clk domain, quasi-static)
    input  wire        cfg_signed_fmt, // 0=offset binary (0x000..0xFFF), 1=signed 2's comp
    input  wire [1:0]  cfg_pat_mode,   // 00=off, 01=checkerboard, 10=PN9, 11=midscale
    input  wire        cfg_stat_clr,   // Pulse to clear clip_sticky & pat_err_cnt
    input  wire        cfg_serdes_rst, // Reset ISERDESE2/BUFR when switching 250/500M

    // Parallel output stream (in clk_div domain: 62.5 MHz @ 250M, 125 MHz @ 500M)
    output wire        clk_div,
    output wire        clk_div_rst_n,
    output reg  [63:0] sample_data,    // {s3[15:0], s2[15:0], s1[15:0], s0[15:0]}, s0=oldest
    output reg         sample_valid,
    output reg  [3:0]  clip_flags,     // Per-sample full-scale clipping flag

    // Status readback (synchronized into ctrl_clk domain)
    output reg         clip_sticky,
    output reg         pat_locked,
    output reg  [31:0] pat_err_cnt
);

    //--------------------------------------------------------------------------
    // 1. Source-Synchronous Clocking: IBUFDS -> BUFIO + BUFR(/4)
    //--------------------------------------------------------------------------
    wire dco_ibuf;
    wire dco_bufio;

    IBUFDS #(
        .DIFF_TERM    ("FALSE"),   // Overridden by XDC DIFF_TERM property
        .IBUF_LOW_PWR ("FALSE"),
        .IOSTANDARD   ("LVDS_25")
    ) u_ibufds_dco (
        .I  (dco_p),
        .IB (dco_n),
        .O  (dco_ibuf)
    );

    BUFIO u_bufio_dco (
        .I (dco_ibuf),
        .O (dco_bufio)
    );

    BUFR #(
        .BUFR_DIVIDE ("4"),
        .SIM_DEVICE  ("7SERIES")
    ) u_bufr_dco (
        .CE  (1'b1),
        .CLR (cfg_serdes_rst),
        .I   (dco_ibuf),
        .O   (clk_div)
    );

    // Synchronize reset into clk_div domain
    (* ASYNC_REG = "TRUE" *) reg [2:0] rst_sync_div;
    wire async_rst_n = ctrl_rst_n & (~cfg_serdes_rst);

    always @(posedge clk_div or negedge async_rst_n) begin
        if (!async_rst_n)
            rst_sync_div <= 3'b000;
        else
            rst_sync_div <= {rst_sync_div[1:0], 1'b1};
    end
    assign clk_div_rst_n = rst_sync_div[2];

    //--------------------------------------------------------------------------
    // 2. 12-Lane SelectIO Data Path: IBUFDS -> IDELAYE2 -> ISERDESE2 (1:4 SDR)
    //--------------------------------------------------------------------------
    wire [11:0] d_ibuf;
    wire [11:0] d_delayed;
    wire [11:0] raw_s0, raw_s1, raw_s2, raw_s3; // s0=oldest (Q4), s3=newest (Q1)

    genvar b;
    generate
        for (b = 0; b < 12; b = b + 1) begin : gen_lane
            wire q1, q2, q3, q4;

            IBUFDS #(
                .DIFF_TERM    ("FALSE"),
                .IBUF_LOW_PWR ("FALSE"),
                .IOSTANDARD   ("LVDS_25")
            ) u_ibufds_d (
                .I  (d_p[b]),
                .IB (d_n[b]),
                .O  (d_ibuf[b])
            );

            (* IODELAY_GROUP = IODELAY_GROUP *)
            IDELAYE2 #(
                .CINVCTRL_SEL          ("FALSE"),
                .DELAY_SRC             ("IDATAIN"),
                .HIGH_PERFORMANCE_MODE ("TRUE"),
                .IDELAY_TYPE           ("VAR_LOAD"),
                .IDELAY_VALUE          (INIT_IDELAY_TAP),
                .PIPE_SEL              ("FALSE"),
                .REFCLK_FREQUENCY      (200.0),
                .SIGNAL_PATTERN        ("DATA")
            ) u_idelay (
                .C           (ctrl_clk),
                .REGRST      (1'b0),
                .LD          (delay_ld[b]),
                .CE          (1'b0),
                .INC         (1'b0),
                .CINVCTRL    (1'b0),
                .CNTVALUEIN  (delay_tap_in),
                .IDATAIN     (d_ibuf[b]),
                .DATAIN      (1'b0),
                .LDPIPEEN    (1'b0),
                .DATAOUT     (d_delayed[b]),
                .CNTVALUEOUT (delay_tap_out[b*5 +: 5])
            );

            ISERDESE2 #(
                .DATA_RATE         ("SDR"),
                .DATA_WIDTH        (4),
                .DYN_CLKDIV_INV_EN ("FALSE"),
                .DYN_CLK_INV_EN    ("FALSE"),
                .INIT_Q1           (1'b0),
                .INIT_Q2           (1'b0),
                .INIT_Q3           (1'b0),
                .INIT_Q4           (1'b0),
                .INTERFACE_TYPE    ("NETWORKING"),
                .IOBDELAY          ("IFD"),
                .NUM_CE            (1),
                .OFB_USED          ("FALSE"),
                .SERDES_MODE       ("MASTER")
            ) u_iserdes (
                .O            (),
                .Q1           (q1),
                .Q2           (q2),
                .Q3           (q3),
                .Q4           (q4),
                .Q5           (),
                .Q6           (),
                .Q7           (),
                .Q8           (),
                .SHIFTOUT1    (),
                .SHIFTOUT2    (),
                .BITSLIP      (1'b0),
                .CE1          (1'b1),
                .CE2          (1'b1),
                .CLKDIVP      (1'b0),
                .CLK          (dco_bufio),
                .CLKB         (~dco_bufio),
                .CLKDIV       (clk_div),
                .OCLK         (1'b0),
                .DYNCLKDIVSEL (1'b0),
                .DYNCLKSEL    (1'b0),
                .D            (1'b0),
                .DDLY         (d_delayed[b]),
                .OFB          (1'b0),
                .OCLKB        (1'b0),
                .RST          (~clk_div_rst_n),
                .SHIFTIN1     (1'b0),
                .SHIFTIN2     (1'b0)
            );

            // Apply per-bit polarity inversion mask (CH1 D5 = bit 5)
            // UG471: Q4 is oldest sample, Q1 is newest sample
            assign raw_s0[b] = q4 ^ INV_MASK[b];
            assign raw_s1[b] = q3 ^ INV_MASK[b];
            assign raw_s2[b] = q2 ^ INV_MASK[b];
            assign raw_s3[b] = q1 ^ INV_MASK[b];
        end
    endgenerate

    //--------------------------------------------------------------------------
    // 3. Synchronize quasi-static config & clear pulse into clk_div domain
    //--------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg        cfg_signed_s1, cfg_signed_s2;
    (* ASYNC_REG = "TRUE" *) reg [1:0]  cfg_pat_s1, cfg_pat_s2;

    // Toggle synchronizer for cfg_stat_clr
    reg clr_tog_ctrl;
    always @(posedge ctrl_clk or negedge ctrl_rst_n) begin
        if (!ctrl_rst_n)
            clr_tog_ctrl <= 1'b0;
        else if (cfg_stat_clr)
            clr_tog_ctrl <= ~clr_tog_ctrl;
    end

    (* ASYNC_REG = "TRUE" *) reg [2:0] clr_tog_div;
    wire stat_clr_div = (clr_tog_div[2] ^ clr_tog_div[1]);

    always @(posedge clk_div or negedge clk_div_rst_n) begin
        if (!clk_div_rst_n) begin
            cfg_signed_s1 <= 1'b0;
            cfg_signed_s2 <= 1'b0;
            cfg_pat_s1    <= 2'b00;
            cfg_pat_s2    <= 2'b00;
            clr_tog_div   <= 3'b000;
        end else begin
            cfg_signed_s1 <= cfg_signed_fmt;
            cfg_signed_s2 <= cfg_signed_s1;
            cfg_pat_s1    <= cfg_pat_mode;
            cfg_pat_s2    <= cfg_pat_s1;
            clr_tog_div   <= {clr_tog_div[1:0], clr_tog_ctrl};
        end
    end

    //--------------------------------------------------------------------------
    // 4. Sample Packing (4x16-bit) + Per-Sample Clipping Detection
    //--------------------------------------------------------------------------
    function [15:0] fmt_sample;
        input [11:0] raw;
        input        is_signed;
        begin
            if (is_signed)
                fmt_sample = {{4{raw[11]}}, raw};
            else
                fmt_sample = {4'b0000, raw};
        end
    endfunction

    function is_clipped;
        input [11:0] raw;
        input        is_signed;
        begin
            if (is_signed)
                is_clipped = (raw == 12'h800) || (raw == 12'h7FF);
            else
                is_clipped = (raw == 12'h000) || (raw == 12'hFFF);
        end
    endfunction

    reg [11:0] s0_r, s1_r, s2_r, s3_r;
    reg        clip_sticky_div;

    always @(posedge clk_div or negedge clk_div_rst_n) begin
        if (!clk_div_rst_n) begin
            s0_r            <= 12'd0;
            s1_r            <= 12'd0;
            s2_r            <= 12'd0;
            s3_r            <= 12'd0;
            sample_data     <= 64'd0;
            sample_valid    <= 1'b0;
            clip_flags      <= 4'b0000;
            clip_sticky_div <= 1'b0;
        end else begin
            s0_r <= raw_s0;
            s1_r <= raw_s1;
            s2_r <= raw_s2;
            s3_r <= raw_s3;

            sample_data <= {
                fmt_sample(raw_s3, cfg_signed_s2),
                fmt_sample(raw_s2, cfg_signed_s2),
                fmt_sample(raw_s1, cfg_signed_s2),
                fmt_sample(raw_s0, cfg_signed_s2)
            };
            sample_valid <= 1'b1;

            clip_flags[0] <= is_clipped(raw_s0, cfg_signed_s2);
            clip_flags[1] <= is_clipped(raw_s1, cfg_signed_s2);
            clip_flags[2] <= is_clipped(raw_s2, cfg_signed_s2);
            clip_flags[3] <= is_clipped(raw_s3, cfg_signed_s2);

            if (stat_clr_div) begin
                clip_sticky_div <= 1'b0;
            end else if (is_clipped(raw_s0, cfg_signed_s2) ||
                         is_clipped(raw_s1, cfg_signed_s2) ||
                         is_clipped(raw_s2, cfg_signed_s2) ||
                         is_clipped(raw_s3, cfg_signed_s2)) begin
                clip_sticky_div <= 1'b1;
            end
        end
    end

    //--------------------------------------------------------------------------
    // 5. Built-In Test-Pattern Checker (Checkerboard / PN9 / Midscale)
    //    ITU-T O.150 PN9: polynomial x^9 + x^5 + 1, 12 bits per ADC sample.
    //--------------------------------------------------------------------------
    function [11:0] pn9_next_word;
        input [8:0] st;
        reg   [8:0] s;
        reg   [11:0] w;
        integer k;
        reg fb;
        begin
            s = st;
            for (k = 11; k >= 0; k = k - 1) begin
                w[k] = s[8];
                fb   = s[8] ^ s[4];
                s    = {s[7:0], fb};
            end
            pn9_next_word = w;
        end
    endfunction

    function [8:0] pn9_advance_12;
        input [8:0] st;
        reg   [8:0] s;
        integer k;
        reg fb;
        begin
            s = st;
            for (k = 0; k < 12; k = k + 1) begin
                fb = s[8] ^ s[4];
                s  = {s[7:0], fb};
            end
            pn9_advance_12 = s;
        end
    endfunction

    reg        pat_locked_div;
    reg [31:0] pat_err_div;
    reg        chk_phase;     // 0: expect AAA,555,AAA,555; 1: expect 555,AAA,555,AAA
    reg [8:0]  pn9_state;
    reg [1:0]  pat_mode_prev;

    // Precompute 4 expected PN9 words for current pn9_state
    wire [11:0] pn9_exp0 = pn9_next_word(pn9_state);
    wire [8:0]  pn9_st1  = pn9_advance_12(pn9_state);
    wire [11:0] pn9_exp1 = pn9_next_word(pn9_st1);
    wire [8:0]  pn9_st2  = pn9_advance_12(pn9_st1);
    wire [11:0] pn9_exp2 = pn9_next_word(pn9_st2);
    wire [8:0]  pn9_st3  = pn9_advance_12(pn9_st2);
    wire [11:0] pn9_exp3 = pn9_next_word(pn9_st3);
    wire [8:0]  pn9_st4  = pn9_advance_12(pn9_st3);

    // Candidate seed from s0_r[11:3] (first 9 bits of s0_r)
    wire [8:0]  seed_st0  = s0_r[11:3];
    wire [11:0] seed_exp0 = pn9_next_word(seed_st0);
    wire [8:0]  seed_st1  = pn9_advance_12(seed_st0);
    wire [11:0] seed_exp1 = pn9_next_word(seed_st1);
    wire [8:0]  seed_st2  = pn9_advance_12(seed_st1);
    wire [11:0] seed_exp2 = pn9_next_word(seed_st2);
    wire [8:0]  seed_st3  = pn9_advance_12(seed_st2);
    wire [11:0] seed_exp3 = pn9_next_word(seed_st3);
    wire [8:0]  seed_st4  = pn9_advance_12(seed_st3);

    reg [2:0] err_inc_r;

    always @(posedge clk_div or negedge clk_div_rst_n) begin
        if (!clk_div_rst_n) begin
            pat_locked_div <= 1'b0;
            pat_err_div    <= 32'd0;
            err_inc_r      <= 3'd0;
            chk_phase      <= 1'b0;
            pn9_state      <= 9'h1FF;
            pat_mode_prev  <= 2'b00;
        end else begin
            pat_mode_prev <= cfg_pat_s2;

            if (stat_clr_div || (cfg_pat_s2 != pat_mode_prev) || (cfg_pat_s2 == 2'b00)) begin
                pat_locked_div <= 1'b0;
                pat_err_div    <= 32'd0;
                err_inc_r      <= 3'd0;
                chk_phase      <= 1'b0;
                pn9_state      <= 9'h1FF;
            end else begin
                // Stage 2: accumulate registered error increment
                if (err_inc_r != 3'd0) begin
                    if (pat_err_div < 32'hFFFF_FFF0)
                        pat_err_div <= pat_err_div + {29'd0, err_inc_r};
                    else
                        pat_err_div <= 32'hFFFF_FFFF;
                end

                // Stage 1: evaluate 4-word test pattern match
                err_inc_r <= 3'd0;
                if (sample_valid) begin
                    case (cfg_pat_s2)
                        2'b01: begin // Checkerboard 0xAAA / 0x555
                            if (!pat_locked_div) begin
                                if (s0_r == 12'hAAA && s1_r == 12'h555 && s2_r == 12'hAAA && s3_r == 12'h555) begin
                                    pat_locked_div <= 1'b1;
                                    chk_phase      <= 1'b0;
                                end else if (s0_r == 12'h555 && s1_r == 12'hAAA && s2_r == 12'h555 && s3_r == 12'hAAA) begin
                                    pat_locked_div <= 1'b1;
                                    chk_phase      <= 1'b1;
                                end else begin
                                    err_inc_r <= 3'd4;
                                end
                            end else begin
                                if (!chk_phase) begin
                                    err_inc_r <= (s0_r != 12'hAAA) + (s1_r != 12'h555) + (s2_r != 12'hAAA) + (s3_r != 12'h555);
                                end else begin
                                    err_inc_r <= (s0_r != 12'h555) + (s1_r != 12'hAAA) + (s2_r != 12'h555) + (s3_r != 12'hAAA);
                                end
                            end
                        end

                        2'b10: begin // PN9
                            if (!pat_locked_div) begin
                                if ((seed_st0 != 9'd0) &&
                                    (s0_r == seed_exp0) && (s1_r == seed_exp1) &&
                                    (s2_r == seed_exp2) && (s3_r == seed_exp3)) begin
                                    pat_locked_div <= 1'b1;
                                    pn9_state      <= seed_st4;
                                end else begin
                                    err_inc_r <= 3'd4;
                                end
                            end else begin
                                err_inc_r <= (s0_r != pn9_exp0) + (s1_r != pn9_exp1) + (s2_r != pn9_exp2) + (s3_r != pn9_exp3);
                                pn9_state <= pn9_st4;
                            end
                        end

                        2'b11: begin // Midscale (0x800 offset-binary, 0x000 signed)
                            pat_locked_div <= 1'b1;
                            if (cfg_signed_s2) begin
                                err_inc_r <= (s0_r != 12'h000) + (s1_r != 12'h000) + (s2_r != 12'h000) + (s3_r != 12'h000);
                            end else begin
                                err_inc_r <= (s0_r != 12'h800) + (s1_r != 12'h800) + (s2_r != 12'h800) + (s3_r != 12'h800);
                            end
                        end

                        default: ;
                    endcase
                end
            end
        end
    end

    //--------------------------------------------------------------------------
    // 6. Synchronize status back to ctrl_clk (quasi-static / snapshot)
    //--------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg        clip_s1;
    (* ASYNC_REG = "TRUE" *) reg        lock_s1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] err_s1;

    always @(posedge ctrl_clk or negedge ctrl_rst_n) begin
        if (!ctrl_rst_n) begin
            clip_s1     <= 1'b0;
            clip_sticky <= 1'b0;
            lock_s1     <= 1'b0;
            pat_locked  <= 1'b0;
            err_s1      <= 32'd0;
            pat_err_cnt <= 32'd0;
        end else begin
            clip_s1     <= clip_sticky_div;
            clip_sticky <= clip_s1;
            lock_s1     <= pat_locked_div;
            pat_locked  <= lock_s1;
            err_s1      <= pat_err_div;
            pat_err_cnt <= err_s1;
        end
    end

endmodule
