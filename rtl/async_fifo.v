`timescale 1ns / 1ps
//==============================================================================
// Module: async_fifo
// Description:
//   Standard Gray-code dual-clock asynchronous FIFO with FWFT-style or
//   registered read output and ASYNC_REG attributes for Vivado CDC closure.
//==============================================================================

module async_fifo #(
    parameter integer DATA_WIDTH = 64,
    parameter integer ADDR_WIDTH = 9   // Depth = 2^ADDR_WIDTH (default 512)
)(
    // Write clock domain
    input  wire                  wr_clk,
    input  wire                  wr_rst_n,
    input  wire                  wr_en,
    input  wire [DATA_WIDTH-1:0] wr_data,
    output wire                  wr_full,
    output reg                   wr_overflow,

    // Read clock domain
    input  wire                  rd_clk,
    input  wire                  rd_rst_n,
    input  wire                  rd_en,
    output reg  [DATA_WIDTH-1:0] rd_data,
    output reg                   rd_valid,
    output wire                  rd_empty
);

    localparam integer DEPTH = (1 << ADDR_WIDTH);

    (* ram_style = "block" *)
    reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];

    // Write pointers
    reg  [ADDR_WIDTH:0] wr_bin, wr_gray;
    wire [ADDR_WIDTH:0] wr_bin_next  = wr_bin + ((wr_en && !wr_full) ? {{ADDR_WIDTH{1'b0}}, 1'b1} : {(ADDR_WIDTH+1){1'b0}});
    wire [ADDR_WIDTH:0] wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;

    // Read pointers
    reg  [ADDR_WIDTH:0] rd_bin, rd_gray;
    wire [ADDR_WIDTH:0] rd_bin_next  = rd_bin + ((rd_en && !rd_empty) ? {{ADDR_WIDTH{1'b0}}, 1'b1} : {(ADDR_WIDTH+1){1'b0}});
    wire [ADDR_WIDTH:0] rd_gray_next = (rd_bin_next >> 1) ^ rd_bin_next;

    // Cross-domain Gray synchronizers
    (* ASYNC_REG = "TRUE" *) reg [ADDR_WIDTH:0] rd_gray_sync1, rd_gray_sync2;
    (* ASYNC_REG = "TRUE" *) reg [ADDR_WIDTH:0] wr_gray_sync1, wr_gray_sync2;

    // Full / Empty flags
    assign wr_full  = (wr_gray == {~rd_gray_sync2[ADDR_WIDTH:ADDR_WIDTH-1], rd_gray_sync2[ADDR_WIDTH-2:0]});
    assign rd_empty = (rd_gray == wr_gray_sync2);

    // Write domain
    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            wr_bin        <= {(ADDR_WIDTH+1){1'b0}};
            wr_gray       <= {(ADDR_WIDTH+1){1'b0}};
            rd_gray_sync1 <= {(ADDR_WIDTH+1){1'b0}};
            rd_gray_sync2 <= {(ADDR_WIDTH+1){1'b0}};
            wr_overflow   <= 1'b0;
        end else begin
            rd_gray_sync1 <= rd_gray;
            rd_gray_sync2 <= rd_gray_sync1;
            wr_bin        <= wr_bin_next;
            wr_gray       <= wr_gray_next;
            if (wr_en && wr_full) begin
                wr_overflow <= 1'b1;
            end
        end
    end

    always @(posedge wr_clk) begin
        if (wr_en && !wr_full) begin
            mem[wr_bin[ADDR_WIDTH-1:0]] <= wr_data;
        end
    end

    // Read domain (2-stage registered output enables BRAM DOA_REG for high Fmax)
    reg [DATA_WIDTH-1:0] rd_data_i;
    reg                  rd_valid_i;

    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            rd_bin        <= {(ADDR_WIDTH+1){1'b0}};
            rd_gray       <= {(ADDR_WIDTH+1){1'b0}};
            wr_gray_sync1 <= {(ADDR_WIDTH+1){1'b0}};
            wr_gray_sync2 <= {(ADDR_WIDTH+1){1'b0}};
            rd_valid_i    <= 1'b0;
            rd_valid      <= 1'b0;
        end else begin
            wr_gray_sync1 <= wr_gray;
            wr_gray_sync2 <= wr_gray_sync1;
            rd_bin        <= rd_bin_next;
            rd_gray       <= rd_gray_next;
            rd_valid_i    <= (rd_en && !rd_empty);
            rd_valid      <= rd_valid_i;
        end
    end

    always @(posedge rd_clk) begin
        if (rd_en && !rd_empty) begin
            rd_data_i <= mem[rd_bin[ADDR_WIDTH-1:0]];
        end
        rd_data <= rd_data_i;
    end

endmodule
