# Dual-Channel AD9434BCPZ-500 500 MSPS Oscilloscope Firmware (XC7Z020-CLG484)

Target hardware:
- **Core board**: Emerald XAVIER-001 (`XC7Z020-CLG484`, default `xc7z020clg484-2`)
- **Carrier**: 6-layer BTB-FMC Carrier (`ZYNQ_BTB_FMC_Carrier`)
- **FMC Mezzanine**: Dual-channel `AD9434BCPZ-500` 12-bit 500 MSPS SDR LVDS (`adeh`) + `CDCM61002` (25 MHz XTAL -> 250/500 MHz via `CLK_OD0`)

## Directory Layout
- `rtl/` — Synthesizable Verilog PL modules (`adc_lvds_rx`, `ad9434_spi_master`, `async_fifo`, `scope_decimator`, `axi4_burst_writer`, `scope_trigger_acq`, `axi_scope_ctrl`, `scope_pl_top`, `system_top`)
- `tb/` — Self-checking Vivado `xsim` testbenches (`tb_ad9434_spi`, `tb_adc_lvds_rx`, `tb_scope_trigger_acq`)
- `constraints/` — Auto-generated CLG484 pinout (`pinout_auto.xdc`) & 500 MHz source-synchronous timing (`timing.xdc`)
- `scripts/` — Non-interactive Tcl build flow (`build.tcl`, `ps7_board_cfg.tcl`, `gen_pinout_xdc.tcl`, `run_sim.sh`)
- `sw/` — C driver (Linux `/dev/mem` & Vitis Bare-metal) + Gigabit Ethernet TCP streaming server (`scope_net_server`)
- `tools/` — Python host viewer & protocol loopback test (`scope_viewer.py`)
- `docs/` — AXI4-Lite register map (`regmap.md`)

## Quick Build Commands
```bash
# 1. Run all 3 Vivado xsim testbenches
make sim

# 2. Full Vivado BD + Pinout + Synth + Impl + Bitstream + XSA
#    Override PART or BANK_VCCO (3V3 default, or 2V5) as needed:
make build PART=xc7z020clg484-2 BANK_VCCO=3V3

# 3. Build PS Linux driver & TCP server (or cross-compile with CC=arm-linux-gnueabihf-gcc)
make sw

# 4. Host Python viewer loopback test
python3 tools/scope_viewer.py --sim --frames 3
```

## Mandatory Pre-Power-On Verification (4 PS7 Parameters in `scripts/ps7_board_cfg.tcl`)
Before flashing or booting on the physical XAVIER-001 core board, verify against the official XAVIER-001 schematic / vendor `.tcl`:
1. **Speed Grade / Part**: Confirm chip marking (`-2`, `-1`, or `-1I`) and pass `PART=xc7z020clg484-<grade>`.
2. **DDR3 Part & Bus Width**: Confirm `DDR_PART` and `DDR_BUS_WIDTH` (`32 Bit` vs `16 Bit`) in `scripts/ps7_board_cfg.tcl`.
3. **Ethernet PHY / MIO**: Confirm `ENET0` RGMII (`MIO 16..27`), MDIO (`MIO 52..53`), and PHY strap address.
4. **UART0 MIO**: Confirm `UART0` pins (`MIO 14..15` default) match carrier `J3.111/113` -> `J_UART0`.

## First-Power-On Bring-Up Checklist
1. **Hardware check**: Verify `adeh` X1 oscillator is **25 MHz** (NOT 50 MHz, which exceeds CDCM61002 VCO limit with `PR[1:0]=11`). Confirm carrier `J_VADJ` jumper and 26x 100-ohm LVDS termination resistors match `BANK_VCCO` (`3V3` -> `DIFF_TERM=FALSE` + external 100 ohm; `2V5` -> `DIFF_TERM=TRUE`).
2. **Bitstream load**: Load `.bit` via JTAG (`J_JTAG14`). Read `REG_VERSION` (`0x43C0_0000`) -> expect `0x53430100`.
3. **FMC & IDELAYCTRL check**: Read `REG_GLOBAL_STAT` (`0x43C0_000C`) -> confirm `bit[0] (FMC_PRSNT_M2C_L) == 0` and `bit[1] (IDELAYCTRL_RDY) == 1`.
4. **SPI & Chip ID**: Keep `CLK_OD0 = 1` (250 MSPS). Read AD9434 reg `0x0001` on CSB1 & CSB2 -> expect `0x6A` on both.
5. **Eye calibration & CH1 D5 check**: Run `scope_init_hardware()` — sweeps 24-lane `IDELAYE2` taps with Checkerboard (`0x0D=0x04`) and validates with PN9 (`0x0D=0x06`). Zero errors confirms `ADCI_D5` inversion (`INV_MASK = 12'h020`) is exact.
6. **500 MSPS upgrade**: Switch `CLK_OD0 = 0`, pulse `SERDES_RST`, re-run eye calibration, verify 0 PN9 errors.
7. **Probe cal & capture**: Connect `RF4` (default 1 kHz square wave) to CH1/CH2 SMA input, verify waveform and `REG_TRIG_FREQ == 1000 Hz`.
