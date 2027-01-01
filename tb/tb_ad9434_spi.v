`timescale 1ns / 1ps
//==============================================================================
// Testbench: tb_ad9434_spi
// Verifies 3-wire bidirectional SPI master with behavioral dual AD9434 slaves:
//   1. Chip ID (0x01 == 0x6A) read on CH1 & CH2
//   2. Shadow register write + automatic 0x00FF=0x01 Transfer
//   3. Broadcast write to both CH1 & CH2 and individual readback
//==============================================================================

module tb_ad9434_spi;

    reg        clk = 1'b0;
    reg        rst_n = 1'b0;
    always #4 clk = ~clk; // 125 MHz

    reg        start = 1'b0;
    reg  [1:0] cs_sel = 2'b00;
    reg        rw = 1'b0;
    reg        auto_xfer = 1'b1;
    reg [12:0] addr = 13'd0;
    reg  [7:0] wdata = 8'd0;
    wire [7:0] rdata;
    wire       busy, done;

    wire csb1, csb2, sclk;
    wire sdio_o, sdio_t;
    wire sdio_pin;
    wire sdio_i = sdio_pin;

    // Master tri-state driver (models IOBUF)
    assign sdio_pin = sdio_t ? 1'bz : sdio_o;

    ad9434_spi_master #(
        .CLK_DIV (4)
    ) dut (
        .clk       (clk),
        .rst_n     (rst_n),
        .start     (start),
        .cs_sel    (cs_sel),
        .rw        (rw),
        .auto_xfer (auto_xfer),
        .addr      (addr),
        .wdata     (wdata),
        .rdata     (rdata),
        .busy      (busy),
        .done      (done),
        .csb1      (csb1),
        .csb2      (csb2),
        .sclk      (sclk),
        .sdio_o    (sdio_o),
        .sdio_t    (sdio_t),
        .sdio_i    (sdio_i)
    );

    //--------------------------------------------------------------------------
    // Behavioral Dual AD9434 3-Wire SPI Slaves (with Shadow + 0xFF Transfer)
    //--------------------------------------------------------------------------
    reg [7:0] ch1_shadow [0:255];
    reg [7:0] ch1_active [0:255];
    reg [7:0] ch2_shadow [0:255];
    reg [7:0] ch2_active [0:255];

    reg       s1_drv = 1'b0, s1_out = 1'b0;
    reg       s2_drv = 1'b0, s2_out = 1'b0;
    assign sdio_pin = s1_drv ? s1_out : 1'bz;
    assign sdio_pin = s2_drv ? s2_out : 1'bz;

    // Slave 1 logic
    integer s1_bit = 0;
    reg [15:0] s1_hdr;
    reg [7:0]  s1_dat;
    always @(posedge csb1) begin
        s1_bit <= 0;
        s1_drv <= 1'b0;
    end
    always @(posedge sclk) begin
        if (!csb1) begin
            if (s1_bit < 16) begin
                s1_hdr <= {s1_hdr[14:0], sdio_pin};
            end else if (!s1_hdr[15]) begin
                s1_dat <= {s1_dat[6:0], sdio_pin};
                if (s1_bit == 23) begin
                    if (s1_hdr[7:0] == 8'hFF && {s1_dat[6:0], sdio_pin} == 8'h01) begin
                        ch1_active[8'h0D] <= ch1_shadow[8'h0D];
                        ch1_active[8'h17] <= ch1_shadow[8'h17];
                    end else begin
                        ch1_shadow[s1_hdr[7:0]] <= {s1_dat[6:0], sdio_pin};
                    end
                end
            end
            s1_bit <= s1_bit + 1;
        end
    end
    always @(negedge sclk) begin
        if (!csb1 && s1_bit >= 16 && s1_hdr[15]) begin
            s1_drv <= 1'b1;
            s1_out <= ch1_active[s1_hdr[7:0]][23 - s1_bit];
        end else begin
            s1_drv <= 1'b0;
        end
    end

    // Slave 2 logic
    integer s2_bit = 0;
    reg [15:0] s2_hdr;
    reg [7:0]  s2_dat;
    always @(posedge csb2) begin
        s2_bit <= 0;
        s2_drv <= 1'b0;
    end
    always @(posedge sclk) begin
        if (!csb2) begin
            if (s2_bit < 16) begin
                s2_hdr <= {s2_hdr[14:0], sdio_pin};
            end else if (!s2_hdr[15]) begin
                s2_dat <= {s2_dat[6:0], sdio_pin};
                if (s2_bit == 23) begin
                    if (s2_hdr[7:0] == 8'hFF && {s2_dat[6:0], sdio_pin} == 8'h01) begin
                        ch2_active[8'h0D] <= ch2_shadow[8'h0D];
                        ch2_active[8'h17] <= ch2_shadow[8'h17];
                    end else begin
                        ch2_shadow[s2_hdr[7:0]] <= {s2_dat[6:0], sdio_pin};
                    end
                end
            end
            s2_bit <= s2_bit + 1;
        end
    end
    always @(negedge sclk) begin
        if (!csb2 && s2_bit >= 16 && s2_hdr[15]) begin
            s2_drv <= 1'b1;
            s2_out <= ch2_active[s2_hdr[7:0]][23 - s2_bit];
        end else begin
            s2_drv <= 1'b0;
        end
    end

    //--------------------------------------------------------------------------
    // Helper task
    //--------------------------------------------------------------------------
    task spi_xfer;
        input [1:0]  t_cs;
        input        t_rw;
        input        t_ax;
        input [12:0] t_addr;
        input [7:0]  t_wdata;
        begin
            @(posedge clk);
            cs_sel    <= t_cs;
            rw        <= t_rw;
            auto_xfer <= t_ax;
            addr      <= t_addr;
            wdata     <= t_wdata;
            start     <= 1'b1;
            @(posedge clk);
            start     <= 1'b0;
            wait(done == 1'b1);
            @(posedge clk);
        end
    endtask

    integer k, errs = 0;

    initial begin
        for (k = 0; k < 256; k = k + 1) begin
            ch1_shadow[k] = 8'h00; ch1_active[k] = 8'h00;
            ch2_shadow[k] = 8'h00; ch2_active[k] = 8'h00;
        end
        ch1_active[8'h01] = 8'h6A; // AD9434 Chip ID
        ch2_active[8'h01] = 8'h6A;

        rst_n = 1'b0;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);

        // 1. Read Chip ID from CH1 & CH2
        spi_xfer(2'b01, 1'b1, 1'b0, 13'h0001, 8'h00);
        if (rdata !== 8'h6A) begin
            $display("FAIL: CH1 Chip ID expected 0x6A, got 0x%02X", rdata);
            errs = errs + 1;
        end
        spi_xfer(2'b10, 1'b1, 1'b0, 13'h0001, 8'h00);
        if (rdata !== 8'h6A) begin
            $display("FAIL: CH2 Chip ID expected 0x6A, got 0x%02X", rdata);
            errs = errs + 1;
        end

        // 2. Write CH1 reg 0x0D = 0x04 with auto_xfer=1 -> active reg must update
        spi_xfer(2'b01, 1'b0, 1'b1, 13'h000D, 8'h04);
        spi_xfer(2'b01, 1'b1, 1'b0, 13'h000D, 8'h00);
        if (rdata !== 8'h04) begin
            $display("FAIL: CH1 reg 0x0D expected 0x04 after auto_xfer, got 0x%02X", rdata);
            errs = errs + 1;
        end

        // 3. Broadcast write both CH1 & CH2 reg 0x17 = 0x15 with auto_xfer=1
        spi_xfer(2'b11, 1'b0, 1'b1, 13'h0017, 8'h15);
        spi_xfer(2'b01, 1'b1, 1'b0, 13'h0017, 8'h00);
        if (rdata !== 8'h15) begin
            $display("FAIL: CH1 reg 0x17 expected 0x15, got 0x%02X", rdata);
            errs = errs + 1;
        end
        spi_xfer(2'b10, 1'b1, 1'b0, 13'h0017, 8'h00);
        if (rdata !== 8'h15) begin
            $display("FAIL: CH2 reg 0x17 expected 0x15, got 0x%02X", rdata);
            errs = errs + 1;
        end

        if (errs == 0)
            $display("PASS: tb_ad9434_spi all checks passed!");
        else
            $display("FAIL: tb_ad9434_spi had %0d errors!", errs);
        $finish;
    end

endmodule
