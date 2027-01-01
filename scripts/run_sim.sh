#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIM_DIR="$ROOT_DIR/build/sim"
mkdir -p "$SIM_DIR"
cd "$SIM_DIR"

if ! command -v xvlog >/dev/null 2>&1; then
    source /data/Xilinx/2026.2/Vivado/settings64.sh
fi

# Debian/Ubuntu multiarch library path for Vivado bundled gcc/ld in xelab
export LIBRARY_PATH="/usr/lib/x86_64-linux-gnu${LIBRARY_PATH:+:$LIBRARY_PATH}"

GLBL="$XILINX_VIVADO/data/verilog/src/glbl.v"

run_tb() {
    local tb_name="$1"
    shift
    echo "============================================================"
    echo "Running xsim testbench: $tb_name"
    echo "============================================================"
    xvlog -work work "$@" "$GLBL" > "${tb_name}_xvlog.log" 2>&1
    xelab -debug off -timescale 1ns/1ps -L unisims_ver -L unimacro_ver -L secureip \
        work."$tb_name" work.glbl -s "${tb_name}_sim" > "${tb_name}_xelab.log" 2>&1
    xsim "${tb_name}_sim" -R | tee "${tb_name}_xsim.log"
    if ! grep -q "PASS: ${tb_name}" "${tb_name}_xsim.log"; then
        echo "ERROR: ${tb_name} FAILED!"
        exit 1
    fi
}

run_tb tb_ad9434_spi \
    "$ROOT_DIR/rtl/ad9434_spi_master.v" \
    "$ROOT_DIR/tb/tb_ad9434_spi.v"

run_tb tb_adc_lvds_rx \
    "$ROOT_DIR/rtl/adc_lvds_rx.v" \
    "$ROOT_DIR/tb/tb_adc_lvds_rx.v"

run_tb tb_scope_trigger_acq \
    "$ROOT_DIR/rtl/async_fifo.v" \
    "$ROOT_DIR/rtl/scope_decimator.v" \
    "$ROOT_DIR/rtl/axi4_burst_writer.v" \
    "$ROOT_DIR/rtl/scope_trigger_acq.v" \
    "$ROOT_DIR/tb/tb_scope_trigger_acq.v"

echo "============================================================"
echo "ALL 3 XSIM TESTBENCHES PASSED!"
echo "============================================================"
