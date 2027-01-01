#===============================================================================
# scripts/gen_pinout_xdc.tcl
# Auto-resolve XC7Z020-CLG484 physical BGA package pins from Xilinx logical pin
# names via get_package_pins and emit constraints/pinout_auto.xdc + summary table.
#===============================================================================

proc generate_pinout_xdc {part bank_vcco out_xdc out_table} {
    if {$bank_vcco ne "3V3" && $bank_vcco ne "2V5"} {
        error "Invalid BANK_VCCO='$bank_vcco'. Must be '3V3' or '2V5'."
    }

    if {$bank_vcco eq "2V5"} {
        set lvds_std  "LVDS_25"
        set diff_term "TRUE"
        set se_std    "LVCMOS25"
    } else {
        # UG471 / AR#43989: Bank VCCO=3.3V supports LVDS_25 inputs with DIFF_TERM=FALSE
        # using external 100-ohm termination resistors populated on the carrier board.
        set lvds_std  "LVDS_25"
        set diff_term "FALSE"
        set se_std    "LVCMOS33"
    }

    # Helper to resolve exact logical pin name -> {ball bank pin_func}
    proc resolve_pin {logical_name} {
        set matches [get_package_pins -quiet -filter "PIN_FUNC == \"$logical_name\""]
        if {[llength $matches] == 0} {
            set matches [get_package_pins -quiet -filter "PIN_FUNC =~ \"*${logical_name}*\""]
        }
        if {[llength $matches] == 0} {
            # Handle optional middle qualifiers like _VREF_ / _ADxP_ (e.g. IO_L14P_T2_SRCC_35 -> IO_L14P_T2_*_35)
            if {[regexp {^(IO_L[0-9]+[PN]_T[0-9]+)_.*_([0-9]+)$} $logical_name -> core bank_num]} {
                set matches [get_package_pins -quiet -filter "PIN_FUNC =~ \"${core}_*_${bank_num}\" && BANK == $bank_num"]
            } elseif {[regexp {^(.*)_([0-9]+)$} $logical_name -> prefix bank_num]} {
                set matches [get_package_pins -quiet -filter "PIN_FUNC =~ \"${prefix}_*_${bank_num}\" && BANK == $bank_num"]
            }
        }
        if {[llength $matches] != 1} {
            error "Pin lookup for '$logical_name' returned [llength $matches] matches: $matches"
        }
        set pin_obj [lindex $matches 0]
        set ball [get_property NAME $pin_obj]
        set bank [get_property BANK $pin_obj]
        set func [get_property PIN_FUNC $pin_obj]
        return [list $ball $bank $func]
    }

    # Differential LVDS pairs: {port_p port_n logical_p logical_n note}
    # NOTE on ADCI_D5: PCB swaps P/N (ADC D5_P -> FPGA IO_L21N_T3_DQS_34, ADC D5_N -> FPGA IO_L21P_T3_DQS_34).
    # In 7-Series SelectIO, IBUFDS.I must map to FPGA physical P pin and IBUFDS.IB to physical N pin.
    # RTL adc_lvds_rx (CH1) applies INV_MASK=12'b0000_0010_0000 to restore bit[5] polarity.
    set lvds_pairs {
        {adi_dco_p      adi_dco_n      IO_L12P_T1_MRCC_34      IO_L12N_T1_MRCC_34      "CH1 DCO (Bank34 MRCC)"}
        {adci_d_p[0]    adci_d_n[0]    IO_L20P_T3_34           IO_L20N_T3_34           "CH1 D0"}
        {adci_d_p[1]    adci_d_n[1]    IO_L23P_T3_34           IO_L23N_T3_34           "CH1 D1"}
        {adci_d_p[2]    adci_d_n[2]    IO_L24P_T3_34           IO_L24N_T3_34           "CH1 D2"}
        {adci_d_p[3]    adci_d_n[3]    IO_L16P_T2_34           IO_L16N_T2_34           "CH1 D3"}
        {adci_d_p[4]    adci_d_n[4]    IO_L19P_T3_34           IO_L19N_T3_34           "CH1 D4"}
        {adci_d_p[5]    adci_d_n[5]    IO_L21P_T3_DQS_34       IO_L21N_T3_DQS_34       "CH1 D5 (PCB P/N SWAPPED! RTL inverts bit[5])"}
        {adci_d_p[6]    adci_d_n[6]    IO_L17P_T2_34           IO_L17N_T2_34           "CH1 D6"}
        {adci_d_p[7]    adci_d_n[7]    IO_L22P_T3_34           IO_L22N_T3_34           "CH1 D7"}
        {adci_d_p[8]    adci_d_n[8]    IO_L5P_T0_34            IO_L5N_T0_34            "CH1 D8"}
        {adci_d_p[9]    adci_d_n[9]    IO_L7P_T1_34            IO_L7N_T1_34            "CH1 D9"}
        {adci_d_p[10]   adci_d_n[10]   IO_L6P_T0_34            IO_L6N_T0_34            "CH1 D10"}
        {adci_d_p[11]   adci_d_n[11]   IO_L8P_T1_34            IO_L8N_T1_34            "CH1 D11"}

        {adii_dco_p     adii_dco_n     IO_L12P_T1_MRCC_35      IO_L12N_T1_MRCC_35      "CH2 DCO (Bank35 MRCC)"}
        {adii_d_p[0]    adii_d_n[0]    IO_L8P_T1_AD10P_35      IO_L8N_T1_AD10N_35      "CH2 D0"}
        {adii_d_p[1]    adii_d_n[1]    IO_L9P_T1_DQS_AD3P_35   IO_L9N_T1_DQS_AD3N_35   "CH2 D1"}
        {adii_d_p[2]    adii_d_n[2]    IO_L7P_T1_AD2P_35       IO_L7N_T1_AD2N_35       "CH2 D2"}
        {adii_d_p[3]    adii_d_n[3]    IO_L11P_T1_SRCC_35      IO_L11N_T1_SRCC_35      "CH2 D3"}
        {adii_d_p[4]    adii_d_n[4]    IO_L17P_T2_35           IO_L17N_T2_35           "CH2 D4"}
        {adii_d_p[5]    adii_d_n[5]    IO_L10P_T1_AD11P_35     IO_L10N_T1_AD11N_35     "CH2 D5"}
        {adii_d_p[6]    adii_d_n[6]    IO_L18P_T2_35           IO_L18N_T2_35           "CH2 D6"}
        {adii_d_p[7]    adii_d_n[7]    IO_L5P_T0_AD9P_35       IO_L5N_T0_AD9N_35       "CH2 D7"}
        {adii_d_p[8]    adii_d_n[8]    IO_L15P_T2_DQS_35       IO_L15N_T2_DQS_35       "CH2 D8"}
        {adii_d_p[9]    adii_d_n[9]    IO_L16P_T2_35           IO_L16N_T2_35           "CH2 D9"}
        {adii_d_p[10]   adii_d_n[10]   IO_L22P_T3_35           IO_L22N_T3_35           "CH2 D10"}
        {adii_d_p[11]   adii_d_n[11]   IO_L14P_T2_SRCC_35      IO_L14N_T2_SRCC_35      "CH2 D11"}
    }

    # Single-ended FMC control / SPI / clock / trigger pins (all Bank 34)
    set se_pins {
        {clk_od0         IO_L2P_T0_34              "CDCM61002 OD0 (1=250M, 0=500M)"}
        {fmc_csb1        IO_L3P_T0_DQS_PUDC_B_34   "CH1 AD9434 SPI CSB (active-low)"}
        {fmc_csb2        IO_L3N_T0_DQS_34          "CH2 AD9434 SPI CSB (active-low)"}
        {ada_sck         IO_25_34                  "Shared AD9434 SPI SCLK (FMC_LA30_P)"}
        {ada_sdio        IO_L11N_T1_SRCC_34        "Shared AD9434 3-wire SPI SDIO (FMC_LA31_N)"}
        {fmc_prsnt_m2c_l IO_L1N_T0_34              "FMC Present detect (active-low)"}
        {fmc_scl         IO_L2N_T0_34              "FMC I2C SCL"}
        {fmc_sda         IO_L1P_T0_34              "FMC I2C SDA"}
        {ext_trig_in     IO_0_34                   "RF3 SMA External Trigger In (FMC_LA14_P)"}
        {cal_trig_out    IO_L4P_T0_34              "RF4 SMA Trigger Out / 1kHz Cal (FMC_LA33_P)"}
    }

    file mkdir [file dirname $out_xdc]
    file mkdir [file dirname $out_table]
    set fx [open $out_xdc w]
    set ft [open $out_table w]

    puts $fx "#==============================================================================="
    puts $fx "# Auto-generated by scripts/gen_pinout_xdc.tcl"
    puts $fx "# Target Part : $part"
    puts $fx "# BANK_VCCO   : $bank_vcco (LVDS=$lvds_std, DIFF_TERM=$diff_term, SE=$se_std)"
    puts $fx "#==============================================================================="
    puts $fx ""

    set hdr [format "%-18s | %-25s | %-6s | %-4s | %-10s | %s" "Signal" "Logical Pin" "Ball" "Bank" "IOSTD" "Notes"]
    set sep [string repeat "-" 105]
    puts $ft $hdr
    puts $ft $sep
    puts "\n=== Resolved CLG484 Pinout ($part, BANK_VCCO=$bank_vcco) ==="
    puts $hdr
    puts $sep

    array set used_balls {}

    foreach pair $lvds_pairs {
        lassign $pair port_p port_n log_p log_n note
        lassign [resolve_pin $log_p] ball_p bank_p func_p
        lassign [resolve_pin $log_n] ball_n bank_n func_n

        if {[info exists used_balls($ball_p)]} {
            error "Duplicate ball assignment: $ball_p ($port_p vs $used_balls($ball_p))"
        }
        if {[info exists used_balls($ball_n)]} {
            error "Duplicate ball assignment: $ball_n ($port_n vs $used_balls($ball_n))"
        }
        set used_balls($ball_p) $port_p
        set used_balls($ball_n) $port_n

        puts $fx "# $note"
        puts $fx "set_property PACKAGE_PIN $ball_p \[get_ports \{$port_p\}\]"
        puts $fx "set_property PACKAGE_PIN $ball_n \[get_ports \{$port_n\}\]"
        puts $fx "set_property IOSTANDARD $lvds_std \[get_ports \{$port_p $port_n\}\]"
        puts $fx "set_property DIFF_TERM $diff_term \[get_ports \{$port_p $port_n\}\]"
        puts $fx ""

        set line_p [format "%-18s | %-25s | %-6s | %-4s | %-10s | %s" $port_p $func_p $ball_p $bank_p "$lvds_std" $note]
        set line_n [format "%-18s | %-25s | %-6s | %-4s | %-10s | %s" $port_n $func_n $ball_n $bank_n "$lvds_std" $note]
        puts $ft $line_p
        puts $ft $line_n
        puts $line_p
        puts $line_n
    }

    puts $fx "# Single-ended FMC control / SPI / Clock / Trigger (Bank 34)"
    foreach item $se_pins {
        lassign $item port log note
        lassign [resolve_pin $log] ball bank func

        if {[info exists used_balls($ball)]} {
            error "Duplicate ball assignment: $ball ($port vs $used_balls($ball))"
        }
        set used_balls($ball) $port

        puts $fx "# $note"
        puts $fx "set_property PACKAGE_PIN $ball \[get_ports \{$port\}\]"
        puts $fx "set_property IOSTANDARD $se_std \[get_ports \{$port\}\]"
        if {$port eq "fmc_prsnt_m2c_l" || $port eq "fmc_scl" || $port eq "fmc_sda"} {
            puts $fx "set_property PULLUP true \[get_ports \{$port\}\]"
        }
        puts $fx ""

        set line [format "%-18s | %-25s | %-6s | %-4s | %-10s | %s" $port $func $ball $bank $se_std $note]
        puts $ft $line
        puts $line
    }

    puts $fx "# Configuration voltage properties"
    puts $fx "set_property CFGBVS VCCO \[current_design\]"
    puts $fx "set_property CONFIG_VOLTAGE [expr {$bank_vcco eq "2V5" ? "2.5" : "3.3"}] \[current_design\]"

    close $fx
    close $ft
    puts $sep
    puts "Wrote $out_xdc and $out_table ([array size used_balls] pins total)."
}

# Allow standalone invocation:
#   vivado -mode batch -source scripts/gen_pinout_xdc.tcl -tclargs xc7z020clg484-2 3V3 constraints/pinout_auto.xdc build/reports/pinout_table.txt
if {[info script] eq $::argv0} {
    set part      [expr {[llength $argv] >= 1 ? [lindex $argv 0] : "xc7z020clg484-2"}]
    set bank_vcco [expr {[llength $argv] >= 2 ? [lindex $argv 1] : "3V3"}]
    set out_xdc   [expr {[llength $argv] >= 3 ? [lindex $argv 2] : "constraints/pinout_auto.xdc"}]
    set out_table [expr {[llength $argv] >= 4 ? [lindex $argv 3] : "build/reports/pinout_table.txt"}]
    create_project -in_memory -part $part
    link_design -part $part
    generate_pinout_xdc $part $bank_vcco $out_xdc $out_table
}
