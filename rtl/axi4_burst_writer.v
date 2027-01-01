`timescale 1ns / 1ps
//==============================================================================
// Module: axi4_burst_writer
// Description:
//   Lightweight, high-throughput 64-bit AXI4 Master Write-Only Burst Engine
//   targeting Zynq-7000 S_AXI_HP0 / S_AXI_HP1 ports (up to 1.0-1.2 GB/s/port).
//   - Built-in 512 x 64-bit synchronous BRAM FIFO absorbs DDR3 latency.
//   - Issues 64-bit INCR bursts (up to MAX_BURST_LEN=16 beats = 128 bytes),
//     automatically splitting bursts at 4 KB AXI address boundaries.
//   - Supports separate start commands (used for Post-Trigger streaming and
//     Pre-Trigger BRAM flush to contiguous DDR3 memory).
//==============================================================================

module axi4_burst_writer #(
    parameter integer DATA_WIDTH    = 64,
    parameter integer ADDR_WIDTH    = 32,
    parameter integer FIFO_ADDR_W   = 9,   // 512 x 64-bit = 4 KB
    parameter integer MAX_BURST_LEN = 16   // 16 beats = 128 bytes per burst
)(
    input  wire                   clk,
    input  wire                   rst_n,

    // Control interface
    input  wire                   cmd_start,      // 1-cycle pulse to begin transfer
    input  wire [ADDR_WIDTH-1:0]  cmd_base_addr,  // Must be 8-byte aligned
    input  wire [23:0]            cmd_num_beats,  // Number of 64-bit beats to write
    output wire                   busy,
    output reg                    done,
    output reg                    fifo_overflow,
    output reg  [23:0]            beats_written,

    // Streaming data input (push interface)
    input  wire [DATA_WIDTH-1:0]  s_data,
    input  wire                   s_valid,
    output wire                   s_ready,

    // AXI4 Write Address Channel
    output reg  [ADDR_WIDTH-1:0]  m_axi_awaddr,
    output reg  [7:0]             m_axi_awlen,
    output wire [2:0]             m_axi_awsize,
    output wire [1:0]             m_axi_awburst,
    output wire [3:0]             m_axi_awcache,
    output wire [2:0]             m_axi_awprot,
    output reg                    m_axi_awvalid,
    input  wire                   m_axi_awready,

    // AXI4 Write Data Channel
    output wire [DATA_WIDTH-1:0]  m_axi_wdata,
    output wire [DATA_WIDTH/8-1:0] m_axi_wstrb,
    output wire                   m_axi_wlast,
    output reg                    m_axi_wvalid,
    input  wire                   m_axi_wready,

    // AXI4 Write Response Channel
    input  wire [1:0]             m_axi_bresp,
    input  wire                   m_axi_bvalid,
    output wire                   m_axi_bready
);

    localparam integer FIFO_DEPTH = (1 << FIFO_ADDR_W);

    assign m_axi_awsize  = 3'b011;     // 8 bytes (64-bit)
    assign m_axi_awburst = 2'b01;      // INCR
    assign m_axi_awcache = 4'b0011;    // Normal Non-cacheable Bufferable
    assign m_axi_awprot  = 3'b000;
    assign m_axi_wstrb   = 8'hFF;
    assign m_axi_bready  = 1'b1;

    //--------------------------------------------------------------------------
    // 1. Synchronous FWFT-style BRAM FIFO (512 x 64-bit)
    //--------------------------------------------------------------------------
    (* ram_style = "block" *)
    reg [DATA_WIDTH-1:0] fifo_mem [0:FIFO_DEPTH-1];

    reg [FIFO_ADDR_W:0] wr_ptr, rd_ptr;
    wire [FIFO_ADDR_W:0] fifo_count = wr_ptr - rd_ptr;
    wire fifo_full  = (fifo_count == FIFO_DEPTH);
    wire fifo_empty = (fifo_count == 0);

    assign s_ready = !fifo_full;

    wire fifo_push = s_valid && !fifo_full;
    wire fifo_pop;

    // Keep 1-entry output register for clean BRAM timing (FWFT)
    reg [DATA_WIDTH-1:0] out_reg;
    reg                  out_valid;
    wire                 need_load = (!out_valid) || (m_axi_wvalid && m_axi_wready);
    assign fifo_pop = need_load && !fifo_empty;

    always @(posedge clk) begin
        if (fifo_push)
            fifo_mem[wr_ptr[FIFO_ADDR_W-1:0]] <= s_data;
        if (fifo_pop)
            out_reg <= fifo_mem[rd_ptr[FIFO_ADDR_W-1:0]];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr        <= 0;
            rd_ptr        <= 0;
            out_valid     <= 1'b0;
            fifo_overflow <= 1'b0;
        end else begin
            if (cmd_start) begin
                fifo_overflow <= 1'b0;
            end else if (s_valid && fifo_full) begin
                fifo_overflow <= 1'b1;
            end

            if (fifo_push)
                wr_ptr <= wr_ptr + 1'b1;
            if (fifo_pop)
                rd_ptr <= rd_ptr + 1'b1;

            if (fifo_pop)
                out_valid <= 1'b1;
            else if (m_axi_wvalid && m_axi_wready)
                out_valid <= 1'b0;
        end
    end

    assign m_axi_wdata = out_reg;

    //--------------------------------------------------------------------------
    // 2. AXI4 Burst State Machine
    //--------------------------------------------------------------------------
    localparam [2:0] ST_IDLE      = 3'd0;
    localparam [2:0] ST_CALC      = 3'd1;
    localparam [2:0] ST_WAIT_FIFO = 3'd2;
    localparam [2:0] ST_AW        = 3'd3;
    localparam [2:0] ST_WDATA     = 3'd4;
    localparam [2:0] ST_WAIT_B    = 3'd5;

    reg [2:0]            state;
    reg [ADDR_WIDTH-1:0] cur_addr;
    reg [23:0]           rem_beats;
    reg [8:0]            req_beats_r;
    reg [7:0]            burst_len;      // beats - 1
    reg [8:0]            burst_rem;      // remaining beats in current burst
    reg [7:0]            outstanding_b;

    assign busy = (state != ST_IDLE);
    assign m_axi_wlast = (burst_rem == 9'd1);

    // Distance to next 4KB boundary in 8-byte beats: (4096 - addr[11:0]) / 8 = 512 - addr[11:3]
    wire [9:0] beats_to_4k = 10'd512 - {1'b0, cur_addr[11:3]};

    // Available data in FIFO + out_reg
    wire [FIFO_ADDR_W:0] avail_beats = fifo_count + (out_valid ? 1 : 0);

    reg [8:0] req_beats;
    always @(*) begin
        req_beats = MAX_BURST_LEN[8:0];
        if ((rem_beats[23:9] == 15'd0) && (rem_beats[8:0] < req_beats))
            req_beats = rem_beats[8:0];
        if ({1'b0, req_beats} > beats_to_4k)
            req_beats = beats_to_4k[8:0];
        if (req_beats == 9'd0)
            req_beats = 9'd1;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= ST_IDLE;
            cur_addr      <= {ADDR_WIDTH{1'b0}};
            rem_beats     <= 24'd0;
            req_beats_r   <= 9'd1;
            burst_len     <= 8'd0;
            burst_rem     <= 9'd0;
            outstanding_b <= 8'd0;
            beats_written <= 24'd0;
            done          <= 1'b0;
            m_axi_awaddr  <= {ADDR_WIDTH{1'b0}};
            m_axi_awlen   <= 8'd0;
            m_axi_awvalid <= 1'b0;
            m_axi_wvalid  <= 1'b0;
        end else begin
            done <= 1'b0;

            // Track outstanding write responses
            case ({(m_axi_awvalid && m_axi_awready), (m_axi_bvalid && m_axi_bready)})
                2'b10: outstanding_b <= outstanding_b + 8'd1;
                2'b01: outstanding_b <= outstanding_b - 8'd1;
                default: ;
            endcase

            case (state)
                ST_IDLE: begin
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid  <= 1'b0;
                    if (cmd_start) begin
                        cur_addr      <= {cmd_base_addr[ADDR_WIDTH-1:3], 3'b000};
                        rem_beats     <= cmd_num_beats;
                        beats_written <= 24'd0;
                        if (cmd_num_beats == 24'd0) begin
                            done  <= 1'b1;
                            state <= ST_IDLE;
                        end else begin
                            state <= ST_CALC;
                        end
                    end
                end

                ST_CALC: begin
                    if (rem_beats == 24'd0) begin
                        state <= ST_WAIT_B;
                    end else begin
                        req_beats_r <= req_beats;
                        state       <= ST_WAIT_FIFO;
                    end
                end

                ST_WAIT_FIFO: begin
                    if (avail_beats >= {1'b0, req_beats_r}) begin
                        m_axi_awaddr  <= cur_addr;
                        m_axi_awlen   <= req_beats_r[7:0] - 8'd1;
                        m_axi_awvalid <= 1'b1;
                        burst_len     <= req_beats_r[7:0] - 8'd1;
                        burst_rem     <= req_beats_r;
                        state         <= ST_AW;
                    end
                end

                ST_AW: begin
                    if (m_axi_awvalid && m_axi_awready) begin
                        m_axi_awvalid <= 1'b0;
                        m_axi_wvalid  <= out_valid;
                        state         <= ST_WDATA;
                    end
                end

                ST_WDATA: begin
                    if (!m_axi_wvalid && out_valid) begin
                        m_axi_wvalid <= 1'b1;
                    end else if (m_axi_wvalid && m_axi_wready) begin
                        beats_written <= beats_written + 24'd1;
                        cur_addr      <= cur_addr + 32'd8;
                        rem_beats     <= rem_beats - 24'd1;
                        if (burst_rem == 9'd1) begin
                            m_axi_wvalid <= 1'b0;
                            state        <= ST_CALC;
                        end else begin
                            burst_rem    <= burst_rem - 9'd1;
                            m_axi_wvalid <= !fifo_empty; // next word loaded by fifo_pop
                        end
                    end
                end

                ST_WAIT_B: begin
                    if (outstanding_b == 8'd0) begin
                        done  <= 1'b1;
                        state <= ST_IDLE;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
