#===============================================================================
# Makefile for XAVIER-001 (XC7Z020-CLG484) + Dual AD9434 500 MSPS Oscilloscope
#===============================================================================

VIVADO_SETTINGS ?= /data/Xilinx/2026.2/Vivado/settings64.sh
VITIS_SETTINGS  ?= /data/Xilinx/2026.2/Vitis/settings64.sh
PART            ?= xc7z020clg484-1
BANK_VCCO       ?= 3V3

.PHONY: all pinout sim build vitis sw clean

all: sim build vitis sw

pinout:
	bash -c 'source $(VIVADO_SETTINGS) && vivado -mode batch -nojournal -nolog \
		-source scripts/gen_pinout_xdc.tcl \
		-tclargs $(PART) $(BANK_VCCO) constraints/pinout_auto.xdc build/reports/pinout_table.txt'

sim:
	bash scripts/run_sim.sh

build:
	bash -c 'source $(VIVADO_SETTINGS) && vivado -mode batch \
		-journal build/vivado_build.jou -log build/vivado_build.log \
		-source scripts/build.tcl -tclargs $(PART) $(BANK_VCCO)'

vitis:
	bash -c 'source $(VITIS_SETTINGS) && vitis -s scripts/build_vitis.py \
		build/output/zynq_scope_ad9434_$(PART)_$(BANK_VCCO).xsa \
		build/output/zynq_scope_ad9434_$(PART)_$(BANK_VCCO).bit'

sw:
	$(MAKE) -C sw

clean:
	rm -rf build/vivado_proj build/sim build/vivado_build.*
	$(MAKE) -C sw clean
