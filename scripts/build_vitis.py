#!/usr/bin/env python3
"""
scripts/build_vitis.py
Non-interactive Vitis 2026.2 Unified CLI script to build:
  1. Bare-metal Platform component (zynq_fsbl + standalone_ps7_cortexa9_0 BSP)
  2. Bare-metal Application component (scope_app.elf from sw/src/scope_driver.c
     + sw/src/scope_baremetal_main.c)
  3. Bootable Zynq image BOOT.BIN via bootgen (FSBL + .bit + scope_app.elf)

Usage:
  vitis -s scripts/build_vitis.py [XSA_PATH] [BIT_PATH]
"""

import os
import shutil
import subprocess
import sys
import vitis

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR   = os.path.abspath(os.path.join(SCRIPT_DIR, ".."))
OUT_DIR    = os.path.join(ROOT_DIR, "build", "output")
WS_DIR     = os.path.join(ROOT_DIR, "build", "vitis_ws")

xsa_path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(OUT_DIR, "zynq_scope_ad9434_xc7z020clg484-1_3V3.xsa")
bit_path = sys.argv[2] if len(sys.argv) > 2 else os.path.join(OUT_DIR, "zynq_scope_ad9434_xc7z020clg484-1_3V3.bit")

xsa_path = os.path.abspath(xsa_path)
bit_path = os.path.abspath(bit_path)

if not os.path.isfile(xsa_path):
    raise FileNotFoundError(f"XSA not found: {xsa_path}")
if not os.path.isfile(bit_path):
    raise FileNotFoundError(f"Bitstream not found: {bit_path}")

if os.path.exists(WS_DIR):
    shutil.rmtree(WS_DIR)
os.makedirs(WS_DIR, exist_ok=True)

print("=========================================================================")
print("Vitis 2026.2 Bare-Metal Build")
print(f"  XSA       : {xsa_path}")
print(f"  BIT       : {bit_path}")
print(f"  WORKSPACE : {WS_DIR}")
print("=========================================================================")

client = vitis.create_client()
try:
    client.set_workspace(path=WS_DIR)

    # 1. Create & Build Platform (FSBL + standalone_ps7_cortexa9_0)
    plat_name = "scope_platform"
    platform = client.create_platform_component(
        name=plat_name,
        hw_design=xsa_path,
        os="standalone",
        cpu="ps7_cortexa9_0",
        domain_name="standalone_ps7_cortexa9_0",
    )
    platform.build()

    # Locate generated platform .xpfm and FSBL .elf
    xpfm_path = os.path.join(WS_DIR, plat_name, "export", plat_name, f"{plat_name}.xpfm")
    fsbl_elf = os.path.join(WS_DIR, plat_name, "export", plat_name, "sw", "boot", "fsbl.elf")
    if not os.path.isfile(fsbl_elf):
        # Fallback search inside workspace
        for r, _, files in os.walk(os.path.join(WS_DIR, plat_name)):
            for f in files:
                if f in ("fsbl.elf", "zynq_fsbl.elf"):
                    fsbl_elf = os.path.join(r, f)
                    break

    # 2. Create Application Component (empty_application -> import our C driver & main)
    app_name = "scope_app"
    app = client.create_app_component(
        name=app_name,
        platform=xpfm_path,
        domain="standalone_ps7_cortexa9_0",
        template="empty_application",
    )

    app_src_dir = os.path.join(WS_DIR, app_name, "src")
    os.makedirs(app_src_dir, exist_ok=True)
    for rel in (
        "sw/include/scope_regs.h",
        "sw/include/scope_driver.h",
        "sw/src/scope_driver.c",
        "sw/src/scope_baremetal_main.c",
    ):
        shutil.copy2(os.path.join(ROOT_DIR, rel), app_src_dir)

    app.build()

    app_elf = os.path.join(WS_DIR, app_name, "build", f"{app_name}.elf")
    if not os.path.isfile(app_elf):
        for r, _, files in os.walk(os.path.join(WS_DIR, app_name)):
            for f in files:
                if f.endswith(".elf"):
                    app_elf = os.path.join(r, f)
                    break
finally:
    vitis.dispose()

if not os.path.isfile(app_elf):
    raise FileNotFoundError(f"Application ELF not found after Vitis build: {app_elf}")
if not os.path.isfile(fsbl_elf):
    raise FileNotFoundError(f"FSBL ELF not found after Vitis build: {fsbl_elf}")

# Copy ELFs to build/output
tag = os.path.splitext(os.path.basename(xsa_path))[0]
out_app_elf  = os.path.join(OUT_DIR, f"{tag}_app.elf")
out_fsbl_elf = os.path.join(OUT_DIR, f"{tag}_fsbl.elf")
out_bif      = os.path.join(OUT_DIR, f"{tag}.bif")
out_boot_bin = os.path.join(OUT_DIR, f"{tag}_BOOT.BIN")

shutil.copy2(app_elf, out_app_elf)
shutil.copy2(fsbl_elf, out_fsbl_elf)

# 3. Package BOOT.BIN via bootgen
bif_text = f"""the_ROM_image:
{{
    [bootloader]{out_fsbl_elf}
    {bit_path}
    {out_app_elf}
}}
"""
with open(out_bif, "w") as f:
    f.write(bif_text)

subprocess.run(
    ["bootgen", "-arch", "zynq", "-image", out_bif, "-o", out_boot_bin, "-w", "on"],
    check=True,
)

print("=========================================================================")
print("VITIS BARE-METAL BUILD SUCCEEDED!")
print(f"  FSBL ELF : {out_fsbl_elf}")
print(f"  APP ELF  : {out_app_elf}")
print(f"  BOOT.BIN : {out_boot_bin}")
print("=========================================================================")
