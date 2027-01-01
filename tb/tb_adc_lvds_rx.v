`timescale 1ns / 1ps
//==============================================================================
// Testbench: tb_adc_lvds_rx
// Runs in Vivado xsim with real 7-Series unisims_ver primitives:
//   - 500 MHz DCO (2.0 ns period) + 200 MHz IDELAYCTRL refclk + 125 MHz ctrl_clk
//   - Simulates CH1 PCB polarity inversion on ADCI_D5 (bit 5 P/N swapped)
//   - Verifies IDELAYE2 tap loading, 1:4 ISERDESE2 deserialization,
//     INV_MASK polarity restoration, Checkerboard & PN9 zero-error lock,
//     and full-scale clipping detection.
//==============================================================================

module tb_adc_lvds_rx;

    reg ctrl_clk    = 1'b0;
    reg refclk_200m = 1'b0;
    reg dco_clk     = 1'b0;

    always #4.0  ctrl_clk    = ~ctrl_clk;    // 125 MHz
    always #2.5  refclk_200m = ~refclk_200m; // 200 MHz
    always #1.0  dco_clk     = ~dco_clk;     // 500 MHz

    reg        ctrl_rst_n     = 1'b0;
    reg        idly_rst       = 1'b1;
    wire       idelayctrl_rdy;

    (* IODELAY_GROUP = "ADC_IODELAY_GRP" *)
    IDELAYCTRL u_idelayctrl (
        .RDY    (idelayctrl_rdy),
        .REFCLK (refclk_200m),
        .RST    (idly_rst)
    );

    reg  [11:0] adc_word = 12'h000;
    // Simulate CH1 hardware: bit[5] is P/N swapped on PCB!
    wire [11:0] pcb_swapped = adc_word ^ 12'b0000_0010_0000;

    // Delay data slightly relative to DCO to model source-synchronous center alignment
    reg  [11:0] d_p_r = 12'h000;
    always @(negedge dco_clk) begin
        d_p_r <= pcb_swapped;
    end

    wire        dco_p =  dco_clk;
    wire        dco_n = ~dco_clk;
    wire [11:0] d_p   =  d_p_r;
    wire [11:0] d_n   = ~d_p_r;

    reg  [11:0] delay_ld     = 12'h000;
    reg  [4:0]  delay_tap_in = 5'd0;
    wire [59:0] delay_tap_out;

    reg         cfg_signed_fmt = 1'b0;
    reg  [1:0]  cfg_pat_mode   = 2'b00;
    reg         cfg_stat_clr   = 1'b0;
    reg         cfg_serdes_rst = 1'b1;

    wire        clk_div, clk_div_rst_n;
    wire [63:0] sample_data;
    wire        sample_valid;
    wire [3:0]  clip_flags;
    wire        clip_sticky, pat_locked;
    wire [31:0] pat_err_cnt;

    adc_lvds_rx #(
        .INV_MASK      (12'b0000_0010_0000), // CH1 ADCI_D5 inversion
        .IODELAY_GROUP ("ADC_IODELAY_GRP")
    ) dut (
        .ctrl_clk       (ctrl_clk),
        .ctrl_rst_n     (ctrl_rst_n),
        .dco_p          (dco_p),
        .dco_n          (dco_n),
        .d_p            (d_p),
        .d_n            (d_n),
        .delay_ld       (delay_ld),
        .delay_tap_in   (delay_tap_in),
        .delay_tap_out  (delay_tap_out),
        .cfg_signed_fmt (cfg_signed_fmt),
        .cfg_pat_mode   (cfg_pat_mode),
        .cfg_stat_clr   (cfg_stat_clr),
        .cfg_serdes_rst (cfg_serdes_rst),
        .clk_div        (clk_div),
        .clk_div_rst_n  (clk_div_rst_n),
        .sample_data    (sample_data),
        .sample_valid   (sample_valid),
        .clip_flags     (clip_flags),
        .clip_sticky    (clip_sticky),
        .pat_locked     (pat_locked),
        .pat_err_cnt    (pat_err_cnt)
    );

    //--------------------------------------------------------------------------
    // Test pattern generator (500 MSPS on posedge dco_clk)
    //--------------------------------------------------------------------------
    integer src_mode = 0; // 0=checkerboard, 1=PN9, 2=clipping
    reg     chk_tog  = 1'b0;
    reg [8:0] pn9_st = 9'h1FF;

    function [11:0] pn9_word;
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
            pn9_word = w;
        end
    endfunction

    function [8:0] pn9_step;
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
            pn9_step = s;
        end
    endfunction

    always @(posedge dco_clk) begin
        case (src_mode)
            0: begin
                adc_word <= chk_tog ? 12'h555 : 12'hAAA;
                chk_tog  <= ~chk_tog;
            end
            1: begin
                adc_word <= pn9_word(pn9_st);
                pn9_st   <= pn9_step(pn9_st);
            end
            2: begin
                adc_word <= 12'hFFF;
            end
            default: adc_word <= 12'h800;
        endcase
    end

    integer errs = 0;

    initial begin
        // Wait for GSR + release resets
        #120;
        idly_rst = 1'b0;
        wait(idelayctrl_rdy == 1'b1);
        repeat (5) @(posedge ctrl_clk);
        ctrl_rst_n     = 1'b1;
        cfg_serdes_rst = 1'b0;
        repeat (20) @(posedge ctrl_clk);

        // 1. Test dynamic IDELAYE2 tap load on bit 5
        @(posedge ctrl_clk);
        delay_tap_in <= 5'd7;
        delay_ld     <= 12'b0000_0010_0000;
        @(posedge ctrl_clk);
        delay_ld     <= 12'h000;
        repeat (4) @(posedge ctrl_clk);
        if (delay_tap_out[29:25] !== 5'd7) begin
            $display("FAIL: IDELAYE2 bit[5] tap readback expected 7, got %0d", delay_tap_out[29:25]);
            errs = errs + 1;
        end
        // Reset tap to 0 for clean alignment
        @(posedge ctrl_clk);
        delay_tap_in <= 5'd0;
        delay_ld     <= 12'hFFF;
        @(posedge ctrl_clk);
        delay_ld     <= 12'h000;
        repeat (10) @(posedge ctrl_clk);

        // 2. Test Checkerboard (0xAAA / 0x555) with D5 swap corrected
        src_mode     = 0;
        cfg_pat_mode = 2'b01;
        @(posedge ctrl_clk); cfg_stat_clr <= 1'b1;
        @(posedge ctrl_clk); cfg_stat_clr <= 1'b0;
        repeat (80) @(posedge ctrl_clk);

        if (!pat_locked || pat_err_cnt !== 32'd0) begin
            $display("FAIL: Checkerboard lock=%0d err=%0d sample_data=0x%016X", pat_locked, pat_err_cnt, sample_data);
            errs = errs + 1;
        end else begin
            $display("INFO: Checkerboard LOCKED with 0 errors, sample_data=0x%016X", sample_data);
        end

        // 3. Test PN9 sequence at 500 MSPS
        src_mode     = 1;
        cfg_pat_mode = 2'b10;
        repeat (10) @(posedge ctrl_clk);
        @(posedge ctrl_clk); cfg_stat_clr <= 1'b1;
        @(posedge ctrl_clk); cfg_stat_clr <= 1'b0;
        repeat (120) @(posedge ctrl_clk);

        if (!pat_locked || pat_err_cnt !== 32'd0) begin
            $display("FAIL: PN9 lock=%0d err=%0d", pat_locked, pat_err_cnt);
            errs = errs + 1;
        end else begin
            $display("INFO: PN9 LOCKED with 0 errors");
        end

        // 4. Test full-scale clipping detection
        src_mode     = 2;
        cfg_pat_mode = 2'b00;
        @(posedge ctrl_clk); cfg_stat_clr <= 1'b1;
        @(posedge ctrl_clk); cfg_stat_clr <= 1'b0;
        repeat (20) @(posedge ctrl_clk);
        if (!clip_sticky) begin
            $display("FAIL: clip_sticky expected 1 on 0xFFF input");
            errs = errs + 1;
        end

        if (errs == 0)
            $display("PASS: tb_adc_lvds_rx all checks passed!");
        else
            $display("FAIL: tb_adc_lvds_rx had %0d errors!", errs);
        $finish;
    end

endmodule
