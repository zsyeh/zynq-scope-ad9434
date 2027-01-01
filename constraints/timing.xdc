#===============================================================================
# constraints/timing.xdc
# Source-synchronous 500 MSPS AD9434 LVDS timing constraints & CDC exceptions
#===============================================================================

#-------------------------------------------------------------------------------
# 1. Primary Source-Synchronous ADC Clocks (worst-case 500 MHz = 2.000 ns)
#    BUFR (/4) automatically derives 125 MHz parallel clocks clk_div_ch1/ch2.
#-------------------------------------------------------------------------------
create_clock -period 2.000 -name adi_dco_clk  [get_ports adi_dco_p]
create_clock -period 2.000 -name adii_dco_clk [get_ports adii_dco_p]

# AD9434BCPZ-500 SDR LVDS data-to-DCO window (datasheet t_SKEW = +/-150 ps around center)
# Initial IDELAYE2 tap = 18 (~1.40 ns) centers the 2.0 ns UI; VAR_LOAD fine-tunes per bit at runtime.
set_input_delay -clock [get_clocks adi_dco_clk]  -max  0.650 [get_ports {adci_d_p[*] adci_d_n[*]}]
set_input_delay -clock [get_clocks adi_dco_clk]  -min  0.350 [get_ports {adci_d_p[*] adci_d_n[*]}]

set_input_delay -clock [get_clocks adii_dco_clk] -max  0.650 [get_ports {adii_d_p[*] adii_d_n[*]}]
set_input_delay -clock [get_clocks adii_dco_clk] -min  0.350 [get_ports {adii_d_p[*] adii_d_n[*]}]

#-------------------------------------------------------------------------------
# 2. Asynchronous Clock Domain Crossings
#    - FCLK_CLK0 (125 MHz PL sys), FCLK_CLK1 (200 MHz IDELAYCTRL),
#      ADI_DCO (500/125 MHz), ADII_DCO (500/125 MHz) are mutually asynchronous.
#    - All data crossings use Gray-coded async_fifo or 2-FF ASYNC_REG syncs.
#-------------------------------------------------------------------------------
set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks clk_fpga_0] \
    -group [get_clocks -include_generated_clocks clk_fpga_1] \
    -group [get_clocks -include_generated_clocks adi_dco_clk] \
    -group [get_clocks -include_generated_clocks adii_dco_clk]

#-------------------------------------------------------------------------------
# 3. False Paths on Low-Speed / Asynchronous FMC Control & SMA Ports
#-------------------------------------------------------------------------------
set_false_path -from [get_ports {fmc_prsnt_m2c_l ext_trig_in ada_sdio fmc_scl fmc_sda}]
set_false_path -to   [get_ports {clk_od0 fmc_csb1 fmc_csb2 ada_sck ada_sdio cal_trig_out fmc_scl fmc_sda}]

#-------------------------------------------------------------------------------
# 4. IDELAYCTRL / IDELAYE2 Group
#-------------------------------------------------------------------------------
set_property IODELAY_GROUP ADC_IODELAY_GRP [get_cells -hier -filter {REF_NAME == IDELAYCTRL || REF_NAME == IDELAYE2}]
