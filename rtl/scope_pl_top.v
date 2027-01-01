`timescale 1ns / 1ps
//==============================================================================
// Module: scope_pl_top
// Description:
//   Complete PL subsystem for the dual-channel AD9434BCPZ-500 500 MSPS
//   oscilloscope. Integrates:
//     - Global IDELAYCTRL (200 MHz refclk)
//     - CH1 adc_lvds_rx (Bank 34, INV_MASK = 12'b0000_0010_0000 for ADCI_D5 swap)
//     - CH2 adc_lvds_rx (Bank 35, INV_MASK = 12'h000)
//     - scope_decimator (dual async FIFO + Decimate / Boxcar / Peak-Detect)
//     - scope_trigger_acq (parallel 4-sample trigger + Pre/Post capture + stats)
//     - 2 x axi4_burst_writer (64-bit AXI4 masters to PS S_AXI_HP0 & S_AXI_HP1)
//     - axi_scope_ctrl (AXI4-Lite register interface on PS M_AXI_GP0)
//     - ad9434_spi_master + IOBUF for 3-wire bidirectional ADA_SDIO
//==============================================================================

module scope_pl_top #(
    parameter [31:0] BUILD_TS   = 32'h2027_0101,
    parameter integer CLK_SYS_HZ = 125_000_000
)(
    input  wire        clk_sys,         // 125 MHz PL system clock (PS FCLK_CLK0)
    input  wire        rst_sys_n,       // Active-low synchronized reset
    input  wire        refclk_200m,     // 200 MHz IDELAYCTRL reference clock (PS FCLK_CLK1)

    // Interrupt to PS IRQ_F2P
    output wire        irq_out,

    // AXI4-Lite Slave (from PS M_AXI_GP0)
    input  wire [11:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output wire        s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [11:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output wire [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output wire        s_axi_rvalid,
    input  wire        s_axi_rready,

    // AXI4 Master 0 (CH1 -> PS S_AXI_HP0)
    output wire [31:0] m_axi_hp0_awaddr,
    output wire [7:0]  m_axi_hp0_awlen,
    output wire [2:0]  m_axi_hp0_awsize,
    output wire [1:0]  m_axi_hp0_awburst,
    output wire [3:0]  m_axi_hp0_awcache,
    output wire [2:0]  m_axi_hp0_awprot,
    output wire        m_axi_hp0_awvalid,
    input  wire        m_axi_hp0_awready,
    output wire [63:0] m_axi_hp0_wdata,
    output wire [7:0]  m_axi_hp0_wstrb,
    output wire        m_axi_hp0_wlast,
    output wire        m_axi_hp0_wvalid,
    input  wire        m_axi_hp0_wready,
    input  wire [1:0]  m_axi_hp0_bresp,
    input  wire        m_axi_hp0_bvalid,
    output wire        m_axi_hp0_bready,

    // AXI4 Master 1 (CH2 -> PS S_AXI_HP1)
    output wire [31:0] m_axi_hp1_awaddr,
    output wire [7:0]  m_axi_hp1_awlen,
    output wire [2:0]  m_axi_hp1_awsize,
    output wire [1:0]  m_axi_hp1_awburst,
    output wire [3:0]  m_axi_hp1_awcache,
    output wire [2:0]  m_axi_hp1_awprot,
    output wire        m_axi_hp1_awvalid,
    input  wire        m_axi_hp1_awready,
    output wire [63:0] m_axi_hp1_wdata,
    output wire [7:0]  m_axi_hp1_wstrb,
    output wire        m_axi_hp1_wlast,
    output wire        m_axi_hp1_wvalid,
    input  wire        m_axi_hp1_wready,
    input  wire [1:0]  m_axi_hp1_bresp,
    input  wire        m_axi_hp1_bvalid,
    output wire        m_axi_hp1_bready,

    // Physical FMC / AD9434 pins
    input  wire        adi_dco_p,
    input  wire        adi_dco_n,
    input  wire [11:0] adci_d_p,
    input  wire [11:0] adci_d_n,

    input  wire        adii_dco_p,
    input  wire        adii_dco_n,
    input  wire [11:0] adii_d_p,
    input  wire [11:0] adii_d_n,

    output wire        clk_od0,
    output wire        fmc_csb1,
    output wire        fmc_csb2,
    output wire        ada_sck,
    inout  wire        ada_sdio,
    input  wire        fmc_prsnt_m2c_l,
    inout  wire        fmc_scl,
    inout  wire        fmc_sda,
    input  wire        ext_trig_in,
    output wire        cal_trig_out
);

    //--------------------------------------------------------------------------
    // 1. Global IDELAYCTRL (200 MHz Reference Clock)
    //--------------------------------------------------------------------------
    wire idelayctrl_rdy;

    (* ASYNC_REG = "TRUE" *) reg [2:0] idelay_rst_sync;
    always @(posedge refclk_200m or negedge rst_sys_n) begin
        if (!rst_sys_n) idelay_rst_sync <= 3'b111;
        else            idelay_rst_sync <= {idelay_rst_sync[1:0], 1'b0};
    end

    (* IODELAY_GROUP = "ADC_IODELAY_GRP" *)
    IDELAYCTRL u_idelayctrl (
        .RDY    (idelayctrl_rdy),
        .REFCLK (refclk_200m),
        .RST    (idelay_rst_sync[2])
    );

    // Keep FMC I2C lines tri-stated (external pullups) until PS I2C/EMIO attached
    assign fmc_scl = 1'bz;
    assign fmc_sda = 1'bz;

    //--------------------------------------------------------------------------
    // 2. Control & Status Interconnect Wires
    //--------------------------------------------------------------------------
    wire        cfg_soft_rst;
    wire        cfg_serdes_rst;
    wire        cfg_signed_fmt;
    wire [1:0]  cfg_ch_en;
    wire        cfg_rf4_mode;
    wire        cfg_stat_clr;

    wire        spi_start, spi_rw, spi_auto_xfer, spi_busy, spi_done;
    wire [1:0]  spi_cs_sel;
    wire [12:0] spi_addr;
    wire [7:0]  spi_wdata, spi_rdata;
    wire        sdio_o, sdio_t, sdio_i;

    wire [11:0] ch1_delay_ld, ch2_delay_ld;
    wire [4:0]  delay_tap_in;
    wire [59:0] ch1_delay_tap_out, ch2_delay_tap_out;

    wire [1:0]  cfg_ch1_pat_mode, cfg_ch2_pat_mode;
    wire [31:0] st_ch1_pat_err, st_ch2_pat_err;
    wire        st_ch1_clip, st_ch2_clip;
    wire        st_ch1_pat_locked, st_ch2_pat_locked;

    wire [16:0] cfg_decim_ratio;
    wire [1:0]  cfg_decim_mode;
    wire [1:0]  cfg_trig_src, cfg_trig_edge;
    wire        cfg_acq_arm, cfg_acq_abort, cfg_force_trig;
    wire [15:0] cfg_trig_level, cfg_trig_hyst;
    wire [9:0]  cfg_pre_beats;
    wire [23:0] cfg_post_beats;
    wire [31:0] cfg_ch1_base_addr, cfg_ch2_base_addr;
    wire [31:0] cfg_freq_gate_cycs;

    wire [2:0]  st_acq_state;
    wire        st_acq_triggered, st_acq_done_pulse;
    wire [1:0]  st_trig_sub_offset;
    wire [31:0] st_trig_freq_hz;
    wire [15:0] st_ch1_min, st_ch1_max, st_ch1_avg;
    wire [15:0] st_ch2_min, st_ch2_max, st_ch2_avg;

    wire        st_ch1_fifo_ovf, st_ch2_fifo_ovf;
    wire        dma1_busy, dma1_done, dma1_fifo_ovf;
    wire        dma2_busy, dma2_done, dma2_fifo_ovf;
    wire [23:0] st_dma1_beats, st_dma2_beats;

    wire dp_rst_n = rst_sys_n & (~cfg_soft_rst);

    // Sync fmc_prsnt_m2c_l & idelayctrl_rdy into clk_sys
    (* ASYNC_REG = "TRUE" *) reg [1:0] prsnt_sync, idly_rdy_sync;
    always @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
            prsnt_sync    <= 2'b11;
            idly_rdy_sync <= 2'b00;
        end else begin
            prsnt_sync    <= {prsnt_sync[0], fmc_prsnt_m2c_l};
            idly_rdy_sync <= {idly_rdy_sync[0], idelayctrl_rdy};
        end
    end

    //--------------------------------------------------------------------------
    // 3. AXI4-Lite Register File
    //--------------------------------------------------------------------------
    axi_scope_ctrl #(
        .BUILD_TS (BUILD_TS)
    ) u_axi_ctrl (
        .s_axi_aclk         (clk_sys),
        .s_axi_aresetn      (rst_sys_n),
        .s_axi_awaddr       (s_axi_awaddr),
        .s_axi_awvalid      (s_axi_awvalid),
        .s_axi_awready      (s_axi_awready),
        .s_axi_wdata        (s_axi_wdata),
        .s_axi_wstrb        (s_axi_wstrb),
        .s_axi_wvalid       (s_axi_wvalid),
        .s_axi_wready       (s_axi_wready),
        .s_axi_bresp        (s_axi_bresp),
        .s_axi_bvalid       (s_axi_bvalid),
        .s_axi_bready       (s_axi_bready),
        .s_axi_araddr       (s_axi_araddr),
        .s_axi_arvalid      (s_axi_arvalid),
        .s_axi_arready      (s_axi_arready),
        .s_axi_rdata        (s_axi_rdata),
        .s_axi_rresp        (s_axi_rresp),
        .s_axi_rvalid       (s_axi_rvalid),
        .s_axi_rready       (s_axi_rready),
        .irq_out            (irq_out),

        .cfg_soft_rst       (cfg_soft_rst),
        .cfg_clk_od0        (clk_od0),
        .cfg_serdes_rst     (cfg_serdes_rst),
        .cfg_signed_fmt     (cfg_signed_fmt),
        .cfg_ch_en          (cfg_ch_en),
        .cfg_rf4_mode       (cfg_rf4_mode),
        .cfg_stat_clr       (cfg_stat_clr),

        .st_fmc_prsnt_l     (prsnt_sync[1]),
        .st_idelayctrl_rdy  (idly_rdy_sync[1]),
        .st_ch1_clip        (st_ch1_clip),
        .st_ch2_clip        (st_ch2_clip),
        .st_ch1_fifo_ovf    (st_ch1_fifo_ovf),
        .st_ch2_fifo_ovf    (st_ch2_fifo_ovf),
        .st_dma1_fifo_ovf   (dma1_fifo_ovf),
        .st_dma2_fifo_ovf   (dma2_fifo_ovf),
        .st_ch1_pat_locked  (st_ch1_pat_locked),
        .st_ch2_pat_locked  (st_ch2_pat_locked),
        .st_acq_state       (st_acq_state),
        .st_acq_triggered   (st_acq_triggered),
        .st_acq_done_pulse  (st_acq_done_pulse),
        .st_trig_sub_offset (st_trig_sub_offset),
        .st_dma1_busy       (dma1_busy),
        .st_dma2_busy       (dma2_busy),

        .spi_start          (spi_start),
        .spi_cs_sel         (spi_cs_sel),
        .spi_rw             (spi_rw),
        .spi_auto_xfer      (spi_auto_xfer),
        .spi_addr           (spi_addr),
        .spi_wdata          (spi_wdata),
        .spi_rdata          (spi_rdata),
        .spi_busy           (spi_busy),
        .spi_done           (spi_done),

        .ch1_delay_ld       (ch1_delay_ld),
        .ch2_delay_ld       (ch2_delay_ld),
        .delay_tap_in       (delay_tap_in),
        .ch1_delay_tap_out  (ch1_delay_tap_out),
        .ch2_delay_tap_out  (ch2_delay_tap_out),

        .cfg_ch1_pat_mode   (cfg_ch1_pat_mode),
        .cfg_ch2_pat_mode   (cfg_ch2_pat_mode),
        .st_ch1_pat_err     (st_ch1_pat_err),
        .st_ch2_pat_err     (st_ch2_pat_err),

        .cfg_decim_ratio    (cfg_decim_ratio),
        .cfg_decim_mode     (cfg_decim_mode),
        .cfg_trig_src       (cfg_trig_src),
        .cfg_trig_edge      (cfg_trig_edge),
        .cfg_acq_arm        (cfg_acq_arm),
        .cfg_acq_abort      (cfg_acq_abort),
        .cfg_force_trig     (cfg_force_trig),
        .cfg_trig_level     (cfg_trig_level),
        .cfg_trig_hyst      (cfg_trig_hyst),
        .cfg_pre_beats      (cfg_pre_beats),
        .cfg_post_beats     (cfg_post_beats),
        .cfg_ch1_base_addr  (cfg_ch1_base_addr),
        .cfg_ch2_base_addr  (cfg_ch2_base_addr),
        .cfg_freq_gate_cycs (cfg_freq_gate_cycs),

        .st_trig_freq_hz    (st_trig_freq_hz),
        .st_ch1_min         (st_ch1_min),
        .st_ch1_max         (st_ch1_max),
        .st_ch1_avg         (st_ch1_avg),
        .st_ch2_min         (st_ch2_min),
        .st_ch2_max         (st_ch2_max),
        .st_ch2_avg         (st_ch2_avg),
        .st_dma1_beats      (st_dma1_beats),
        .st_dma2_beats      (st_dma2_beats)
    );

    //--------------------------------------------------------------------------
    // 4. AD9434 3-Wire Bidirectional SPI Master + IOBUF
    //--------------------------------------------------------------------------
    ad9434_spi_master #(
        .CLK_DIV (16)  // 125 MHz / 32 = 3.9 MHz SCLK
    ) u_spi_master (
        .clk       (clk_sys),
        .rst_n     (rst_sys_n),
        .start     (spi_start),
        .cs_sel    (spi_cs_sel),
        .rw        (spi_rw),
        .auto_xfer (spi_auto_xfer),
        .addr      (spi_addr),
        .wdata     (spi_wdata),
        .rdata     (spi_rdata),
        .busy      (spi_busy),
        .done      (spi_done),
        .csb1      (fmc_csb1),
        .csb2      (fmc_csb2),
        .sclk      (ada_sck),
        .sdio_o    (sdio_o),
        .sdio_t    (sdio_t),
        .sdio_i    (sdio_i)
    );

    IOBUF u_iobuf_sdio (
        .I  (sdio_o),
        .O  (sdio_i),
        .T  (sdio_t),
        .IO (ada_sdio)
    );

    //--------------------------------------------------------------------------
    // 5. Dual High-Speed LVDS Receivers (CH1 Bank 34, CH2 Bank 35)
    //--------------------------------------------------------------------------
    wire        clk_div_ch1, rst_div_ch1_n;
    wire [63:0] ch1_rx_data;
    wire        ch1_rx_valid;

    wire        clk_div_ch2, rst_div_ch2_n;
    wire [63:0] ch2_rx_data;
    wire        ch2_rx_valid;

    // CH1: ADCI_D5 is P/N swapped on PCB -> INV_MASK = 12'b0000_0010_0000
    adc_lvds_rx #(
        .INV_MASK        (12'b0000_0010_0000),
        .IODELAY_GROUP   ("ADC_IODELAY_GRP"),
        .INIT_IDELAY_TAP (18)
    ) u_rx_ch1 (
        .ctrl_clk       (clk_sys),
        .ctrl_rst_n     (dp_rst_n),
        .dco_p          (adi_dco_p),
        .dco_n          (adi_dco_n),
        .d_p            (adci_d_p),
        .d_n            (adci_d_n),
        .delay_ld       (ch1_delay_ld),
        .delay_tap_in   (delay_tap_in),
        .delay_tap_out  (ch1_delay_tap_out),
        .cfg_signed_fmt (cfg_signed_fmt),
        .cfg_pat_mode   (cfg_ch1_pat_mode),
        .cfg_stat_clr   (cfg_stat_clr),
        .cfg_serdes_rst (cfg_serdes_rst),
        .clk_div        (clk_div_ch1),
        .clk_div_rst_n  (rst_div_ch1_n),
        .sample_data    (ch1_rx_data),
        .sample_valid   (ch1_rx_valid),
        .clip_flags     (),
        .clip_sticky    (st_ch1_clip),
        .pat_locked     (st_ch1_pat_locked),
        .pat_err_cnt    (st_ch1_pat_err)
    );

    // CH2: Normal polarity on all 12 data lanes
    adc_lvds_rx #(
        .INV_MASK        (12'h000),
        .IODELAY_GROUP   ("ADC_IODELAY_GRP"),
        .INIT_IDELAY_TAP (19)
    ) u_rx_ch2 (
        .ctrl_clk       (clk_sys),
        .ctrl_rst_n     (dp_rst_n),
        .dco_p          (adii_dco_p),
        .dco_n          (adii_dco_n),
        .d_p            (adii_d_p),
        .d_n            (adii_d_n),
        .delay_ld       (ch2_delay_ld),
        .delay_tap_in   (delay_tap_in),
        .delay_tap_out  (ch2_delay_tap_out),
        .cfg_signed_fmt (cfg_signed_fmt),
        .cfg_pat_mode   (cfg_ch2_pat_mode),
        .cfg_stat_clr   (cfg_stat_clr),
        .cfg_serdes_rst (cfg_serdes_rst),
        .clk_div        (clk_div_ch2),
        .clk_div_rst_n  (rst_div_ch2_n),
        .sample_data    (ch2_rx_data),
        .sample_valid   (ch2_rx_valid),
        .clip_flags     (),
        .clip_sticky    (st_ch2_clip),
        .pat_locked     (st_ch2_pat_locked),
        .pat_err_cnt    (st_ch2_pat_err)
    );

    //--------------------------------------------------------------------------
    // 6. Dual-Channel Synchronization & Decimator
    //--------------------------------------------------------------------------
    wire [63:0] raw_ch1_data, raw_ch2_data;
    wire        raw_valid;
    wire [63:0] dec_ch1_data, dec_ch2_data;
    wire        dec_valid;

    scope_decimator #(
        .FIFO_ADDR_W (9)
    ) u_decimator (
        .clk_sys         (clk_sys),
        .rst_sys_n       (dp_rst_n),
        .clk_div_ch1     (clk_div_ch1),
        .rst_div_ch1_n   (rst_div_ch1_n),
        .ch1_in_data     (ch1_rx_data),
        .ch1_in_valid    (ch1_rx_valid),
        .clk_div_ch2     (clk_div_ch2),
        .rst_div_ch2_n   (rst_div_ch2_n),
        .ch2_in_data     (ch2_rx_data),
        .ch2_in_valid    (ch2_rx_valid),
        .cfg_ch_en       (cfg_ch_en),
        .cfg_signed_fmt  (cfg_signed_fmt),
        .cfg_decim_ratio (cfg_decim_ratio),
        .cfg_decim_mode  (cfg_decim_mode),
        .cfg_stat_clr    (cfg_stat_clr),
        .raw_ch1_data    (raw_ch1_data),
        .raw_ch2_data    (raw_ch2_data),
        .raw_valid       (raw_valid),
        .dec_ch1_data    (dec_ch1_data),
        .dec_ch2_data    (dec_ch2_data),
        .dec_valid       (dec_valid),
        .ch1_fifo_ovf    (st_ch1_fifo_ovf),
        .ch2_fifo_ovf    (st_ch2_fifo_ovf)
    );

    //--------------------------------------------------------------------------
    // 7. Parallel Trigger & Deep Capture Engine
    //--------------------------------------------------------------------------
    wire        dma1_cmd_start, dma2_cmd_start;
    wire [31:0] dma1_cmd_base_addr, dma2_cmd_base_addr;
    wire [23:0] dma1_cmd_num_beats, dma2_cmd_num_beats;
    wire [63:0] dma1_s_data, dma2_s_data;
    wire        dma1_s_valid, dma2_s_valid;
    wire        dma1_s_ready, dma2_s_ready;

    scope_trigger_acq #(
        .PRE_ADDR_W (10),
        .CLK_SYS_HZ (CLK_SYS_HZ)
    ) u_trigger_acq (
        .clk                (clk_sys),
        .rst_n              (dp_rst_n),
        .raw_ch1_data       (raw_ch1_data),
        .raw_ch2_data       (raw_ch2_data),
        .raw_valid          (raw_valid),
        .dec_ch1_data       (dec_ch1_data),
        .dec_ch2_data       (dec_ch2_data),
        .dec_valid          (dec_valid),
        .ext_trig_in        (ext_trig_in),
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
        .acq_state          (st_acq_state),
        .acq_triggered      (st_acq_triggered),
        .acq_done           (st_acq_done_pulse),
        .trig_sub_offset    (st_trig_sub_offset),
        .trig_freq_hz       (st_trig_freq_hz),
        .ch1_stat_min       (st_ch1_min),
        .ch1_stat_max       (st_ch1_max),
        .ch1_stat_avg       (st_ch1_avg),
        .ch2_stat_min       (st_ch2_min),
        .ch2_stat_max       (st_ch2_max),
        .ch2_stat_avg       (st_ch2_avg),
        .dma1_cmd_start     (dma1_cmd_start),
        .dma1_cmd_base_addr (dma1_cmd_base_addr),
        .dma1_cmd_num_beats (dma1_cmd_num_beats),
        .dma1_busy          (dma1_busy),
        .dma1_done          (dma1_done),
        .dma1_s_data        (dma1_s_data),
        .dma1_s_valid       (dma1_s_valid),
        .dma1_s_ready       (dma1_s_ready),
        .dma2_cmd_start     (dma2_cmd_start),
        .dma2_cmd_base_addr (dma2_cmd_base_addr),
        .dma2_cmd_num_beats (dma2_cmd_num_beats),
        .dma2_busy          (dma2_busy),
        .dma2_done          (dma2_done),
        .dma2_s_data        (dma2_s_data),
        .dma2_s_valid       (dma2_s_valid),
        .dma2_s_ready       (dma2_s_ready)
    );

    //--------------------------------------------------------------------------
    // 8. Dual 64-bit AXI4 Burst Writers -> PS S_AXI_HP0 (CH1) & S_AXI_HP1 (CH2)
    //--------------------------------------------------------------------------
    axi4_burst_writer #(
        .DATA_WIDTH    (64),
        .ADDR_WIDTH    (32),
        .FIFO_ADDR_W   (9),
        .MAX_BURST_LEN (16)
    ) u_dma_ch1 (
        .clk           (clk_sys),
        .rst_n         (dp_rst_n),
        .cmd_start     (dma1_cmd_start),
        .cmd_base_addr (dma1_cmd_base_addr),
        .cmd_num_beats (dma1_cmd_num_beats),
        .busy          (dma1_busy),
        .done          (dma1_done),
        .fifo_overflow (dma1_fifo_ovf),
        .beats_written (st_dma1_beats),
        .s_data        (dma1_s_data),
        .s_valid       (dma1_s_valid),
        .s_ready       (dma1_s_ready),
        .m_axi_awaddr  (m_axi_hp0_awaddr),
        .m_axi_awlen   (m_axi_hp0_awlen),
        .m_axi_awsize  (m_axi_hp0_awsize),
        .m_axi_awburst (m_axi_hp0_awburst),
        .m_axi_awcache (m_axi_hp0_awcache),
        .m_axi_awprot  (m_axi_hp0_awprot),
        .m_axi_awvalid (m_axi_hp0_awvalid),
        .m_axi_awready (m_axi_hp0_awready),
        .m_axi_wdata   (m_axi_hp0_wdata),
        .m_axi_wstrb   (m_axi_hp0_wstrb),
        .m_axi_wlast   (m_axi_hp0_wlast),
        .m_axi_wvalid  (m_axi_hp0_wvalid),
        .m_axi_wready  (m_axi_hp0_wready),
        .m_axi_bresp   (m_axi_hp0_bresp),
        .m_axi_bvalid  (m_axi_hp0_bvalid),
        .m_axi_bready  (m_axi_hp0_bready)
    );

    axi4_burst_writer #(
        .DATA_WIDTH    (64),
        .ADDR_WIDTH    (32),
        .FIFO_ADDR_W   (9),
        .MAX_BURST_LEN (16)
    ) u_dma_ch2 (
        .clk           (clk_sys),
        .rst_n         (dp_rst_n),
        .cmd_start     (dma2_cmd_start),
        .cmd_base_addr (dma2_cmd_base_addr),
        .cmd_num_beats (dma2_cmd_num_beats),
        .busy          (dma2_busy),
        .done          (dma2_done),
        .fifo_overflow (dma2_fifo_ovf),
        .beats_written (st_dma2_beats),
        .s_data        (dma2_s_data),
        .s_valid       (dma2_s_valid),
        .s_ready       (dma2_s_ready),
        .m_axi_awaddr  (m_axi_hp1_awaddr),
        .m_axi_awlen   (m_axi_hp1_awlen),
        .m_axi_awsize  (m_axi_hp1_awsize),
        .m_axi_awburst (m_axi_hp1_awburst),
        .m_axi_awcache (m_axi_hp1_awcache),
        .m_axi_awprot  (m_axi_hp1_awprot),
        .m_axi_awvalid (m_axi_hp1_awvalid),
        .m_axi_awready (m_axi_hp1_awready),
        .m_axi_wdata   (m_axi_hp1_wdata),
        .m_axi_wstrb   (m_axi_hp1_wstrb),
        .m_axi_wlast   (m_axi_hp1_wlast),
        .m_axi_wvalid  (m_axi_hp1_wvalid),
        .m_axi_wready  (m_axi_hp1_wready),
        .m_axi_bresp   (m_axi_hp1_bresp),
        .m_axi_bvalid  (m_axi_hp1_bvalid),
        .m_axi_bready  (m_axi_hp1_bready)
    );

endmodule
