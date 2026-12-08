#!/usr/bin/env python3
"""
Deploy compiled LunaBIOS Stage 0 (startup.lua) to Computer ID 4 in 'Luna testing'
and optionally stage /boot + Safe HAL + Security Gate onto a specified cee_memory_module ID.
"""

import argparse
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_SAVE = (
    "/home/earth/mclaunchers/curseforge/minecraft/Instances/"
    "Aeronautics Proceeded/saves/Luna testing/computercraft"
)


def main() -> int:
    parser = argparse.ArgumentParser(description="Deploy LunaBIOS Stage 0 and optional /boot files.")
    parser.add_argument("--cc-dir", default=DEFAULT_SAVE, help="Path to world computercraft/ folder")
    parser.add_argument("--computer-id", type=int, default=4, help="Computer ID (default: 4)")
    parser.add_argument("--mem-id", type=int, default=None, help="Optional cee_memory_module ID for /boot")
    args = parser.parse_args()

    blade_src = os.path.join(ROOT, "dist", "blade", "startup.lua")
    if not os.path.isfile(blade_src):
        print("Run tools/build_bios.py first.", file=sys.stderr)
        return 1

    comp_dir = os.path.join(args.cc_dir, "computer", str(args.computer_id))
    os.makedirs(comp_dir, exist_ok=True)
    dst_startup = os.path.join(comp_dir, "startup.lua")
    shutil.copy2(blade_src, dst_startup)
    print(f"Deployed Stage 0 ({os.path.getsize(dst_startup)} B) -> {dst_startup}")

    if args.mem_id is not None:
        mem_dir = os.path.join(args.cc_dir, "cee_memory_module", str(args.mem_id))
        if not os.path.isdir(mem_dir):
            print(f"Memory module folder does not exist yet: {mem_dir}", file=sys.stderr)
            return 1
        boot_dir = os.path.join(mem_dir, "boot")
        os.makedirs(os.path.join(boot_dir, "grub"), exist_ok=True)
        shutil.copy2(os.path.join(ROOT, "src", "boot", "stage1.lua"), os.path.join(boot_dir, "grub", "boot.lua"))
        shutil.copy2(os.path.join(ROOT, "src", "boot", "grub.cfg"), os.path.join(boot_dir, "grub", "grub.cfg"))
        shutil.copy2(os.path.join(ROOT, "src", "bios", "setup_ui.lua"), os.path.join(boot_dir, "bios_setup.lua"))
        for sub in ("core", "hal", "security", "blk", "fs", "kernel", "user", "boot", "pkg"):
            dst_sub = os.path.join(mem_dir, "src", sub)
            if os.path.exists(dst_sub):
                shutil.rmtree(dst_sub)
            shutil.copytree(os.path.join(ROOT, "src", sub), dst_sub)
        print(f"Staged Stage 1 + Safe HAL + Security Gate -> {mem_dir}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
