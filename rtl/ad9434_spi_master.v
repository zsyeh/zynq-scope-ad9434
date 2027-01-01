`timescale 1ns / 1ps
//==============================================================================
// Module: ad9434_spi_master
// Description:
//   3-wire bidirectional SPI master for dual AD9434BCPZ-500 ADCs.
//   - 16-bit instruction header: {rw, 2'b00 (1-byte), addr[12:0]}
//   - 8-bit data byte (MSB first)
//   - SPI Mode 0 (SCLK idle low, drive on falling edge, sample on rising edge)
//   - Dual active-low chip selects (csb1, csb2) with broadcast write support
//   - Optional auto-transfer (writes 0x00FF = 0x01 after register writes)
//==============================================================================

module ad9434_spi_master #(
    parameter integer CLK_DIV = 16  // Half-period divider: SCLK = clk / (2*CLK_DIV)
)(
    input  wire        clk,
    input  wire        rst_n,

    // Command interface
    input  wire        start,
    input  wire [1:0]  cs_sel,      // bit0=CH1 (csb1), bit1=CH2 (csb2)
    input  wire        rw,          // 0=Write, 1=Read
    input  wire        auto_xfer,   // 1=Auto-append 0x00FF=0x01 after write
    input  wire [12:0] addr,
    input  wire [7:0]  wdata,
    output reg  [7:0]  rdata,
    output reg         busy,
    output reg         done,

    // Physical 3-wire SPI pins (connect sdio_* to IOBUF at top level)
    output reg         csb1,
    output reg         csb2,
    output reg         sclk,
    output reg         sdio_o,
    output reg         sdio_t,      // 1 = high-Z (input), 0 = output drive
    input  wire        sdio_i
);

    localparam [2:0] ST_IDLE       = 3'd0;
    localparam [2:0] ST_CS_SETUP   = 3'd1;
    localparam [2:0] ST_SHIFT_LOW  = 3'd2;
    localparam [2:0] ST_SHIFT_HIGH = 3'd3;
    localparam [2:0] ST_CS_HOLD    = 3'd4;
    localparam [2:0] ST_XFER_GAP   = 3'd5;

    reg [2:0]  state;
    reg [15:0] clk_cnt;
    reg [4:0]  bit_idx;       // 23 down to 0
    reg [23:0] shift_tx;
    reg [7:0]  shift_rx;
    reg        cur_rw;
    reg [1:0]  cur_cs;
    reg        pending_xfer;

    wire clk_tick = (clk_cnt == (CLK_DIV - 1));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= ST_IDLE;
            clk_cnt      <= 16'd0;
            bit_idx      <= 5'd0;
            shift_tx     <= 24'd0;
            shift_rx     <= 8'd0;
            cur_rw       <= 1'b0;
            cur_cs       <= 2'b00;
            pending_xfer <= 1'b0;
            rdata        <= 8'd0;
            busy         <= 1'b0;
            done         <= 1'b0;
            csb1         <= 1'b1;
            csb2         <= 1'b1;
            sclk         <= 1'b0;
            sdio_o       <= 1'b0;
            sdio_t       <= 1'b1;
        end else begin
            done <= 1'b0;

            case (state)
                ST_IDLE: begin
                    csb1    <= 1'b1;
                    csb2    <= 1'b1;
                    sclk    <= 1'b0;
                    sdio_t  <= 1'b1;
                    busy    <= 1'b0;
                    clk_cnt <= 16'd0;
                    if (start && (cs_sel != 2'b00)) begin
                        cur_cs       <= cs_sel;
                        cur_rw       <= rw;
                        shift_tx     <= {rw, 2'b00, addr, wdata};
                        shift_rx     <= 8'd0;
                        bit_idx      <= 5'd23;
                        pending_xfer <= (!rw) && auto_xfer && (addr != 13'h00FF);
                        busy         <= 1'b1;
                        // Assert CSB and drive MSB on SDIO
                        csb1         <= ~cs_sel[0];
                        csb2         <= ~cs_sel[1];
                        sdio_o       <= rw; // bit 23 is rw
                        sdio_t       <= 1'b0;
                        state        <= ST_CS_SETUP;
                    end
                end

                ST_CS_SETUP: begin
                    if (clk_tick) begin
                        clk_cnt <= 16'd0;
                        sclk    <= 1'b1;
                        state   <= ST_SHIFT_HIGH;
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                ST_SHIFT_HIGH: begin
                    // SCLK is high; sample on end of high phase (or right after rising edge)
                    if (clk_tick) begin
                        clk_cnt <= 16'd0;
                        sclk    <= 1'b0;
                        // Sample SDIO during read data phase (bits 7..0)
                        if (cur_rw && (bit_idx <= 5'd7)) begin
                            shift_rx <= {shift_rx[6:0], sdio_i};
                        end

                        if (bit_idx == 5'd0) begin
                            state <= ST_CS_HOLD;
                        end else begin
                            bit_idx <= bit_idx - 5'd1;
                            // Prepare next bit on falling edge of SCLK
                            if (cur_rw && (bit_idx == 5'd8)) begin
                                // Transitioning from header bit 8 to data bit 7 on read: release SDIO
                                sdio_t <= 1'b1;
                            end else if (!(cur_rw && (bit_idx <= 5'd8))) begin
                                sdio_t <= 1'b0;
                                sdio_o <= shift_tx[bit_idx - 5'd1];
                            end
                            state <= ST_SHIFT_LOW;
                        end
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                ST_SHIFT_LOW: begin
                    if (clk_tick) begin
                        clk_cnt <= 16'd0;
                        sclk    <= 1'b1;
                        state   <= ST_SHIFT_HIGH;
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                ST_CS_HOLD: begin
                    if (clk_tick) begin
                        clk_cnt <= 16'd0;
                        csb1    <= 1'b1;
                        csb2    <= 1'b1;
                        sdio_t  <= 1'b1;
                        if (cur_rw) begin
                            rdata <= shift_rx;
                        end
                        if (pending_xfer) begin
                            pending_xfer <= 1'b0;
                            state        <= ST_XFER_GAP;
                        end else begin
                            busy  <= 1'b0;
                            done  <= 1'b1;
                            state <= ST_IDLE;
                        end
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                ST_XFER_GAP: begin
                    // CSB high gap before auto-transfer 0x00FF = 0x01
                    if (clk_tick) begin
                        clk_cnt  <= 16'd0;
                        cur_rw   <= 1'b0;
                        shift_tx <= {1'b0, 2'b00, 13'h00FF, 8'h01};
                        bit_idx  <= 5'd23;
                        csb1     <= ~cur_cs[0];
                        csb2     <= ~cur_cs[1];
                        sdio_o   <= 1'b0; // bit 23 = 0 (write)
                        sdio_t   <= 1'b0;
                        state    <= ST_CS_SETUP;
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
