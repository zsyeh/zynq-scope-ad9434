`timescale 1ns / 1ps
//==============================================================================
// Module: system_top
// Description:
//   FPGA top-level module for the XAVIER-001 (XC7Z020-CLG484) + BTB-FMC Carrier
//   + Dual AD9434BCPZ-500 (adeh) 500 MSPS Digital Storage Oscilloscope.
//   Instantiates the Vivado Block Design (system_bd_wrapper) and scope_pl_top.
//==============================================================================

module system_top #(
    parameter [31:0] BUILD_TS = 32'h2027_0101
)(
    // Zynq PS Fixed IO & DDR3
    inout  wire [14:0] DDR_addr,
    inout  wire [2:0]  DDR_ba,
    inout  wire        DDR_cas_n,
    inout  wire        DDR_ck_n,
    inout  wire        DDR_ck_p,
    inout  wire        DDR_cke,
    inout  wire        DDR_cs_n,
    inout  wire [3:0]  DDR_dm,
    inout  wire [31:0] DDR_dq,
    inout  wire [3:0]  DDR_dqs_n,
    inout  wire [3:0]  DDR_dqs_p,
    inout  wire        DDR_odt,
    inout  wire        DDR_ras_n,
    inout  wire        DDR_reset_n,
    inout  wire        DDR_we_n,
    inout  wire        FIXED_IO_ddr_vrn,
    inout  wire        FIXED_IO_ddr_vrp,
    inout  wire [53:0] FIXED_IO_mio,
    inout  wire        FIXED_IO_ps_clk,
    inout  wire        FIXED_IO_ps_porb,
    inout  wire        FIXED_IO_ps_srstb,

    // CH1 AD9434 LVDS (Bank 34)
    input  wire        adi_dco_p,
    input  wire        adi_dco_n,
    input  wire [11:0] adci_d_p,
    input  wire [11:0] adci_d_n,

    // CH2 AD9434 LVDS (Bank 35)
    input  wire        adii_dco_p,
    input  wire        adii_dco_n,
    input  wire [11:0] adii_d_p,
    input  wire [11:0] adii_d_n,

    // FMC Control / SPI / Clock / Trigger (Bank 34)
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

    wire        pl_clk_125m;
    wire        pl_clk_200m;
    wire [0:0]  pl_rst_n;
    wire        scope_irq;

    // AXI4-Lite GP0 (PS -> PL)
    wire [31:0] m_axi_ctrl_awaddr;
    wire        m_axi_ctrl_awvalid;
    wire        m_axi_ctrl_awready;
    wire [31:0] m_axi_ctrl_wdata;
    wire [3:0]  m_axi_ctrl_wstrb;
    wire        m_axi_ctrl_wvalid;
    wire        m_axi_ctrl_wready;
    wire [1:0]  m_axi_ctrl_bresp;
    wire        m_axi_ctrl_bvalid;
    wire        m_axi_ctrl_bready;
    wire [31:0] m_axi_ctrl_araddr;
    wire        m_axi_ctrl_arvalid;
    wire        m_axi_ctrl_arready;
    wire [31:0] m_axi_ctrl_rdata;
    wire [1:0]  m_axi_ctrl_rresp;
    wire        m_axi_ctrl_rvalid;
    wire        m_axi_ctrl_rready;

    // AXI4 HP0 (PL CH1 -> PS DDR3)
    wire [31:0] s_axi_hp0_awaddr;
    wire [7:0]  s_axi_hp0_awlen;
    wire [2:0]  s_axi_hp0_awsize;
    wire [1:0]  s_axi_hp0_awburst;
    wire [3:0]  s_axi_hp0_awcache;
    wire [2:0]  s_axi_hp0_awprot;
    wire        s_axi_hp0_awvalid;
    wire        s_axi_hp0_awready;
    wire [63:0] s_axi_hp0_wdata;
    wire [7:0]  s_axi_hp0_wstrb;
    wire        s_axi_hp0_wlast;
    wire        s_axi_hp0_wvalid;
    wire        s_axi_hp0_wready;
    wire [1:0]  s_axi_hp0_bresp;
    wire        s_axi_hp0_bvalid;
    wire        s_axi_hp0_bready;

    // AXI4 HP1 (PL CH2 -> PS DDR3)
    wire [31:0] s_axi_hp1_awaddr;
    wire [7:0]  s_axi_hp1_awlen;
    wire [2:0]  s_axi_hp1_awsize;
    wire [1:0]  s_axi_hp1_awburst;
    wire [3:0]  s_axi_hp1_awcache;
    wire [2:0]  s_axi_hp1_awprot;
    wire        s_axi_hp1_awvalid;
    wire        s_axi_hp1_awready;
    wire [63:0] s_axi_hp1_wdata;
    wire [7:0]  s_axi_hp1_wstrb;
    wire        s_axi_hp1_wlast;
    wire        s_axi_hp1_wvalid;
    wire        s_axi_hp1_wready;
    wire [1:0]  s_axi_hp1_bresp;
    wire        s_axi_hp1_bvalid;
    wire        s_axi_hp1_bready;

    //--------------------------------------------------------------------------
    // Vivado Block Design Wrapper (Zynq7 PS + Interconnects + Resets)
    //--------------------------------------------------------------------------
    system_bd u_system_bd (
        .DDR_addr            (DDR_addr),
        .DDR_ba              (DDR_ba),
        .DDR_cas_n           (DDR_cas_n),
        .DDR_ck_n            (DDR_ck_n),
        .DDR_ck_p            (DDR_ck_p),
        .DDR_cke             (DDR_cke),
        .DDR_cs_n            (DDR_cs_n),
        .DDR_dm              (DDR_dm),
        .DDR_dq              (DDR_dq),
        .DDR_dqs_n           (DDR_dqs_n),
        .DDR_dqs_p           (DDR_dqs_p),
        .DDR_odt             (DDR_odt),
        .DDR_ras_n           (DDR_ras_n),
        .DDR_reset_n         (DDR_reset_n),
        .DDR_we_n            (DDR_we_n),
        .FIXED_IO_ddr_vrn    (FIXED_IO_ddr_vrn),
        .FIXED_IO_ddr_vrp    (FIXED_IO_ddr_vrp),
        .FIXED_IO_mio        (FIXED_IO_mio),
        .FIXED_IO_ps_clk     (FIXED_IO_ps_clk),
        .FIXED_IO_ps_porb    (FIXED_IO_ps_porb),
        .FIXED_IO_ps_srstb   (FIXED_IO_ps_srstb),

        .pl_clk_125m         (pl_clk_125m),
        .pl_clk_200m         (pl_clk_200m),
        .pl_rst_n            (pl_rst_n),
        .irq_f2p             (scope_irq),

        .M_AXI_CTRL_awaddr   (m_axi_ctrl_awaddr),
        .M_AXI_CTRL_awprot   (),
        .M_AXI_CTRL_awvalid  (m_axi_ctrl_awvalid),
        .M_AXI_CTRL_awready  (m_axi_ctrl_awready),
        .M_AXI_CTRL_wdata    (m_axi_ctrl_wdata),
        .M_AXI_CTRL_wstrb    (m_axi_ctrl_wstrb),
        .M_AXI_CTRL_wvalid   (m_axi_ctrl_wvalid),
        .M_AXI_CTRL_wready   (m_axi_ctrl_wready),
        .M_AXI_CTRL_bresp    (m_axi_ctrl_bresp),
        .M_AXI_CTRL_bvalid   (m_axi_ctrl_bvalid),
        .M_AXI_CTRL_bready   (m_axi_ctrl_bready),
        .M_AXI_CTRL_araddr   (m_axi_ctrl_araddr),
        .M_AXI_CTRL_arprot   (),
        .M_AXI_CTRL_arvalid  (m_axi_ctrl_arvalid),
        .M_AXI_CTRL_arready  (m_axi_ctrl_arready),
        .M_AXI_CTRL_rdata    (m_axi_ctrl_rdata),
        .M_AXI_CTRL_rresp    (m_axi_ctrl_rresp),
        .M_AXI_CTRL_rvalid   (m_axi_ctrl_rvalid),
        .M_AXI_CTRL_rready   (m_axi_ctrl_rready),

        // S_AXI_HP0 (write-only master connected)
        .S_AXI_HP0_awaddr    (s_axi_hp0_awaddr),
        .S_AXI_HP0_awlen     (s_axi_hp0_awlen),
        .S_AXI_HP0_awsize    (s_axi_hp0_awsize),
        .S_AXI_HP0_awburst   (s_axi_hp0_awburst),
        .S_AXI_HP0_awlock    (1'b0),
        .S_AXI_HP0_awcache   (s_axi_hp0_awcache),
        .S_AXI_HP0_awprot    (s_axi_hp0_awprot),
        .S_AXI_HP0_awqos     (4'd0),
        .S_AXI_HP0_awvalid   (s_axi_hp0_awvalid),
        .S_AXI_HP0_awready   (s_axi_hp0_awready),
        .S_AXI_HP0_wdata     (s_axi_hp0_wdata),
        .S_AXI_HP0_wstrb     (s_axi_hp0_wstrb),
        .S_AXI_HP0_wlast     (s_axi_hp0_wlast),
        .S_AXI_HP0_wvalid    (s_axi_hp0_wvalid),
        .S_AXI_HP0_wready    (s_axi_hp0_wready),
        .S_AXI_HP0_bresp     (s_axi_hp0_bresp),
        .S_AXI_HP0_bvalid    (s_axi_hp0_bvalid),
        .S_AXI_HP0_bready    (s_axi_hp0_bready),
        .S_AXI_HP0_araddr    (32'd0),
        .S_AXI_HP0_arlen     (8'd0),
        .S_AXI_HP0_arsize    (3'b011),
        .S_AXI_HP0_arburst   (2'b01),
        .S_AXI_HP0_arlock    (1'b0),
        .S_AXI_HP0_arcache   (4'b0011),
        .S_AXI_HP0_arprot    (3'b000),
        .S_AXI_HP0_arqos     (4'd0),
        .S_AXI_HP0_arvalid   (1'b0),
        .S_AXI_HP0_arready   (),
        .S_AXI_HP0_rdata     (),
        .S_AXI_HP0_rresp     (),
        .S_AXI_HP0_rlast     (),
        .S_AXI_HP0_rvalid    (),
        .S_AXI_HP0_rready    (1'b1),

        // S_AXI_HP1 (write-only master connected)
        .S_AXI_HP1_awaddr    (s_axi_hp1_awaddr),
        .S_AXI_HP1_awlen     (s_axi_hp1_awlen),
        .S_AXI_HP1_awsize    (s_axi_hp1_awsize),
        .S_AXI_HP1_awburst   (s_axi_hp1_awburst),
        .S_AXI_HP1_awlock    (1'b0),
        .S_AXI_HP1_awcache   (s_axi_hp1_awcache),
        .S_AXI_HP1_awprot    (s_axi_hp1_awprot),
        .S_AXI_HP1_awqos     (4'd0),
        .S_AXI_HP1_awvalid   (s_axi_hp1_awvalid),
        .S_AXI_HP1_awready   (s_axi_hp1_awready),
        .S_AXI_HP1_wdata     (s_axi_hp1_wdata),
        .S_AXI_HP1_wstrb     (s_axi_hp1_wstrb),
        .S_AXI_HP1_wlast     (s_axi_hp1_wlast),
        .S_AXI_HP1_wvalid    (s_axi_hp1_wvalid),
        .S_AXI_HP1_wready    (s_axi_hp1_wready),
        .S_AXI_HP1_bresp     (s_axi_hp1_bresp),
        .S_AXI_HP1_bvalid    (s_axi_hp1_bvalid),
        .S_AXI_HP1_bready    (s_axi_hp1_bready),
        .S_AXI_HP1_araddr    (32'd0),
        .S_AXI_HP1_arlen     (8'd0),
        .S_AXI_HP1_arsize    (3'b011),
        .S_AXI_HP1_arburst   (2'b01),
        .S_AXI_HP1_arlock    (1'b0),
        .S_AXI_HP1_arcache   (4'b0011),
        .S_AXI_HP1_arprot    (3'b000),
        .S_AXI_HP1_arqos     (4'd0),
        .S_AXI_HP1_arvalid   (1'b0),
        .S_AXI_HP1_arready   (),
        .S_AXI_HP1_rdata     (),
        .S_AXI_HP1_rresp     (),
        .S_AXI_HP1_rlast     (),
        .S_AXI_HP1_rvalid    (),
        .S_AXI_HP1_rready    (1'b1)
    );

    //--------------------------------------------------------------------------
    // Oscilloscope PL Subsystem
    //--------------------------------------------------------------------------
    scope_pl_top #(
        .BUILD_TS   (BUILD_TS),
        .CLK_SYS_HZ (125_000_000)
    ) u_scope_pl (
        .clk_sys            (pl_clk_125m),
        .rst_sys_n          (pl_rst_n[0]),
        .refclk_200m        (pl_clk_200m),
        .irq_out            (scope_irq),

        .s_axi_awaddr       (m_axi_ctrl_awaddr[11:0]),
        .s_axi_awvalid      (m_axi_ctrl_awvalid),
        .s_axi_awready      (m_axi_ctrl_awready),
        .s_axi_wdata        (m_axi_ctrl_wdata),
        .s_axi_wstrb        (m_axi_ctrl_wstrb),
        .s_axi_wvalid       (m_axi_ctrl_wvalid),
        .s_axi_wready       (m_axi_ctrl_wready),
        .s_axi_bresp        (m_axi_ctrl_bresp),
        .s_axi_bvalid       (m_axi_ctrl_bvalid),
        .s_axi_bready       (m_axi_ctrl_bready),
        .s_axi_araddr       (m_axi_ctrl_araddr[11:0]),
        .s_axi_arvalid      (m_axi_ctrl_arvalid),
        .s_axi_arready      (m_axi_ctrl_arready),
        .s_axi_rdata        (m_axi_ctrl_rdata),
        .s_axi_rresp        (m_axi_ctrl_rresp),
        .s_axi_rvalid       (m_axi_ctrl_rvalid),
        .s_axi_rready       (m_axi_ctrl_rready),

        .m_axi_hp0_awaddr   (s_axi_hp0_awaddr),
        .m_axi_hp0_awlen    (s_axi_hp0_awlen),
        .m_axi_hp0_awsize   (s_axi_hp0_awsize),
        .m_axi_hp0_awburst  (s_axi_hp0_awburst),
        .m_axi_hp0_awcache  (s_axi_hp0_awcache),
        .m_axi_hp0_awprot   (s_axi_hp0_awprot),
        .m_axi_hp0_awvalid  (s_axi_hp0_awvalid),
        .m_axi_hp0_awready  (s_axi_hp0_awready),
        .m_axi_hp0_wdata    (s_axi_hp0_wdata),
        .m_axi_hp0_wstrb    (s_axi_hp0_wstrb),
        .m_axi_hp0_wlast    (s_axi_hp0_wlast),
        .m_axi_hp0_wvalid   (s_axi_hp0_wvalid),
        .m_axi_hp0_wready   (s_axi_hp0_wready),
        .m_axi_hp0_bresp    (s_axi_hp0_bresp),
        .m_axi_hp0_bvalid   (s_axi_hp0_bvalid),
        .m_axi_hp0_bready   (s_axi_hp0_bready),

        .m_axi_hp1_awaddr   (s_axi_hp1_awaddr),
        .m_axi_hp1_awlen    (s_axi_hp1_awlen),
        .m_axi_hp1_awsize   (s_axi_hp1_awsize),
        .m_axi_hp1_awburst  (s_axi_hp1_awburst),
        .m_axi_hp1_awcache  (s_axi_hp1_awcache),
        .m_axi_hp1_awprot   (s_axi_hp1_awprot),
        .m_axi_hp1_awvalid  (s_axi_hp1_awvalid),
        .m_axi_hp1_awready  (s_axi_hp1_awready),
        .m_axi_hp1_wdata    (s_axi_hp1_wdata),
        .m_axi_hp1_wstrb    (s_axi_hp1_wstrb),
        .m_axi_hp1_wlast    (s_axi_hp1_wlast),
        .m_axi_hp1_wvalid   (s_axi_hp1_wvalid),
        .m_axi_hp1_wready   (s_axi_hp1_wready),
        .m_axi_hp1_bresp    (s_axi_hp1_bresp),
        .m_axi_hp1_bvalid   (s_axi_hp1_bvalid),
        .m_axi_hp1_bready   (s_axi_hp1_bready),

        .adi_dco_p          (adi_dco_p),
        .adi_dco_n          (adi_dco_n),
        .adci_d_p           (adci_d_p),
        .adci_d_n           (adci_d_n),
        .adii_dco_p         (adii_dco_p),
        .adii_dco_n         (adii_dco_n),
        .adii_d_p           (adii_d_p),
        .adii_d_n           (adii_d_n),
        .clk_od0            (clk_od0),
        .fmc_csb1           (fmc_csb1),
        .fmc_csb2           (fmc_csb2),
        .ada_sck            (ada_sck),
        .ada_sdio           (ada_sdio),
        .fmc_prsnt_m2c_l    (fmc_prsnt_m2c_l),
        .fmc_scl            (fmc_scl),
        .fmc_sda            (fmc_sda),
        .ext_trig_in        (ext_trig_in),
        .cal_trig_out       (cal_trig_out)
    );

endmodule
