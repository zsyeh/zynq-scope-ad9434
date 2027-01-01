`timescale 1ns / 1ps
//==============================================================================
// Module: axi_scope_ctrl
// Description:
//   AXI4-Lite slave control/status register file for the dual-channel AD9434
//   500 MSPS oscilloscope PL subsystem (attached to Zynq PS M_AXI_GP0).
//==============================================================================

module axi_scope_ctrl #(
    parameter [31:0] VERSION_ID = 32'h5343_0100, // "SC" v1.0.0
    parameter [31:0] BUILD_TS   = 32'h2027_0101
)(
    input  wire        s_axi_aclk,
    input  wire        s_axi_aresetn,

    // AXI4-Lite Slave Interface
    input  wire [11:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output reg         s_axi_awready,

    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output reg         s_axi_wready,

    output reg  [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,

    input  wire [11:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output reg         s_axi_arready,

    output reg  [31:0] s_axi_rdata,
    output reg  [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,

    // Interrupt output to PS IRQ_F2P
    output wire        irq_out,

    // Global controls
    output reg         cfg_soft_rst,
    output reg         cfg_clk_od0,       // Default 1 = 250 MSPS safe startup
    output reg         cfg_serdes_rst,
    (* max_fanout = 16 *) output reg cfg_signed_fmt,
    (* max_fanout = 16 *) output reg [1:0] cfg_ch_en,
    output reg         cfg_rf4_mode,
    output reg         cfg_stat_clr,

    // Global status inputs
    input  wire        st_fmc_prsnt_l,
    input  wire        st_idelayctrl_rdy,
    input  wire        st_ch1_clip,
    input  wire        st_ch2_clip,
    input  wire        st_ch1_fifo_ovf,
    input  wire        st_ch2_fifo_ovf,
    input  wire        st_dma1_fifo_ovf,
    input  wire        st_dma2_fifo_ovf,
    input  wire        st_ch1_pat_locked,
    input  wire        st_ch2_pat_locked,
    input  wire [2:0]  st_acq_state,
    input  wire        st_acq_triggered,
    input  wire        st_acq_done_pulse,
    input  wire [1:0]  st_trig_sub_offset,
    input  wire        st_dma1_busy,
    input  wire        st_dma2_busy,

    // AD9434 3-wire SPI control/status
    output reg         spi_start,
    output reg  [1:0]  spi_cs_sel,
    output reg         spi_rw,
    output reg         spi_auto_xfer,
    output reg  [12:0] spi_addr,
    output reg  [7:0]  spi_wdata,
    input  wire [7:0]  spi_rdata,
    input  wire        spi_busy,
    input  wire        spi_done,

    // IDELAYE2 dynamic tap load (CH1 & CH2, 12 bits each)
    output reg  [11:0] ch1_delay_ld,
    output reg  [11:0] ch2_delay_ld,
    output reg  [4:0]  delay_tap_in,
    input  wire [59:0] ch1_delay_tap_out,
    input  wire [59:0] ch2_delay_tap_out,

    // Pattern checker
    output reg  [1:0]  cfg_ch1_pat_mode,
    output reg  [1:0]  cfg_ch2_pat_mode,
    input  wire [31:0] st_ch1_pat_err,
    input  wire [31:0] st_ch2_pat_err,

    // Decimation / Trigger / Acquisition config
    output reg  [16:0] cfg_decim_ratio,
    output reg  [1:0]  cfg_decim_mode,
    output reg  [1:0]  cfg_trig_src,
    output reg  [1:0]  cfg_trig_edge,
    output reg         cfg_acq_arm,
    output reg         cfg_acq_abort,
    output reg         cfg_force_trig,
    output reg  [15:0] cfg_trig_level,
    output reg  [15:0] cfg_trig_hyst,
    output reg  [9:0]  cfg_pre_beats,
    output reg  [23:0] cfg_post_beats,
    output reg  [31:0] cfg_ch1_base_addr,
    output reg  [31:0] cfg_ch2_base_addr,
    output reg  [31:0] cfg_freq_gate_cycs,

    // Measurements & DMA counters
    input  wire [31:0] st_trig_freq_hz,
    input  wire [15:0] st_ch1_min,
    input  wire [15:0] st_ch1_max,
    input  wire [15:0] st_ch1_avg,
    input  wire [15:0] st_ch2_min,
    input  wire [15:0] st_ch2_max,
    input  wire [15:0] st_ch2_avg,
    input  wire [23:0] st_dma1_beats,
    input  wire [23:0] st_dma2_beats
);

    //--------------------------------------------------------------------------
    // Internal registers
    //--------------------------------------------------------------------------
    reg [1:0]  irq_en;
    reg [1:0]  irq_stat;
    reg        spi_done_sticky;
    reg [3:0]  idelay_bit_sel;
    reg        idelay_ch_sel;

    assign irq_out = |(irq_en & irq_stat);

    // Readback mux for selected IDELAYE2 lane
    wire [59:0] sel_tap_bus = idelay_ch_sel ? ch2_delay_tap_out : ch1_delay_tap_out;
    reg  [4:0]  sel_tap_val;
    always @(*) begin
        case (idelay_bit_sel)
            4'd0:  sel_tap_val = sel_tap_bus[4:0];
            4'd1:  sel_tap_val = sel_tap_bus[9:5];
            4'd2:  sel_tap_val = sel_tap_bus[14:10];
            4'd3:  sel_tap_val = sel_tap_bus[19:15];
            4'd4:  sel_tap_val = sel_tap_bus[24:20];
            4'd5:  sel_tap_val = sel_tap_bus[29:25];
            4'd6:  sel_tap_val = sel_tap_bus[34:30];
            4'd7:  sel_tap_val = sel_tap_bus[39:35];
            4'd8:  sel_tap_val = sel_tap_bus[44:40];
            4'd9:  sel_tap_val = sel_tap_bus[49:45];
            4'd10: sel_tap_val = sel_tap_bus[54:50];
            4'd11: sel_tap_val = sel_tap_bus[59:55];
            default: sel_tap_val = 5'd0;
        endcase
    end

    //--------------------------------------------------------------------------
    // AXI4-Lite Write Channel
    //--------------------------------------------------------------------------
    reg        aw_latched, w_latched;
    reg [11:0] aw_addr_r;
    reg [31:0] w_data_r;

    wire any_ovf = st_ch1_fifo_ovf | st_ch2_fifo_ovf | st_dma1_fifo_ovf | st_dma2_fifo_ovf;

    always @(posedge s_axi_aclk or negedge s_axi_aresetn) begin
        if (!s_axi_aresetn) begin
            s_axi_awready      <= 1'b0;
            s_axi_wready       <= 1'b0;
            s_axi_bvalid       <= 1'b0;
            s_axi_bresp        <= 2'b00;
            aw_latched         <= 1'b0;
            w_latched          <= 1'b0;
            aw_addr_r          <= 12'd0;
            w_data_r           <= 32'd0;

            cfg_soft_rst       <= 1'b0;
            cfg_clk_od0        <= 1'b1;   // Safe startup: 250 MSPS
            cfg_serdes_rst     <= 1'b0;
            cfg_signed_fmt     <= 1'b0;
            cfg_ch_en          <= 2'b11;
            cfg_rf4_mode       <= 1'b0;   // Default: 1 kHz cal square wave
            cfg_stat_clr       <= 1'b0;

            irq_en             <= 2'b00;
            irq_stat           <= 2'b00;

            spi_start          <= 1'b0;
            spi_cs_sel         <= 2'b01;
            spi_rw             <= 1'b0;
            spi_auto_xfer      <= 1'b1;
            spi_addr           <= 13'd0;
            spi_wdata          <= 8'd0;
            spi_done_sticky    <= 1'b0;

            ch1_delay_ld       <= 12'd0;
            ch2_delay_ld       <= 12'd0;
            delay_tap_in       <= 5'd0;
            idelay_bit_sel     <= 4'd0;
            idelay_ch_sel      <= 1'b0;

            cfg_ch1_pat_mode   <= 2'b00;
            cfg_ch2_pat_mode   <= 2'b00;

            cfg_decim_ratio    <= 17'd1;
            cfg_decim_mode     <= 2'd0;
            cfg_trig_src       <= 2'd0;
            cfg_trig_edge      <= 2'd0;
            cfg_acq_arm        <= 1'b0;
            cfg_acq_abort      <= 1'b0;
            cfg_force_trig     <= 1'b0;
            cfg_trig_level     <= 16'h0800; // Midscale in offset binary
            cfg_trig_hyst      <= 16'h0020;
            cfg_pre_beats      <= 10'd256;  // 1024 pre-trigger samples
            cfg_post_beats     <= 24'd1024; // 4096 post-trigger samples
            cfg_ch1_base_addr  <= 32'h1000_0000;
            cfg_ch2_base_addr  <= 32'h1400_0000;
            cfg_freq_gate_cycs <= 32'd0;
        end else begin
            // Default auto-clear single-cycle pulses
            cfg_stat_clr   <= 1'b0;
            spi_start      <= 1'b0;
            ch1_delay_ld   <= 12'd0;
            ch2_delay_ld   <= 12'd0;
            cfg_acq_arm    <= 1'b0;
            cfg_acq_abort  <= 1'b0;
            cfg_force_trig <= 1'b0;

            if (spi_done) spi_done_sticky <= 1'b1;
            if (st_acq_done_pulse) irq_stat[0] <= 1'b1;
            if (any_ovf)           irq_stat[1] <= 1'b1;

            // Accept AW
            if (!aw_latched && s_axi_awvalid && !s_axi_bvalid) begin
                s_axi_awready <= 1'b1;
                aw_latched    <= 1'b1;
                aw_addr_r     <= s_axi_awaddr;
            end else begin
                s_axi_awready <= 1'b0;
            end

            // Accept W
            if (!w_latched && s_axi_wvalid && !s_axi_bvalid) begin
                s_axi_wready <= 1'b1;
                w_latched    <= 1'b1;
                w_data_r     <= s_axi_wdata;
            end else begin
                s_axi_wready <= 1'b0;
            end

            // Execute register write when both AW and W latched
            if (aw_latched && w_latched && !s_axi_bvalid) begin
                aw_latched   <= 1'b0;
                w_latched    <= 1'b0;
                s_axi_bvalid <= 1'b1;
                s_axi_bresp  <= 2'b00;

                case (aw_addr_r[11:2])
                    10'h002: begin // 0x008 REG_GLOBAL_CTRL
                        cfg_soft_rst   <= w_data_r[0];
                        cfg_clk_od0    <= w_data_r[1];
                        cfg_serdes_rst <= w_data_r[2];
                        cfg_signed_fmt <= w_data_r[3];
                        cfg_ch_en      <= w_data_r[5:4];
                        cfg_rf4_mode   <= w_data_r[6];
                        cfg_stat_clr   <= w_data_r[7];
                    end
                    10'h004: begin // 0x010 REG_IRQ_EN
                        irq_en <= w_data_r[1:0];
                    end
                    10'h005: begin // 0x014 REG_IRQ_STAT (RW1C)
                        irq_stat <= irq_stat & (~w_data_r[1:0]);
                    end
                    10'h008: begin // 0x020 REG_SPI_CTRL
                        spi_addr      <= w_data_r[12:0];
                        spi_cs_sel    <= w_data_r[14:13];
                        spi_rw        <= w_data_r[15];
                        spi_wdata     <= w_data_r[23:16];
                        spi_auto_xfer <= w_data_r[24];
                        if (w_data_r[31] && !spi_busy) begin
                            spi_start       <= 1'b1;
                            spi_done_sticky <= 1'b0;
                        end
                    end
                    10'h00C: begin // 0x030 REG_IDELAY_CTRL
                        delay_tap_in   <= w_data_r[4:0];
                        idelay_bit_sel <= w_data_r[11:8];
                        idelay_ch_sel  <= w_data_r[12];
                        if (w_data_r[31]) begin
                            if (w_data_r[13]) begin // load_all
                                if (w_data_r[12]) ch2_delay_ld <= 12'hFFF;
                                else              ch1_delay_ld <= 12'hFFF;
                            end else if (w_data_r[11:8] < 4'd12) begin
                                if (w_data_r[12]) ch2_delay_ld <= (12'h001 << w_data_r[11:8]);
                                else              ch1_delay_ld <= (12'h001 << w_data_r[11:8]);
                            end
                        end
                    end
                    10'h00E: begin // 0x038 REG_PAT_CTRL
                        cfg_ch1_pat_mode <= w_data_r[1:0];
                        cfg_ch2_pat_mode <= w_data_r[3:2];
                    end
                    10'h014: begin // 0x050 REG_DECIM_CTRL
                        cfg_decim_ratio <= w_data_r[16:0];
                        cfg_decim_mode  <= w_data_r[19:18];
                    end
                    10'h015: begin // 0x054 REG_TRIG_CTRL
                        cfg_trig_src   <= w_data_r[1:0];
                        cfg_trig_edge  <= w_data_r[3:2];
                        cfg_acq_arm    <= w_data_r[8];
                        cfg_acq_abort  <= w_data_r[9];
                        cfg_force_trig <= w_data_r[10];
                    end
                    10'h016: begin // 0x058 REG_TRIG_LEVEL
                        cfg_trig_level <= w_data_r[15:0];
                        cfg_trig_hyst  <= w_data_r[31:16];
                    end
                    10'h017: begin // 0x05C REG_ACQ_PRE_BEATS
                        cfg_pre_beats <= w_data_r[9:0];
                    end
                    10'h018: begin // 0x060 REG_ACQ_POST_BEATS
                        cfg_post_beats <= w_data_r[23:0];
                    end
                    10'h019: begin // 0x064 REG_CH1_BASE_ADDR
                        cfg_ch1_base_addr <= w_data_r;
                    end
                    10'h01A: begin // 0x068 REG_CH2_BASE_ADDR
                        cfg_ch2_base_addr <= w_data_r;
                    end
                    10'h01B: begin // 0x06C REG_FREQ_GATE
                        cfg_freq_gate_cycs <= w_data_r;
                    end
                    default: ;
                endcase
            end

            if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end
        end
    end

    //--------------------------------------------------------------------------
    // AXI4-Lite Read Channel
    //--------------------------------------------------------------------------
    always @(posedge s_axi_aclk or negedge s_axi_aresetn) begin
        if (!s_axi_aresetn) begin
            s_axi_arready <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            s_axi_rresp   <= 2'b00;
            s_axi_rdata   <= 32'd0;
        end else begin
            if (!s_axi_rvalid && s_axi_arvalid) begin
                s_axi_arready <= 1'b1;
                s_axi_rvalid  <= 1'b1;
                s_axi_rresp   <= 2'b00;

                case (s_axi_araddr[11:2])
                    10'h000: s_axi_rdata <= VERSION_ID;
                    10'h001: s_axi_rdata <= BUILD_TS;
                    10'h002: s_axi_rdata <= {25'd0, cfg_rf4_mode, cfg_ch_en, cfg_signed_fmt,
                                             cfg_serdes_rst, cfg_clk_od0, cfg_soft_rst};
                    10'h003: s_axi_rdata <= {14'd0, st_dma2_busy, st_dma1_busy, st_trig_sub_offset,
                                             st_acq_triggered, st_acq_state,
                                             st_ch2_pat_locked, st_ch1_pat_locked,
                                             st_dma2_fifo_ovf, st_dma1_fifo_ovf,
                                             st_ch2_fifo_ovf, st_ch1_fifo_ovf,
                                             st_ch2_clip, st_ch1_clip,
                                             st_idelayctrl_rdy, st_fmc_prsnt_l};
                    10'h004: s_axi_rdata <= {30'd0, irq_en};
                    10'h005: s_axi_rdata <= {30'd0, irq_stat};
                    10'h008: s_axi_rdata <= {7'd0, spi_auto_xfer, spi_wdata, spi_rw, spi_cs_sel, spi_addr};
                    10'h009: s_axi_rdata <= {22'd0, spi_done_sticky, spi_busy, spi_rdata};
                    10'h00C: s_axi_rdata <= {19'd0, idelay_ch_sel, idelay_bit_sel, 3'd0, delay_tap_in};
                    10'h00D: s_axi_rdata <= {27'd0, sel_tap_val};
                    10'h00E: s_axi_rdata <= {28'd0, cfg_ch2_pat_mode, cfg_ch1_pat_mode};
                    10'h00F: s_axi_rdata <= st_ch1_pat_err;
                    10'h010: s_axi_rdata <= st_ch2_pat_err;
                    10'h014: s_axi_rdata <= {12'd0, cfg_decim_mode, 1'b0, cfg_decim_ratio};
                    10'h015: s_axi_rdata <= {28'd0, cfg_trig_edge, cfg_trig_src};
                    10'h016: s_axi_rdata <= {cfg_trig_hyst, cfg_trig_level};
                    10'h017: s_axi_rdata <= {22'd0, cfg_pre_beats};
                    10'h018: s_axi_rdata <= {8'd0, cfg_post_beats};
                    10'h019: s_axi_rdata <= cfg_ch1_base_addr;
                    10'h01A: s_axi_rdata <= cfg_ch2_base_addr;
                    10'h01B: s_axi_rdata <= cfg_freq_gate_cycs;
                    10'h01C: s_axi_rdata <= st_trig_freq_hz;
                    10'h01D: s_axi_rdata <= {st_ch1_max, st_ch1_min};
                    10'h01E: s_axi_rdata <= {16'd0, st_ch1_avg};
                    10'h01F: s_axi_rdata <= {st_ch2_max, st_ch2_min};
                    10'h020: s_axi_rdata <= {16'd0, st_ch2_avg};
                    10'h021: s_axi_rdata <= {8'd0, st_dma1_beats};
                    10'h022: s_axi_rdata <= {8'd0, st_dma2_beats};
                    default: s_axi_rdata <= 32'hDEAD_BEEF;
                endcase
            end else begin
                s_axi_arready <= 1'b0;
                if (s_axi_rvalid && s_axi_rready) begin
                    s_axi_rvalid <= 1'b0;
                end
            end
        end
    end

endmodule
