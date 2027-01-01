`timescale 1ns / 1ps
//==============================================================================
// Module: scope_trigger_acq
// Description:
//   Zero-miss 4-sample/cycle parallel trigger engine + Pre/Post-Trigger deep
//   memory acquisition controller + frequency counter + live stats + RF4
//   1 kHz probe-compensation / trigger-sync generator.
//
//   Contiguous DDR3 Capture Architecture (zero-contention at 500 MSPS/ch):
//     1. PRE_FILL & WAIT_TRIG: Incoming decimated 64-bit words fill on-chip
//        BRAM Pre-Trigger ring buffers (up to 1024 beats = 4096 samples/ch).
//     2. On Trigger: Pre-BRAM freezes; live Post-Trigger beats stream directly
//        into CH1/CH2 AXI4 Burst Writers at (base_addr + pre_beats * 8).
//     3. After Post-Trigger completes: FLUSH_PRE drains frozen Pre-BRAM in
//        chronological order into AXI4 Burst Writers at base_addr.
//     4. Result in DDR3: contiguous [Pre-Trigger | Post-Trigger] waveform!
//==============================================================================

module scope_trigger_acq #(
    parameter integer PRE_ADDR_W   = 10,          // 1024 beats = 4096 samples/ch
    parameter integer CLK_SYS_HZ   = 125_000_000  // 125 MHz PL system clock
)(
    input  wire        clk,
    input  wire        rst_n,

    // Raw full-rate 4-sample/cycle streams (for zero-miss triggering & stats)
    input  wire [63:0] raw_ch1_data,
    input  wire [63:0] raw_ch2_data,
    input  wire        raw_valid,

    // Decimated 4-sample/cycle streams (for capture into BRAM/DDR3)
    input  wire [63:0] dec_ch1_data,
    input  wire [63:0] dec_ch2_data,
    input  wire        dec_valid,

    // External SMA trigger input (RF3)
    input  wire        ext_trig_in,

    // RF4 SMA output (1 kHz cal square wave or trigger sync pulse)
    output reg         cal_trig_out,

    // Acquisition control registers
    input  wire        cfg_acq_arm,        // 1-cycle pulse to arm capture
    input  wire        cfg_acq_abort,      // 1-cycle pulse to abort
    input  wire        cfg_force_trig,     // 1-cycle pulse for software/Auto trigger
    input  wire [1:0]  cfg_ch_en,          // bit0=CH1, bit1=CH2
    input  wire        cfg_signed_fmt,     // 0=offset binary, 1=signed 2's comp
    input  wire [1:0]  cfg_trig_src,       // 0=CH1, 1=CH2, 2=EXT(RF3), 3=AUTO
    input  wire [1:0]  cfg_trig_edge,      // 0=Rising, 1=Falling, 2=Both
    input  wire [15:0] cfg_trig_level,     // Trigger threshold
    input  wire [15:0] cfg_trig_hyst,      // Trigger hysteresis (unsigned magnitude)
    input  wire [9:0]  cfg_pre_beats,      // Pre-trigger depth in 64-bit beats (0..1023)
    input  wire [23:0] cfg_post_beats,     // Post-trigger depth in 64-bit beats (1..4M)
    input  wire [31:0] cfg_ch1_base_addr,  // DDR3 base address for CH1
    input  wire [31:0] cfg_ch2_base_addr,  // DDR3 base address for CH2
    input  wire        cfg_rf4_mode,       // 0=1kHz cal square wave, 1=trigger sync out
    input  wire [31:0] cfg_freq_gate_cycs, // Gate cycles for freq counter (0 -> CLK_SYS_HZ)

    // Status outputs
    output wire [2:0]  acq_state,
    output reg         acq_triggered,
    output reg         acq_done,           // 1-cycle pulse on capture completion
    output reg  [1:0]  trig_sub_offset,    // Exact sub-sample index 0..3 of trigger
    output reg  [31:0] trig_freq_hz,       // Measured trigger frequency (edges per gate)
    output reg  [15:0] ch1_stat_min,
    output reg  [15:0] ch1_stat_max,
    output reg  [15:0] ch1_stat_avg,
    output reg  [15:0] ch2_stat_min,
    output reg  [15:0] ch2_stat_max,
    output reg  [15:0] ch2_stat_avg,

    // Interface to CH1 AXI4 Burst Writer
    output reg         dma1_cmd_start,
    output reg  [31:0] dma1_cmd_base_addr,
    output reg  [23:0] dma1_cmd_num_beats,
    input  wire        dma1_busy,
    input  wire        dma1_done,
    output reg  [63:0] dma1_s_data,
    output reg         dma1_s_valid,
    input  wire        dma1_s_ready,

    // Interface to CH2 AXI4 Burst Writer
    output reg         dma2_cmd_start,
    output reg  [31:0] dma2_cmd_base_addr,
    output reg  [23:0] dma2_cmd_num_beats,
    input  wire        dma2_busy,
    input  wire        dma2_done,
    output reg  [63:0] dma2_s_data,
    output reg         dma2_s_valid,
    input  wire        dma2_s_ready
);

    localparam integer PRE_DEPTH = (1 << PRE_ADDR_W);

    //--------------------------------------------------------------------------
    // 1. External Trigger Synchronizer
    //--------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [2:0] ext_sync;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) ext_sync <= 3'b000;
        else        ext_sync <= {ext_sync[1:0], ext_trig_in};
    end
    wire ext_rise = (ext_sync[2:1] == 2'b01);
    wire ext_fall = (ext_sync[2:1] == 2'b10);

    //--------------------------------------------------------------------------
    // 2. Parallel 4-Sample/Cycle Edge Trigger with Hysteresis
    //--------------------------------------------------------------------------
    wire [63:0] trig_bus = (cfg_trig_src == 2'd1) ? raw_ch2_data : raw_ch1_data;
    wire [15:0] ts0 = trig_bus[15:0];
    wire [15:0] ts1 = trig_bus[31:16];
    wire [15:0] ts2 = trig_bus[47:32];
    wire [15:0] ts3 = trig_bus[63:48];

    // Pre-register thresholds with hysteresis (removes adder carry chain from critical path)
    reg signed [16:0] lvl_s, th_lo_s, th_hi_s;
    reg        [16:0] lvl_u, th_lo_u, th_hi_u;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lvl_s   <= 17'sd0; th_lo_s <= 17'sd0; th_hi_s <= 17'sd0;
            lvl_u   <= 17'd0;  th_lo_u <= 17'd0;  th_hi_u <= 17'd0;
        end else begin
            lvl_s   <= $signed({cfg_trig_level[15], cfg_trig_level});
            th_lo_s <= $signed({cfg_trig_level[15], cfg_trig_level}) - $signed({1'b0, cfg_trig_hyst});
            th_hi_s <= $signed({cfg_trig_level[15], cfg_trig_level}) + $signed({1'b0, cfg_trig_hyst});
            lvl_u   <= {1'b0, cfg_trig_level};
            th_lo_u <= ({1'b0, cfg_trig_level} > {1'b0, cfg_trig_hyst}) ?
                       ({1'b0, cfg_trig_level} - {1'b0, cfg_trig_hyst}) : 17'd0;
            th_hi_u <= {1'b0, cfg_trig_level} + {1'b0, cfg_trig_hyst};
        end
    end

    function cmp_ge;
        input [15:0] val;
        input        is_signed;
        input signed [16:0] thr_s;
        input [16:0] thr_u;
        begin
            if (is_signed) cmp_ge = ($signed({val[15], val}) >= thr_s);
            else           cmp_ge = ({1'b0, val} >= thr_u);
        end
    endfunction

    function cmp_le;
        input [15:0] val;
        input        is_signed;
        input signed [16:0] thr_s;
        input [16:0] thr_u;
        begin
            if (is_signed) cmp_le = ($signed({val[15], val}) <= thr_s);
            else           cmp_le = ({1'b0, val} <= thr_u);
        end
    endfunction

    // Stage-1 registered 4-sample parallel threshold comparators (breaks 18-level critical path for -1 speed grade)
    reg [3:0] cmp_ge_lvl_r, cmp_le_lvl_r, cmp_le_lo_r, cmp_ge_hi_r;
    reg       cmp_valid_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cmp_ge_lvl_r <= 4'd0;
            cmp_le_lvl_r <= 4'd0;
            cmp_le_lo_r  <= 4'd0;
            cmp_ge_hi_r  <= 4'd0;
            cmp_valid_r  <= 1'b0;
        end else begin
            cmp_valid_r <= raw_valid;
            cmp_ge_lvl_r[0] <= cmp_ge(ts0, cfg_signed_fmt, lvl_s, lvl_u);
            cmp_ge_lvl_r[1] <= cmp_ge(ts1, cfg_signed_fmt, lvl_s, lvl_u);
            cmp_ge_lvl_r[2] <= cmp_ge(ts2, cfg_signed_fmt, lvl_s, lvl_u);
            cmp_ge_lvl_r[3] <= cmp_ge(ts3, cfg_signed_fmt, lvl_s, lvl_u);

            cmp_le_lvl_r[0] <= cmp_le(ts0, cfg_signed_fmt, lvl_s, lvl_u);
            cmp_le_lvl_r[1] <= cmp_le(ts1, cfg_signed_fmt, lvl_s, lvl_u);
            cmp_le_lvl_r[2] <= cmp_le(ts2, cfg_signed_fmt, lvl_s, lvl_u);
            cmp_le_lvl_r[3] <= cmp_le(ts3, cfg_signed_fmt, lvl_s, lvl_u);

            cmp_le_lo_r[0]  <= cmp_le(ts0, cfg_signed_fmt, th_lo_s, th_lo_u);
            cmp_le_lo_r[1]  <= cmp_le(ts1, cfg_signed_fmt, th_lo_s, th_lo_u);
            cmp_le_lo_r[2]  <= cmp_le(ts2, cfg_signed_fmt, th_lo_s, th_lo_u);
            cmp_le_lo_r[3]  <= cmp_le(ts3, cfg_signed_fmt, th_lo_s, th_lo_u);

            cmp_ge_hi_r[0]  <= cmp_ge(ts0, cfg_signed_fmt, th_hi_s, th_hi_u);
            cmp_ge_hi_r[1]  <= cmp_ge(ts1, cfg_signed_fmt, th_hi_s, th_hi_u);
            cmp_ge_hi_r[2]  <= cmp_ge(ts2, cfg_signed_fmt, th_hi_s, th_hi_u);
            cmp_ge_hi_r[3]  <= cmp_ge(ts3, cfg_signed_fmt, th_hi_s, th_hi_u);
        end
    end

    // Stage-2 boolean hysteresis arming state across 4 sub-samples
    reg arm_rise_r, arm_fall_r;

    reg        par_trig_hit;
    reg [1:0]  par_trig_pos;
    reg        next_arm_rise, next_arm_fall;

    integer    i;
    reg        r_hit, f_hit;
    reg        a_r, a_f;

    always @(*) begin
        a_r          = arm_rise_r;
        a_f          = arm_fall_r;
        par_trig_hit = 1'b0;
        par_trig_pos = 2'd0;

        for (i = 0; i < 4; i = i + 1) begin
            if (cmp_le_lo_r[i]) a_r = 1'b1;
            if (cmp_ge_hi_r[i]) a_f = 1'b1;

            r_hit = a_r && cmp_ge_lvl_r[i];
            f_hit = a_f && cmp_le_lvl_r[i];

            if (r_hit) a_r = 1'b0;
            if (f_hit) a_f = 1'b0;

            if (!par_trig_hit) begin
                if (((cfg_trig_edge == 2'd0) && r_hit) ||
                    ((cfg_trig_edge == 2'd1) && f_hit) ||
                    ((cfg_trig_edge == 2'd2) && (r_hit || f_hit))) begin
                    par_trig_hit = 1'b1;
                    par_trig_pos = i[1:0];
                end
            end
        end

        next_arm_rise = a_r;
        next_arm_fall = a_f;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            arm_rise_r <= 1'b0;
            arm_fall_r <= 1'b0;
        end else if (cmp_valid_r) begin
            arm_rise_r <= next_arm_rise;
            arm_fall_r <= next_arm_fall;
        end
    end

    wire ext_trig_hit = ((cfg_trig_edge == 2'd0) && ext_rise) ||
                        ((cfg_trig_edge == 2'd1) && ext_fall) ||
                        ((cfg_trig_edge == 2'd2) && (ext_rise || ext_fall));

    wire trig_event = cfg_force_trig ||
                      ((cfg_trig_src == 2'd3) && cmp_valid_r) ||
                      ((cfg_trig_src == 2'd2) && ext_trig_hit) ||
                      ((cfg_trig_src <= 2'd1) && cmp_valid_r && par_trig_hit);

    wire [1:0] trig_event_pos = (cfg_trig_src <= 2'd1 && !cfg_force_trig) ? par_trig_pos : 2'd0;

    // Stage-1 comparators add 1 cycle; 2 more registers (trig_d1 -> trig_d2) align to 3-cycle scope_decimator
    reg       trig_d1, trig_d2;
    reg [1:0] trig_pos_d1, trig_pos_d2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            trig_d1     <= 1'b0; trig_d2     <= 1'b0;
            trig_pos_d1 <= 2'd0; trig_pos_d2 <= 2'd0;
        end else begin
            trig_d1     <= trig_event;
            trig_pos_d1 <= trig_event_pos;
            trig_d2     <= trig_d1;
            trig_pos_d2 <= trig_pos_d1;
        end
    end

    //--------------------------------------------------------------------------
    // 3. Hardware Frequency Counter (down-counter to 0 eliminates 32-bit >= chain)
    //--------------------------------------------------------------------------
    reg [31:0] gate_reload_r;
    reg [31:0] gate_cnt;
    reg [31:0] edge_cnt;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            gate_reload_r <= CLK_SYS_HZ[31:0] - 32'd1;
            gate_cnt      <= CLK_SYS_HZ[31:0] - 32'd1;
            edge_cnt      <= 32'd0;
            trig_freq_hz  <= 32'd0;
        end else begin
            gate_reload_r <= (cfg_freq_gate_cycs == 32'd0) ? (CLK_SYS_HZ[31:0] - 32'd1) : (cfg_freq_gate_cycs - 32'd1);
            if (gate_cnt == 32'd0) begin
                gate_cnt     <= gate_reload_r;
                trig_freq_hz <= edge_cnt + (trig_event ? 32'd1 : 32'd0);
                edge_cnt     <= 32'd0;
            end else begin
                gate_cnt <= gate_cnt - 32'd1;
                if (trig_event)
                    edge_cnt <= edge_cnt + 32'd1;
            end
        end
    end

    //--------------------------------------------------------------------------
    // 4. RF4 SMA Output: 1 kHz Probe Calibration Square Wave or Trigger Sync Out
    //--------------------------------------------------------------------------
    localparam integer CAL_HALF_PERIOD = CLK_SYS_HZ / 2000; // 62500 @ 125 MHz -> 1 kHz
    reg [16:0] cal_cnt;
    reg        cal_sq;
    reg [7:0]  trig_stretch;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cal_cnt      <= 17'd0;
            cal_sq       <= 1'b0;
            trig_stretch <= 8'd0;
            cal_trig_out <= 1'b0;
        end else begin
            if (cal_cnt >= CAL_HALF_PERIOD[16:0] - 17'd1) begin
                cal_cnt <= 17'd0;
                cal_sq  <= ~cal_sq;
            end else begin
                cal_cnt <= cal_cnt + 17'd1;
            end

            if (trig_event)
                trig_stretch <= 8'd32;
            else if (trig_stretch != 8'd0)
                trig_stretch <= trig_stretch - 8'd1;

            cal_trig_out <= cfg_rf4_mode ? (trig_stretch != 8'd0) : cal_sq;
        end
    end

    //--------------------------------------------------------------------------
    // 5. Real-Time CH1 / CH2 Statistics (Min / Max / Avg over 4096 beats)
    //--------------------------------------------------------------------------
    reg [11:0] stat_cnt;
    reg [15:0] c1_min_a, c1_max_a, c2_min_a, c2_max_a;
    reg [31:0] c1_sum_a, c2_sum_a;

    wire [15:0] rc1_s0 = raw_ch1_data[15:0];
    wire [15:0] rc2_s0 = raw_ch2_data[15:0];
    wire [31:0] rc1_ext = cfg_signed_fmt ? {{16{rc1_s0[15]}}, rc1_s0} : {16'd0, rc1_s0};
    wire [31:0] rc2_ext = cfg_signed_fmt ? {{16{rc2_s0[15]}}, rc2_s0} : {16'd0, rc2_s0};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stat_cnt     <= 12'd0;
            c1_min_a     <= 16'd0; c1_max_a <= 16'd0; c1_sum_a <= 32'd0;
            c2_min_a     <= 16'd0; c2_max_a <= 16'd0; c2_sum_a <= 32'd0;
            ch1_stat_min <= 16'd0; ch1_stat_max <= 16'd0; ch1_stat_avg <= 16'd0;
            ch2_stat_min <= 16'd0; ch2_stat_max <= 16'd0; ch2_stat_avg <= 16'd0;
        end else if (raw_valid) begin
            if (stat_cnt == 12'd0) begin
                c1_min_a <= rc1_s0; c1_max_a <= rc1_s0; c1_sum_a <= rc1_ext;
                c2_min_a <= rc2_s0; c2_max_a <= rc2_s0; c2_sum_a <= rc2_ext;
                stat_cnt <= 12'd1;
            end else begin
                if (cfg_signed_fmt) begin
                    if ($signed(rc1_s0) < $signed(c1_min_a)) c1_min_a <= rc1_s0;
                    if ($signed(rc1_s0) > $signed(c1_max_a)) c1_max_a <= rc1_s0;
                    if ($signed(rc2_s0) < $signed(c2_min_a)) c2_min_a <= rc2_s0;
                    if ($signed(rc2_s0) > $signed(c2_max_a)) c2_max_a <= rc2_s0;
                end else begin
                    if (rc1_s0 < c1_min_a) c1_min_a <= rc1_s0;
                    if (rc1_s0 > c1_max_a) c1_max_a <= rc1_s0;
                    if (rc2_s0 < c2_min_a) c2_min_a <= rc2_s0;
                    if (rc2_s0 > c2_max_a) c2_max_a <= rc2_s0;
                end
                c1_sum_a <= c1_sum_a + rc1_ext;
                c2_sum_a <= c2_sum_a + rc2_ext;

                if (stat_cnt == 12'hFFF) begin
                    ch1_stat_min <= c1_min_a;
                    ch1_stat_max <= c1_max_a;
                    ch1_stat_avg <= cfg_signed_fmt ? ($signed(c1_sum_a) >>> 12) : (c1_sum_a >> 12);
                    ch2_stat_min <= c2_min_a;
                    ch2_stat_max <= c2_max_a;
                    ch2_stat_avg <= cfg_signed_fmt ? ($signed(c2_sum_a) >>> 12) : (c2_sum_a >> 12);
                    stat_cnt     <= 12'd0;
                end else begin
                    stat_cnt <= stat_cnt + 12'd1;
                end
            end
        end
    end

    //--------------------------------------------------------------------------
    // 6. On-Chip Pre-Trigger BRAM Ring Buffers (1024 x 64-bit per channel)
    //--------------------------------------------------------------------------
    (* ram_style = "block" *) reg [63:0] pre_mem1 [0:PRE_DEPTH-1];
    (* ram_style = "block" *) reg [63:0] pre_mem2 [0:PRE_DEPTH-1];

    reg [PRE_ADDR_W-1:0] pre_wr_ptr;
    reg [PRE_ADDR_W-1:0] pre_rd_ptr;
    reg [63:0]           pre_rd_d1, pre_rd_d2;

    //--------------------------------------------------------------------------
    // 7. Acquisition State Machine
    //--------------------------------------------------------------------------
    localparam [2:0] ST_IDLE      = 3'd0;
    localparam [2:0] ST_PRE_FILL  = 3'd1;
    localparam [2:0] ST_WAIT_TRIG = 3'd2;
    localparam [2:0] ST_POST_CAP  = 3'd3;
    localparam [2:0] ST_WAIT_POST = 3'd4;
    localparam [2:0] ST_FLUSH_PRE = 3'd5;
    localparam [2:0] ST_WAIT_PRE  = 3'd6;

    reg [2:0]  state;
    reg [9:0]  lat_pre_beats;
    reg [23:0] lat_post_beats;
    reg [1:0]  lat_ch_en;
    reg [31:0] lat_base1, lat_base2;
    reg [9:0]  pre_cnt;
    reg [23:0] post_cnt;
    reg        pre_rd_pipe;
    reg        dma1_done_lat, dma2_done_lat;

    wire dma_both_ready = (!lat_ch_en[0] || dma1_s_ready) &&
                          (!lat_ch_en[1] || dma2_s_ready);

    // Combinational Pre-BRAM write & read enables (zero off-by-one skew).
    wire pre_wr_en = dec_valid && !cfg_acq_abort &&
                     ((state == ST_PRE_FILL) ||
                      ((state == ST_WAIT_TRIG) && !trig_d2 && (lat_pre_beats != 10'd0)));
    wire pre_rd_en = (state == ST_FLUSH_PRE) && !cfg_acq_abort && dma_both_ready && (pre_cnt < lat_pre_beats);

    always @(posedge clk) begin
        if (pre_wr_en) begin
            pre_mem1[pre_wr_ptr] <= dec_ch1_data;
            pre_mem2[pre_wr_ptr] <= dec_ch2_data;
        end
        if (pre_rd_en) begin
            pre_rd_d1 <= pre_mem1[pre_rd_ptr];
            pre_rd_d2 <= pre_mem2[pre_rd_ptr];
        end
    end

    assign acq_state = state;

    wire both_dma_done = (!lat_ch_en[0] || dma1_done_lat || dma1_done) &&
                         (!lat_ch_en[1] || dma2_done_lat || dma2_done);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state              <= ST_IDLE;
            lat_pre_beats      <= 10'd0;
            lat_post_beats     <= 24'd0;
            lat_ch_en          <= 2'b11;
            lat_base1          <= 32'd0;
            lat_base2          <= 32'd0;
            pre_wr_ptr         <= {PRE_ADDR_W{1'b0}};
            pre_rd_ptr         <= {PRE_ADDR_W{1'b0}};
            pre_cnt            <= 10'd0;
            post_cnt           <= 24'd0;
            pre_rd_pipe        <= 1'b0;
            acq_triggered      <= 1'b0;
            acq_done           <= 1'b0;
            trig_sub_offset    <= 2'd0;
            dma1_cmd_start     <= 1'b0;
            dma1_cmd_base_addr <= 32'd0;
            dma1_cmd_num_beats <= 24'd0;
            dma1_s_data        <= 64'd0;
            dma1_s_valid       <= 1'b0;
            dma2_cmd_start     <= 1'b0;
            dma2_cmd_base_addr <= 32'd0;
            dma2_cmd_num_beats <= 24'd0;
            dma2_s_data        <= 64'd0;
            dma2_s_valid       <= 1'b0;
            dma1_done_lat      <= 1'b0;
            dma2_done_lat      <= 1'b0;
        end else begin
            acq_done       <= 1'b0;
            dma1_cmd_start <= 1'b0;
            dma2_cmd_start <= 1'b0;
            dma1_s_valid   <= 1'b0;
            dma2_s_valid   <= 1'b0;

            if (dma1_done) dma1_done_lat <= 1'b1;
            if (dma2_done) dma2_done_lat <= 1'b1;

            if (cfg_acq_abort) begin
                state         <= ST_IDLE;
                acq_triggered <= 1'b0;
                pre_rd_pipe   <= 1'b0;
            end else begin
                case (state)
                    ST_IDLE: begin
                        if (cfg_acq_arm && (cfg_ch_en != 2'b00) && !dma1_busy && !dma2_busy) begin
                            lat_pre_beats  <= cfg_pre_beats;
                            lat_post_beats <= (cfg_post_beats == 24'd0) ? 24'd1 : cfg_post_beats;
                            lat_ch_en      <= cfg_ch_en;
                            lat_base1      <= cfg_ch1_base_addr;
                            lat_base2      <= cfg_ch2_base_addr;
                            pre_wr_ptr     <= {PRE_ADDR_W{1'b0}};
                            pre_cnt        <= 10'd0;
                            post_cnt       <= 24'd0;
                            acq_triggered  <= 1'b0;
                            dma1_done_lat  <= 1'b0;
                            dma2_done_lat  <= 1'b0;
                            if (cfg_pre_beats == 10'd0)
                                state <= ST_WAIT_TRIG;
                            else
                                state <= ST_PRE_FILL;
                        end
                    end

                    ST_PRE_FILL: begin
                        if (dec_valid) begin
                            pre_wr_ptr <= pre_wr_ptr + 1'b1;
                            if (pre_cnt + 10'd1 >= lat_pre_beats) begin
                                state <= ST_WAIT_TRIG;
                            end else begin
                                pre_cnt <= pre_cnt + 10'd1;
                            end
                        end
                    end

                    ST_WAIT_TRIG: begin
                        if (trig_d2) begin
                            acq_triggered   <= 1'b1;
                            trig_sub_offset <= trig_pos_d2;
                            pre_rd_ptr      <= pre_wr_ptr - lat_pre_beats;
                            dma1_done_lat   <= 1'b0;
                            dma2_done_lat   <= 1'b0;
                            // Kick off Post-Trigger AXI4 Burst Writes at base + pre_beats*8
                            if (lat_ch_en[0]) begin
                                dma1_cmd_start     <= 1'b1;
                                dma1_cmd_base_addr <= lat_base1 + {19'd0, lat_pre_beats, 3'b000};
                                dma1_cmd_num_beats <= lat_post_beats;
                            end
                            if (lat_ch_en[1]) begin
                                dma2_cmd_start     <= 1'b1;
                                dma2_cmd_base_addr <= lat_base2 + {19'd0, lat_pre_beats, 3'b000};
                                dma2_cmd_num_beats <= lat_post_beats;
                            end
                            // Capture trigger beat immediately as first post-trigger beat if valid
                            if (dec_valid) begin
                                if (lat_ch_en[0]) begin
                                    dma1_s_data  <= dec_ch1_data;
                                    dma1_s_valid <= 1'b1;
                                end
                                if (lat_ch_en[1]) begin
                                    dma2_s_data  <= dec_ch2_data;
                                    dma2_s_valid <= 1'b1;
                                end
                                if (lat_post_beats == 24'd1) begin
                                    post_cnt <= 24'd1;
                                    state    <= ST_WAIT_POST;
                                end else begin
                                    post_cnt <= 24'd1;
                                    state    <= ST_POST_CAP;
                                end
                            end else begin
                                post_cnt <= 24'd0;
                                state    <= ST_POST_CAP;
                            end
                        end else if (dec_valid && (lat_pre_beats != 10'd0)) begin
                            pre_wr_ptr <= pre_wr_ptr + 1'b1;
                        end
                    end

                    ST_POST_CAP: begin
                        if (dec_valid) begin
                            if (lat_ch_en[0]) begin
                                dma1_s_data  <= dec_ch1_data;
                                dma1_s_valid <= 1'b1;
                            end
                            if (lat_ch_en[1]) begin
                                dma2_s_data  <= dec_ch2_data;
                                dma2_s_valid <= 1'b1;
                            end
                            if (post_cnt + 24'd1 >= lat_post_beats) begin
                                state <= ST_WAIT_POST;
                            end else begin
                                post_cnt <= post_cnt + 24'd1;
                            end
                        end
                    end

                    ST_WAIT_POST: begin
                        if (both_dma_done) begin
                            if (lat_pre_beats == 10'd0) begin
                                acq_done <= 1'b1;
                                state    <= ST_IDLE;
                            end else begin
                                pre_cnt       <= 10'd0;
                                pre_rd_pipe   <= 1'b0;
                                dma1_done_lat <= 1'b0;
                                dma2_done_lat <= 1'b0;
                                // Kick off Pre-Trigger flush to base_addr
                                if (lat_ch_en[0]) begin
                                    dma1_cmd_start     <= 1'b1;
                                    dma1_cmd_base_addr <= lat_base1;
                                    dma1_cmd_num_beats <= {14'd0, lat_pre_beats};
                                end
                                if (lat_ch_en[1]) begin
                                    dma2_cmd_start     <= 1'b1;
                                    dma2_cmd_base_addr <= lat_base2;
                                    dma2_cmd_num_beats <= {14'd0, lat_pre_beats};
                                end
                                state <= ST_FLUSH_PRE;
                            end
                        end
                    end

                    ST_FLUSH_PRE: begin
                        // 1-cycle BRAM read pipeline into AXI4 writer FIFO
                        if (pre_rd_pipe) begin
                            if (lat_ch_en[0]) begin
                                dma1_s_data  <= pre_rd_d1;
                                dma1_s_valid <= 1'b1;
                            end
                            if (lat_ch_en[1]) begin
                                dma2_s_data  <= pre_rd_d2;
                                dma2_s_valid <= 1'b1;
                            end
                        end

                        if (dma_both_ready && (pre_cnt < lat_pre_beats)) begin
                            pre_rd_ptr  <= pre_rd_ptr + 1'b1;
                            pre_cnt     <= pre_cnt + 10'd1;
                            pre_rd_pipe <= 1'b1;
                        end else begin
                            pre_rd_pipe <= 1'b0;
                            if (!pre_rd_pipe && (pre_cnt >= lat_pre_beats)) begin
                                state <= ST_WAIT_PRE;
                            end
                        end
                    end

                    ST_WAIT_PRE: begin
                        if (both_dma_done) begin
                            acq_done <= 1'b1;
                            state    <= ST_IDLE;
                        end
                    end

                    default: state <= ST_IDLE;
                endcase
            end
        end
    end

endmodule
