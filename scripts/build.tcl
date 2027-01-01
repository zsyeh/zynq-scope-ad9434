#===============================================================================
# scripts/build.tcl
# End-to-end non-interactive Vivado build flow:
#   1. Create project & Zynq-7000 Block Design (PS7 + GP0 + HP0 + HP1 + IRQ)
#   2. Auto-resolve XC7Z020-CLG484 pinout via get_package_pins -> pinout_auto.xdc
#   3. Run synth_design -> opt_design -> place_design -> route_design
#   4. Generate timing, utilization, DRC, methodology, clock reports
#   5. Emit bitstream (.bit) and hardware platform (.xsa)
#
# Usage:
#   vivado -mode batch -source scripts/build.tcl -tclargs [PART] [BANK_VCCO]
#   Defaults: PART=xc7z020clg484-2, BANK_VCCO=3V3
#===============================================================================

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize "$script_dir/.."]

set PART      [expr {[llength $argv] >= 1 && [lindex $argv 0] ne "" ? [lindex $argv 0] : "xc7z020clg484-2"}]
set BANK_VCCO [expr {[llength $argv] >= 2 && [lindex $argv 1] ne "" ? [lindex $argv 1] : "3V3"}]

set proj_name "zynq_scope_ad9434"
set build_dir "$root_dir/build"
set proj_dir  "$build_dir/vivado_proj"
set rpt_dir   "$build_dir/reports"
set out_dir   "$build_dir/output"

file mkdir $build_dir $rpt_dir $out_dir

puts "========================================================================="
puts "Building $proj_name"
puts "  PART      : $PART"
puts "  BANK_VCCO : $BANK_VCCO"
puts "  ROOT_DIR  : $root_dir"
puts "========================================================================="

#-------------------------------------------------------------------------------
# 1. Auto-Resolve XC7Z020-CLG484 Pinout via get_package_pins -> pinout_auto.xdc
#-------------------------------------------------------------------------------
source "$script_dir/gen_pinout_xdc.tcl"
set pinout_xdc   "$root_dir/constraints/pinout_auto.xdc"
set pinout_table "$rpt_dir/pinout_table.txt"

create_project -in_memory -part $PART
link_design -part $PART
generate_pinout_xdc $PART $BANK_VCCO $pinout_xdc $pinout_table
close_design
close_project

#-------------------------------------------------------------------------------
# 2. Create Project
#-------------------------------------------------------------------------------
create_project -force $proj_name $proj_dir -part $PART
set_property target_language Verilog [current_project]

#-------------------------------------------------------------------------------
# 3. Create Block Design (system_bd)
#-------------------------------------------------------------------------------
source "$script_dir/ps7_board_cfg.tcl"
create_bd_design "system_bd"

set ps7 [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 processing_system7_0]
apply_ps7_board_config $ps7

# Processor System Reset for 125 MHz PL clock
set rst_sys [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_0]

# Protocol converters:
#   GP0 (AXI3) -> AXI4-Lite for axi_scope_ctrl
#   HP0/HP1 external AXI4 -> AXI3 for PS7 S_AXI_HP0/HP1
set pc_gp0 [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter:2.1 axi_pc_gp0]
set_property -dict [list \
    CONFIG.SI_PROTOCOL {AXI3} \
    CONFIG.MI_PROTOCOL {AXI4LITE} \
    CONFIG.DATA_WIDTH  {32} \
] $pc_gp0

set pc_hp0 [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter:2.1 axi_pc_hp0]
set_property -dict [list \
    CONFIG.SI_PROTOCOL {AXI4} \
    CONFIG.MI_PROTOCOL {AXI3} \
    CONFIG.DATA_WIDTH  {64} \
] $pc_hp0

set pc_hp1 [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter:2.1 axi_pc_hp1]
set_property -dict [list \
    CONFIG.SI_PROTOCOL {AXI4} \
    CONFIG.MI_PROTOCOL {AXI3} \
    CONFIG.DATA_WIDTH  {64} \
] $pc_hp1

# Export PS7 DDR & FIXED_IO
make_bd_intf_pins_external -name "DDR"      [get_bd_intf_pins processing_system7_0/DDR]
make_bd_intf_pins_external -name "FIXED_IO" [get_bd_intf_pins processing_system7_0/FIXED_IO]

# Export Clocks, Reset, and IRQ
set p_clk125 [create_bd_port -dir O -type clk pl_clk_125m]
set p_clk200 [create_bd_port -dir O -type clk pl_clk_200m]
set p_rstn   [create_bd_port -dir O -from 0 -to 0 -type rst pl_rst_n]
set p_irq    [create_bd_port -dir I -from 0 -to 0 -type intr irq_f2p]

connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] \
    $p_clk125 \
    [get_bd_pins processing_system7_0/M_AXI_GP0_ACLK] \
    [get_bd_pins processing_system7_0/S_AXI_HP0_ACLK] \
    [get_bd_pins processing_system7_0/S_AXI_HP1_ACLK] \
    [get_bd_pins proc_sys_reset_0/slowest_sync_clk] \
    [get_bd_pins axi_pc_gp0/aclk] \
    [get_bd_pins axi_pc_hp0/aclk] \
    [get_bd_pins axi_pc_hp1/aclk]

connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK1] $p_clk200
connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N] [get_bd_pins proc_sys_reset_0/ext_reset_in]
connect_bd_net [get_bd_pins proc_sys_reset_0/peripheral_aresetn] \
    $p_rstn \
    [get_bd_pins axi_pc_gp0/aresetn] \
    [get_bd_pins axi_pc_hp0/aresetn] \
    [get_bd_pins axi_pc_hp1/aresetn]
connect_bd_net $p_irq [get_bd_pins processing_system7_0/IRQ_F2P]

# Connect AXI interfaces
connect_bd_intf_net [get_bd_intf_pins processing_system7_0/M_AXI_GP0] [get_bd_intf_pins axi_pc_gp0/S_AXI]
make_bd_intf_pins_external -name "M_AXI_CTRL" [get_bd_intf_pins axi_pc_gp0/M_AXI]

connect_bd_intf_net [get_bd_intf_pins axi_pc_hp0/M_AXI] [get_bd_intf_pins processing_system7_0/S_AXI_HP0]
make_bd_intf_pins_external -name "S_AXI_HP0" [get_bd_intf_pins axi_pc_hp0/S_AXI]

connect_bd_intf_net [get_bd_intf_pins axi_pc_hp1/M_AXI] [get_bd_intf_pins processing_system7_0/S_AXI_HP1]
make_bd_intf_pins_external -name "S_AXI_HP1" [get_bd_intf_pins axi_pc_hp1/S_AXI]

set m_ctrl [get_bd_intf_ports M_AXI_CTRL]
set s_hp0  [get_bd_intf_ports S_AXI_HP0]
set s_hp1  [get_bd_intf_ports S_AXI_HP1]

set_property CONFIG.ASSOCIATED_BUSIF {M_AXI_CTRL:S_AXI_HP0:S_AXI_HP1} $p_clk125
set_property CONFIG.FREQ_HZ 125000000 $m_ctrl
set_property CONFIG.FREQ_HZ 125000000 $s_hp0
set_property CONFIG.FREQ_HZ 125000000 $s_hp1

# Assign AXI addresses
assign_bd_address -offset 0x43C00000 -range 0x00010000 -target_address_space [get_bd_addr_spaces processing_system7_0/Data] [get_bd_addr_segs M_AXI_CTRL/Reg] -force
assign_bd_address -offset 0x00000000 -range 0x40000000 -target_address_space [get_bd_addr_spaces S_AXI_HP0] [get_bd_addr_segs processing_system7_0/S_AXI_HP0/HP0_DDR_LOWOCM] -force
assign_bd_address -offset 0x00000000 -range 0x40000000 -target_address_space [get_bd_addr_spaces S_AXI_HP1] [get_bd_addr_segs processing_system7_0/S_AXI_HP1/HP1_DDR_LOWOCM] -force

validate_bd_design
save_bd_design
generate_target all [get_files "$proj_dir/${proj_name}.srcs/sources_1/bd/system_bd/system_bd.bd"]

#-------------------------------------------------------------------------------
# 4. Add RTL Sources
#-------------------------------------------------------------------------------
add_files -norecurse [list \
    "$root_dir/rtl/ad9434_spi_master.v" \
    "$root_dir/rtl/async_fifo.v" \
    "$root_dir/rtl/adc_lvds_rx.v" \
    "$root_dir/rtl/scope_decimator.v" \
    "$root_dir/rtl/axi4_burst_writer.v" \
    "$root_dir/rtl/scope_trigger_acq.v" \
    "$root_dir/rtl/axi_scope_ctrl.v" \
    "$root_dir/rtl/scope_pl_top.v" \
    "$root_dir/rtl/system_top.v" \
]
set_property top system_top [current_fileset]
update_compile_order -fileset sources_1

#-------------------------------------------------------------------------------
# 5. Add Constraints (auto-generated pinout + timing)
#-------------------------------------------------------------------------------
add_files -fileset constrs_1 -norecurse [list \
    $pinout_xdc \
    "$root_dir/constraints/timing.xdc" \
]

#-------------------------------------------------------------------------------
# 6. Run Synthesis & Implementation (Non-Interactive)
#-------------------------------------------------------------------------------
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY rebuilt [get_runs synth_1]
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE Default [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED false [get_runs impl_1]
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    error "Synthesis failed!"
}

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "Implementation / Bitstream generation failed!"
}

#-------------------------------------------------------------------------------
# 7. Open Implemented Design, Generate Reports, Export .bit & .xsa
#-------------------------------------------------------------------------------
open_run impl_1

report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -file "$rpt_dir/timing_summary.rpt"
report_utilization -file "$rpt_dir/utilization.rpt"
report_utilization -hierarchical -file "$rpt_dir/utilization_hier.rpt"
report_drc -file "$rpt_dir/drc.rpt"
report_methodology -file "$rpt_dir/methodology.rpt"
report_clock_networks -file "$rpt_dir/clock_networks.rpt"
report_io -file "$rpt_dir/io_placement.rpt"

set bit_src "$proj_dir/${proj_name}.runs/impl_1/system_top.bit"
set bit_dst "$out_dir/${proj_name}_${PART}_${BANK_VCCO}.bit"
set xsa_dst "$out_dir/${proj_name}_${PART}_${BANK_VCCO}.xsa"

file copy -force $bit_src $bit_dst
write_hw_platform -fixed -include_bit -force -file $xsa_dst

puts "========================================================================="
puts "BUILD SUCCEEDED!"
puts "  Bitstream : $bit_dst"
puts "  XSA       : $xsa_dst"
puts "  Reports   : $rpt_dir"
puts "========================================================================="
