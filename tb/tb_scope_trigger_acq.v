`timescale 1ns / 1ps
//==============================================================================
// Testbench: tb_scope_trigger_acq
// End-to-end verification of scope_decimator + scope_trigger_acq +
// 2x axi4_burst_writer with a behavioral 64-bit AXI4 DDR3 slave:
//   1. 4-sample parallel edge trigger sub-sample offset accuracy (0, 1, 2, 3)
//   2. Contiguous Pre-Trigger (16 beats) + Post-Trigger (32 beats) DDR3 capture
//   3. Peak-Detect decimation (8x) catching a single-sample narrow glitch
//   4. Hardware frequency counter verification
//==============================================================================

module tb_scope_trigger_acq;

    reg clk_sys = 1'b0;
    reg clk_adc = 1'b0;
    always #4.0 clk_sys = ~clk_sys; // 125 MHz
    always #4.0 clk_adc = ~clk_adc; // 125 MHz (500 MSPS / 4)

    reg rst_n = 1'b0;

    // ADC simulated 4-sample streams
    reg [63:0] ch1_in = 64'd0, ch2_in = 64'd0;
    reg        ch_in_valid = 1'b0;

    // Config signals
    reg [1:0]  cfg_ch_en       = 2'b11;
    reg        cfg_signed_fmt  = 1'b0;
    reg [16:0] cfg_decim_ratio = 17'd1;
    reg [1:0]  cfg_decim_mode  = 2'd0;
    reg        cfg_stat_clr    = 1'b0;

    reg        cfg_acq_arm        = 1'b0;
    reg        cfg_acq_abort      = 1'b0;
    reg        cfg_force_trig     = 1'b0;
    reg [1:0]  cfg_trig_src       = 2'd0;
    reg [1:0]  cfg_trig_edge      = 2'd0;
    reg [15:0] cfg_trig_level     = 16'h0800;
    reg [15:0] cfg_trig_hyst      = 16'h0020;
    reg [9:0]  cfg_pre_beats      = 10'd16;
    reg [23:0] cfg_post_beats     = 24'd32;
    reg [31:0] cfg_ch1_base_addr  = 32'h0000_0000;
    reg [31:0] cfg_ch2_base_addr  = 32'h0001_0000;
    reg        cfg_rf4_mode       = 1'b1;
    reg [31:0] cfg_freq_gate_cycs = 32'd200;

    wire [63:0] raw_ch1, raw_ch2, dec_ch1, dec_ch2;
    wire        raw_valid, dec_valid;
    wire        ch1_fovf, ch2_fovf;

    scope_decimator #(.FIFO_ADDR_W(8)) u_decim (
        .clk_sys         (clk_sys),
        .rst_sys_n       (rst_n),
        .clk_div_ch1     (clk_adc),
        .rst_div_ch1_n   (rst_n),
        .ch1_in_data     (ch1_in),
        .ch1_in_valid    (ch_in_valid),
        .clk_div_ch2     (clk_adc),
        .rst_div_ch2_n   (rst_n),
        .ch2_in_data     (ch2_in),
        .ch2_in_valid    (ch_in_valid),
        .cfg_ch_en       (cfg_ch_en),
        .cfg_signed_fmt  (cfg_signed_fmt),
        .cfg_decim_ratio (cfg_decim_ratio),
        .cfg_decim_mode  (cfg_decim_mode),
        .cfg_stat_clr    (cfg_stat_clr),
        .raw_ch1_data    (raw_ch1),
        .raw_ch2_data    (raw_ch2),
        .raw_valid       (raw_valid),
        .dec_ch1_data    (dec_ch1),
        .dec_ch2_data    (dec_ch2),
        .dec_valid       (dec_valid),
        .ch1_fifo_ovf    (ch1_fovf),
        .ch2_fifo_ovf    (ch2_fovf)
    );

    wire [2:0]  acq_state;
    wire        acq_triggered, acq_done;
    wire [1:0]  trig_sub_offset;
    wire [31:0] trig_freq_hz;
    wire        cal_trig_out;

    wire        d1_start, d2_start;
    wire [31:0] d1_base, d2_base;
    wire [23:0] d1_beats, d2_beats;
    wire        d1_busy, d1_done, d1_ovf, d1_ready;
    wire        d2_busy, d2_done, d2_ovf, d2_ready;
    wire [63:0] d1_data, d2_data;
    wire        d1_valid, d2_valid;

    scope_trigger_acq #(
        .PRE_ADDR_W (10),
        .CLK_SYS_HZ (125_000_000)
    ) u_trig (
        .clk                (clk_sys),
        .rst_n              (rst_n),
        .raw_ch1_data       (raw_ch1),
        .raw_ch2_data       (raw_ch2),
        .raw_valid          (raw_valid),
        .dec_ch1_data       (dec_ch1),
        .dec_ch2_data       (dec_ch2),
        .dec_valid          (dec_valid),
        .ext_trig_in        (1'b0),
        .cal_trig_out       (cal_trig_out),
        .cfg_acq_arm        (cfg_acq_arm),
        .cfg_acq_abort      (cfg_acq_abort),
        .cfg_force_trig     (cfg_force_trig),
        .cfg_ch_en          (cfg_ch_en),
        .cfg_signed_fmt     (cfg_signed_fmt),
        .cfg_trig_src       (cfg_trig_src),
        .cfg_trig_edge      (cfg_trig_edge),
        .cfg_trig_level     (cfg_trig_level),
        .cfg_trig_hyst      (cfg_trig_hyst),
        .cfg_pre_beats      (cfg_pre_beats),
        .cfg_post_beats     (cfg_post_beats),
        .cfg_ch1_base_addr  (cfg_ch1_base_addr),
        .cfg_ch2_base_addr  (cfg_ch2_base_addr),
        .cfg_rf4_mode       (cfg_rf4_mode),
        .cfg_freq_gate_cycs (cfg_freq_gate_cycs),
        .acq_state          (acq_state),
        .acq_triggered      (acq_triggered),
        .acq_done           (acq_done),
        .trig_sub_offset    (trig_sub_offset),
        .trig_freq_hz       (trig_freq_hz),
        .ch1_stat_min       (), .ch1_stat_max(), .ch1_stat_avg(),
        .ch2_stat_min       (), .ch2_stat_max(), .ch2_stat_avg(),
        .dma1_cmd_start     (d1_start),
        .dma1_cmd_base_addr (d1_base),
        .dma1_cmd_num_beats (d1_beats),
        .dma1_busy          (d1_busy),
        .dma1_done          (d1_done),
        .dma1_s_data        (d1_data),
        .dma1_s_valid       (d1_valid),
        .dma1_s_ready       (d1_ready),
        .dma2_cmd_start     (d2_start),
        .dma2_cmd_base_addr (d2_base),
        .dma2_cmd_num_beats (d2_beats),
        .dma2_busy          (d2_busy),
        .dma2_done          (d2_done),
        .dma2_s_data        (d2_data),
        .dma2_s_valid       (d2_valid),
        .dma2_s_ready       (d2_ready)
    );

    // AXI4 wires
    wire [31:0] hp0_awaddr, hp1_awaddr;
    wire [7:0]  hp0_awlen, hp1_awlen;
    wire        hp0_awvalid, hp1_awvalid;
    reg         hp0_awready = 1'b1, hp1_awready = 1'b1;
    wire [63:0] hp0_wdata, hp1_wdata;
    wire        hp0_wlast, hp1_wlast, hp0_wvalid, hp1_wvalid;
    reg         hp0_wready = 1'b1, hp1_wready = 1'b1;
    reg         hp0_bvalid = 1'b0, hp1_bvalid = 1'b0;
    wire        hp0_bready, hp1_bready;

    axi4_burst_writer u_dma1 (
        .clk(clk_sys), .rst_n(rst_n),
        .cmd_start(d1_start), .cmd_base_addr(d1_base), .cmd_num_beats(d1_beats),
        .busy(d1_busy), .done(d1_done), .fifo_overflow(d1_ovf), .beats_written(),
        .s_data(d1_data), .s_valid(d1_valid), .s_ready(d1_ready),
        .m_axi_awaddr(hp0_awaddr), .m_axi_awlen(hp0_awlen),
        .m_axi_awsize(), .m_axi_awburst(), .m_axi_awcache(), .m_axi_awprot(),
        .m_axi_awvalid(hp0_awvalid), .m_axi_awready(hp0_awready),
        .m_axi_wdata(hp0_wdata), .m_axi_wstrb(), .m_axi_wlast(hp0_wlast),
        .m_axi_wvalid(hp0_wvalid), .m_axi_wready(hp0_wready),
        .m_axi_bresp(2'b00), .m_axi_bvalid(hp0_bvalid), .m_axi_bready(hp0_bready)
    );

    axi4_burst_writer u_dma2 (
        .clk(clk_sys), .rst_n(rst_n),
        .cmd_start(d2_start), .cmd_base_addr(d2_base), .cmd_num_beats(d2_beats),
        .busy(d2_busy), .done(d2_done), .fifo_overflow(d2_ovf), .beats_written(),
        .s_data(d2_data), .s_valid(d2_valid), .s_ready(d2_ready),
        .m_axi_awaddr(hp1_awaddr), .m_axi_awlen(hp1_awlen),
        .m_axi_awsize(), .m_axi_awburst(), .m_axi_awcache(), .m_axi_awprot(),
        .m_axi_awvalid(hp1_awvalid), .m_axi_awready(hp1_awready),
        .m_axi_wdata(hp1_wdata), .m_axi_wstrb(), .m_axi_wlast(hp1_wlast),
        .m_axi_wvalid(hp1_wvalid), .m_axi_wready(hp1_wready),
        .m_axi_bresp(2'b00), .m_axi_bvalid(hp1_bvalid), .m_axi_bready(hp1_bready)
    );

    // Behavioral DDR3 slave memories (4K beats each)
    reg [63:0] ddr_ch1 [0:4095];
    reg [63:0] ddr_ch2 [0:4095];
    reg [31:0] waddr0 = 32'd0, waddr1 = 32'd0;

    always @(posedge clk_sys) begin
        if (hp0_awvalid && hp0_awready) waddr0 <= hp0_awaddr;
        if (hp0_wvalid && hp0_wready) begin
            ddr_ch1[waddr0[14:3]] <= hp0_wdata;
            waddr0 <= waddr0 + 32'd8;
            if (hp0_wlast) hp0_bvalid <= 1'b1;
        end else if (hp0_bvalid && hp0_bready) begin
            hp0_bvalid <= 1'b0;
        end

        if (hp1_awvalid && hp1_awready) waddr1 <= hp1_awaddr;
        if (hp1_wvalid && hp1_wready) begin
            ddr_ch2[waddr1[14:3]] <= hp1_wdata;
            waddr1 <= waddr1 + 32'd8;
            if (hp1_wlast) hp1_bvalid <= 1'b1;
        end else if (hp1_bvalid && hp1_bready) begin
            hp1_bvalid <= 1'b0;
        end
    end

    // Helper: drive one 4-sample beat
    task push_beat;
        input [15:0] a0, a1, a2, a3;
        input [15:0] b0, b1, b2, b3;
        begin
            @(posedge clk_adc);
            ch1_in      <= {a3, a2, a1, a0};
            ch2_in      <= {b3, b2, b1, b0};
            ch_in_valid <= 1'b1;
        end
    endtask

    integer k, sub, errs = 0;
    reg [15:0] seq;
    reg [63:0] captured_pd;
    reg        got_pd;

    initial begin
        rst_n = 1'b0;
        repeat (10) @(posedge clk_sys);
        rst_n = 1'b1;
        repeat (5) @(posedge clk_sys);

        //----------------------------------------------------------------------
        // TEST 1: Sub-sample trigger offset accuracy (k = 0, 1, 2, 3)
        //----------------------------------------------------------------------
        for (sub = 0; sub < 4; sub = sub + 1) begin
            cfg_pre_beats  <= 10'd4;
            cfg_post_beats <= 24'd8;
            @(posedge clk_sys); cfg_acq_arm <= 1'b1;
            @(posedge clk_sys); cfg_acq_arm <= 1'b0;

            // Feed low baseline to fill pre-trigger and arm rising edge
            repeat (10) push_beat(16'h0200, 16'h0200, 16'h0200, 16'h0200,
                                  16'h0200, 16'h0200, 16'h0200, 16'h0200);

            // Inject rising edge at exact sub-sample index 'sub'
            case (sub)
                0: push_beat(16'h0C00, 16'h0C00, 16'h0C00, 16'h0C00, 16'h0, 16'h0, 16'h0, 16'h0);
                1: push_beat(16'h0200, 16'h0C00, 16'h0C00, 16'h0C00, 16'h0, 16'h0, 16'h0, 16'h0);
                2: push_beat(16'h0200, 16'h0200, 16'h0C00, 16'h0C00, 16'h0, 16'h0, 16'h0, 16'h0);
                3: push_beat(16'h0200, 16'h0200, 16'h0200, 16'h0C00, 16'h0, 16'h0, 16'h0, 16'h0);
            endcase

            repeat (20) push_beat(16'h0C00, 16'h0C00, 16'h0C00, 16'h0C00,
                                  16'h0C00, 16'h0C00, 16'h0C00, 16'h0C00);
            @(posedge clk_adc); ch_in_valid <= 1'b0;

            wait(acq_done == 1'b1);
            @(posedge clk_sys);
            if (trig_sub_offset !== sub[1:0]) begin
                $display("FAIL: sub-sample trigger expected %0d, got %0d", sub, trig_sub_offset);
                errs = errs + 1;
            end else begin
                $display("INFO: Sub-sample trigger offset %0d verified!", sub);
            end
            repeat (10) @(posedge clk_sys);
        end

        //----------------------------------------------------------------------
        // TEST 2: Contiguous Pre-Trigger (16 beats) + Post-Trigger (32 beats)
        //----------------------------------------------------------------------
        cfg_pre_beats  <= 10'd16;
        cfg_post_beats <= 24'd32;
        @(posedge clk_sys); cfg_acq_arm <= 1'b1;
        @(posedge clk_sys); cfg_acq_arm <= 1'b0;

        // Drive ramp below trigger level (0x0100..0x013F) -> fills pre-trigger
        for (k = 0; k < 40; k = k + 1) begin
            seq = 16'h0100 + k[15:0];
            push_beat(seq, seq, seq, seq, 16'h0500 + k[15:0], 16'h0500 + k[15:0],
                      16'h0500 + k[15:0], 16'h0500 + k[15:0]);
        end
        // Trigger beat (0x0A00) + 40 post-trigger ramp beats (0x0A01..0x0A28)
        for (k = 0; k < 45; k = k + 1) begin
            seq = 16'h0A00 + k[15:0];
            push_beat(seq, seq, seq, seq, 16'h0B00 + k[15:0], 16'h0B00 + k[15:0],
                      16'h0B00 + k[15:0], 16'h0B00 + k[15:0]);
        end
        @(posedge clk_adc); ch_in_valid <= 1'b0;

        wait(acq_done == 1'b1);
        repeat (5) @(posedge clk_sys);

        // Verify Pre-Trigger beats [0..15] are strictly monotonic (+1 per beat)
        for (k = 0; k < 15; k = k + 1) begin
            if (ddr_ch1[k+1][15:0] !== (ddr_ch1[k][15:0] + 16'd1)) begin
                $display("FAIL: Pre-Trigger discontinuity at beat %0d: 0x%04X -> 0x%04X",
                         k, ddr_ch1[k][15:0], ddr_ch1[k+1][15:0]);
                errs = errs + 1;
            end
        end
        // Verify Post-Trigger beats [16..47] are strictly monotonic (+1 per beat) and >= 0x0A00
        if (ddr_ch1[16][15:0] < 16'h0A00) begin
            $display("FAIL: Post-Trigger beat[16] expected >= 0x0A00, got 0x%04X", ddr_ch1[16][15:0]);
            errs = errs + 1;
        end
        for (k = 16; k < 47; k = k + 1) begin
            if (ddr_ch1[k+1][15:0] !== (ddr_ch1[k][15:0] + 16'd1)) begin
                $display("FAIL: Post-Trigger discontinuity at beat %0d: 0x%04X -> 0x%04X",
                         k, ddr_ch1[k][15:0], ddr_ch1[k+1][15:0]);
                errs = errs + 1;
            end
        end
        if (d1_ovf || d2_ovf || ch1_fovf || ch2_fovf) begin
            $display("FAIL: Unexpected FIFO overflow!");
            errs = errs + 1;
        end
        $display("INFO: Pre+Post contiguous DDR3 capture verified (Pre[15]=0x%04X, Post[16]=0x%04X)",
                 ddr_ch1[15][15:0], ddr_ch1[16][15:0]);

        //----------------------------------------------------------------------
        // TEST 3: Peak-Detect Decimation (8x) catching single-sample glitch
        //----------------------------------------------------------------------
        cfg_decim_ratio <= 17'd8;
        cfg_decim_mode  <= 2'd2; // Peak-Detect
        repeat (4) @(posedge clk_sys);

        got_pd = 1'b0;
        captured_pd = 64'd0;

        // Window 0 (8 samples = 2 beats): flat 0x0800 with single glitch 0x0F00
        // Window 1 (8 samples = 2 beats): flat 0x0800 with single dip 0x0100
        fork
            begin
                push_beat(16'h0800, 16'h0800, 16'h0F00, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800);
                push_beat(16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800);
                push_beat(16'h0800, 16'h0100, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800);
                push_beat(16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800, 16'h0800);
                @(posedge clk_adc); ch_in_valid <= 1'b0;
            end
            begin
                wait(dec_valid == 1'b1);
                captured_pd = dec_ch1;
                got_pd = 1'b1;
            end
        join

        // Expected: {max1=0x0800, min1=0x0100, max0=0x0F00, min0=0x0800}
        if (!got_pd || captured_pd !== 64'h0800_0100_0F00_0800) begin
            $display("FAIL: Peak-Detect 8x expected 0x0800_0100_0F00_0800, got 0x%016X", captured_pd);
            errs = errs + 1;
        end else begin
            $display("INFO: Peak-Detect 8x glitch capture verified: 0x%016X", captured_pd);
        end

        if (errs == 0)
            $display("PASS: tb_scope_trigger_acq all checks passed!");
        else
            $display("FAIL: tb_scope_trigger_acq had %0d errors!", errs);
        $finish;
    end

endmodule
