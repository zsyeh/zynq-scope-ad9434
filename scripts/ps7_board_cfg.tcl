#===============================================================================
# scripts/ps7_board_cfg.tcl
# Parameterized Zynq-7000 PS7 Board Configuration for XAVIER-001 (XC7Z020-CLG484)
#
# NOTE: Before first hardware power-on, verify these 4 PS parameters against
#       the official XAVIER-001 schematic / vendor .tcl preset:
#         1. Speed grade / PART (xc7z020clg484-2 vs -1 / -1I)
#         2. DDR3 part number, bus width (16-bit vs 32-bit), and timing
#         3. ENET0 RGMII MIO pins & MDIO / PHY address
#         4. UART0 MIO pins (default MIO14..15)
#===============================================================================

proc apply_ps7_board_config {ps7_cell} {
    #---------------------------------------------------------------------------
    # Editable Board Parameters (override here if XAVIER-001 differs)
    #---------------------------------------------------------------------------
    set PS_CLK_MHZ      33.333333
    set DDR_PART        "MT41K256M16 RE-125" ;# 1.35V DDR3L (Xavier-001-006A silkscreen: 1.35V/0.65V)
    set DDR_BUS_WIDTH   "32 Bit"             ;# 2 x 16-bit chips verified on Xavier-001-006A
    set UART0_IO        "MIO 14 .. 15"       ;# Verify against XAVIER-001 schematic (J3.111/113)
    set ENET0_IO        "MIO 16 .. 27"
    set ENET0_MDIO_IO   "MIO 52 .. 53"
    set QSPI_IO         "MIO 1 .. 6"
    set FCLK0_MHZ       125.0                ;# PL System / AXI / Trigger / DMA clock
    set FCLK1_MHZ       200.0                ;# IDELAYCTRL Reference Clock

    set_property -dict [list \
        CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ $PS_CLK_MHZ \
        CONFIG.PCW_APU_PERIPHERAL_FREQMHZ     {666.666666} \
        CONFIG.PCW_PRESET_BANK0_VOLTAGE       {LVCMOS 3.3V} \
        CONFIG.PCW_PRESET_BANK1_VOLTAGE       {LVCMOS 1.8V} \
        \
        CONFIG.PCW_UIPARAM_DDR_ENABLE         {1} \
        CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE    {DDR 3 (Low Voltage)} \
        CONFIG.PCW_UIPARAM_DDR_PARTNO         $DDR_PART \
        CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH      $DDR_BUS_WIDTH \
        CONFIG.PCW_UIPARAM_DDR_FREQ_MHZ       {533.333333} \
        \
        CONFIG.PCW_QSPI_PERIPHERAL_ENABLE     {1} \
        CONFIG.PCW_QSPI_QSPI_IO               $QSPI_IO \
        CONFIG.PCW_QSPI_GRP_SINGLE_SS_ENABLE  {1} \
        \
        CONFIG.PCW_ENET0_PERIPHERAL_ENABLE    {1} \
        CONFIG.PCW_ENET0_ENET0_IO             $ENET0_IO \
        CONFIG.PCW_ENET0_GRP_MDIO_ENABLE      {1} \
        CONFIG.PCW_ENET0_GRP_MDIO_IO          $ENET0_MDIO_IO \
        \
        CONFIG.PCW_UART0_PERIPHERAL_ENABLE    {1} \
        CONFIG.PCW_UART0_UART0_IO             $UART0_IO \
        \
        CONFIG.PCW_EN_CLK0_PORT               {1} \
        CONFIG.PCW_EN_CLK1_PORT               {1} \
        CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ   $FCLK0_MHZ \
        CONFIG.PCW_FPGA1_PERIPHERAL_FREQMHZ   $FCLK1_MHZ \
        CONFIG.PCW_EN_RST0_PORT               {1} \
        \
        CONFIG.PCW_USE_M_AXI_GP0              {1} \
        CONFIG.PCW_USE_S_AXI_HP0              {1} \
        CONFIG.PCW_USE_S_AXI_HP1              {1} \
        CONFIG.PCW_S_AXI_HP0_DATA_WIDTH       {64} \
        CONFIG.PCW_S_AXI_HP1_DATA_WIDTH       {64} \
        \
        CONFIG.PCW_USE_FABRIC_INTERRUPT       {1} \
        CONFIG.PCW_IRQ_F2P_INTR               {1} \
    ] $ps7_cell
}
