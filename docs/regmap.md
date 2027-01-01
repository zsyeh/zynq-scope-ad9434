# AXI4-Lite Register Map (`axi_scope_ctrl`)

Base Address (Zynq PS `M_AXI_GP0`): `0x43C0_0000` (64 KB window)

| Offset | Name | Access | Reset | Bit Fields & Description |
| :--- | :--- | :---: | :---: | :--- |
| `0x000` | `REG_VERSION` | RO | `0x53430100` | Firmware signature `"SC"` + v1.0.0 |
| `0x004` | `REG_BUILD_TS` | RO | `BUILD_TS` | Build timestamp (`YYYYMMDD` BCD) |
| `0x008` | `REG_GLOBAL_CTRL` | RW | `0x00000032` | `[0]` `soft_rst`, `[1]` `clk_od0` (`1`=250M, `0`=500M), `[2]` `serdes_rst`, `[3]` `signed_fmt`, `[5:4]` `ch_en`, `[6]` `rf4_mode` (`0`=1kHz cal, `1`=trig sync), `[7]` `stat_clr` (W1P) |
| `0x00C` | `REG_GLOBAL_STAT` | RO | — | `[0]` `fmc_prsnt_m2c_l` (`0`=present), `[1]` `idelayctrl_rdy`, `[2]` `ch1_clip`, `[3]` `ch2_clip`, `[4]` `ch1_fifo_ovf`, `[5]` `ch2_fifo_ovf`, `[6]` `dma1_fifo_ovf`, `[7]` `dma2_fifo_ovf`, `[8]` `ch1_pat_locked`, `[9]` `ch2_pat_locked`, `[12:10]` `acq_state`, `[13]` `acq_triggered`, `[15:14]` `trig_sub_offset` (`0..3`), `[16]` `dma1_busy`, `[17]` `dma2_busy` |
| `0x010` | `REG_IRQ_EN` | RW | `0x0` | `[0]` `acq_done_irq_en`, `[1]` `ovf_irq_en` |
| `0x014` | `REG_IRQ_STAT` | RW1C | `0x0` | `[0]` `acq_done_irq`, `[1]` `ovf_irq` (write 1 to clear) |
| `0x020` | `REG_SPI_CTRL` | RW/W1P | `0x01002000` | `[12:0]` 13-bit AD9434 addr, `[14:13]` `cs_sel` (`01`=CH1, `10`=CH2, `11`=Both), `[15]` `rw` (`0`=W, `1`=R), `[23:16]` `wdata`, `[24]` `auto_xfer` (auto `0xFF=0x01`), `[31]` `start` (W1P) |
| `0x024` | `REG_SPI_STAT` | RO | `0x0` | `[7:0]` `rdata`, `[8]` `busy`, `[9]` `done_sticky` |
| `0x030` | `REG_IDELAY_CTRL` | RW/W1P | `0x0` | `[4:0]` `tap_val` (0..31), `[11:8]` `bit_idx` (0..11), `[12]` `ch_sel` (`0`=CH1, `1`=CH2), `[13]` `load_all`, `[31]` `load` (W1P) |
| `0x034` | `REG_IDELAY_STAT` | RO | `0x0` | `[4:0]` current `CNTVALUEOUT` of selected `(ch_sel, bit_idx)` |
| `0x038` | `REG_PAT_CTRL` | RW | `0x0` | `[1:0]` `ch1_pat_mode`, `[3:2]` `ch2_pat_mode` (`0`=Off, `1`=Checkerboard, `2`=PN9, `3`=Midscale) |
| `0x03C` | `REG_CH1_PAT_ERR` | RO | `0x0` | 32-bit saturating CH1 pattern error counter |
| `0x040` | `REG_CH2_PAT_ERR` | RO | `0x0` | 32-bit saturating CH2 pattern error counter |
| `0x050` | `REG_DECIM_CTRL` | RW | `0x1` | `[16:0]` `decim_ratio` (`1..65536`), `[19:18]` `decim_mode` (`0`=Normal, `1`=Boxcar Avg, `2`=Peak-Detect) |
| `0x054` | `REG_TRIG_CTRL` | RW/W1P | `0x0` | `[1:0]` `trig_src` (`0`=CH1, `1`=CH2, `2`=EXT RF3, `3`=AUTO), `[3:2]` `trig_edge` (`0`=Rise, `1`=Fall, `2`=Both), `[8]` `acq_arm` (W1P), `[9]` `acq_abort` (W1P), `[10]` `force_trig` (W1P) |
| `0x058` | `REG_TRIG_LEVEL` | RW | `0x00200800` | `[15:0]` `trig_level`, `[31:16]` `trig_hyst` |
| `0x05C` | `REG_ACQ_PRE_BEATS` | RW | `256` | `[9:0]` Pre-trigger depth in 64-bit beats (`0..1023`, 4 samples/beat) |
| `0x060` | `REG_ACQ_POST_BEATS` | RW | `1024` | `[23:0]` Post-trigger depth in 64-bit beats (`1..4M`, 4 samples/beat) |
| `0x064` | `REG_CH1_BASE_ADDR` | RW | `0x10000000` | CH1 DDR3 capture base address (8-byte aligned) |
| `0x068` | `REG_CH2_BASE_ADDR` | RW | `0x14000000` | CH2 DDR3 capture base address (8-byte aligned) |
| `0x06C` | `REG_FREQ_GATE` | RW | `0` | Frequency counter gate cycles (`0` = 125,000,000 = 1.0 s) |
| `0x070` | `REG_TRIG_FREQ` | RO | `0` | Measured trigger edge count per gate window (Hz when gate = 1 s) |
| `0x074` | `REG_CH1_STAT_MM` | RO | `0` | `[15:0]` CH1 live min, `[31:16]` CH1 live max |
| `0x078` | `REG_CH1_STAT_AVG` | RO | `0` | `[15:0]` CH1 live average |
| `0x07C` | `REG_CH2_STAT_MM` | RO | `0` | `[15:0]` CH2 live min, `[31:16]` CH2 live max |
| `0x080` | `REG_CH2_STAT_AVG` | RO | `0` | `[15:0]` CH2 live average |
| `0x084` | `REG_DMA1_BEATS` | RO | `0` | `[23:0]` CH1 AXI4 Burst Writer beats written |
| `0x088` | `REG_DMA2_BEATS` | RO | `0` | `[23:0]` CH2 AXI4 Burst Writer beats written |
