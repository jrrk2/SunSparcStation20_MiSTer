#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# vc707/build.sh [--rom FILE] [--ncpu N] [--spi] [--mhz N] [--synth] - build the VC707 bitstream.
#
#   --rom FILE   the boot PROM image built into the bitstream (default
#                releases/boot.rom, OpenBIOS; up to 512 KB). A bitstream
#                with Sun's PROM in it is for your own board only.
#   --ncpu N     CPU modules (default 2)
#   --spi        the SD card in SPI mode (sd_card) rather than SD mode on
#                four data lines (sd_native)
#   --mhz N      clk_sys, the machine's clock: 60 (default), 75, 80 or 100.
#                Anything but 60 is an experiment and builds in
#                build/vc707-N/
#   --synth      stop after synthesis
#
# Vivado comes from VIVADO (the settings directory, e.g.
# /opt/Xilinx/Vivado/2020.2), else from the PATH. The DDR3 controller is
# generated from the VC707 board files of that installation, or of another
# version beside it, or VC707_MIG_PRJ (their mig.prj,
# with the port made the native user interface and the clock pins left to
# the top level), so nothing of Xilinx's is kept in this repository.
# Output: build/vc707/ss20_vc707.bit and the reports beside it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROM="$ROOT/releases/boot.rom"
NCPU=2
STAGE=bit
SD_NATIVE=1
MHZ=60
while [ $# -gt 0 ]; do
    case "$1" in
        --rom)   ROM="$2"; shift 2 ;;
        --ncpu)  NCPU="$2"; shift 2 ;;
        --spi)   SD_NATIVE=0; shift ;;
        --mhz)   MHZ="$2"; shift 2 ;;
        --synth) STAGE=synth; shift ;;
        *) echo "usage: $0 [--rom FILE] [--ncpu N] [--spi] [--mhz N] [--synth]" >&2; exit 2 ;;
    esac
done

if [ -n "${VIVADO:-}" ]; then
    # shellcheck disable=SC1091
    set +u; . "$VIVADO/settings64.sh"; set -u
fi
command -v vivado >/dev/null || { echo "vivado not found: set VIVADO to its directory" >&2; exit 2; }
VROOT="$(cd "$(dirname "$(command -v vivado)")/.." && pwd)"

BUILD="$ROOT/build/vc707"
[ "$MHZ" = 60 ] || BUILD="$BUILD-$MHZ"
case "$MHZ" in 60|75|80|100) ;; *) echo "--mhz: 60, 75, 80 or 100" >&2; exit 2 ;; esac
mkdir -p "$BUILD"

# the PROM image as $readmemh words in hps_io's layout: the byte at the even
# address in bits 7:0
[ -r "$ROM" ] || { echo "no ROM image $ROM" >&2; exit 2; }
ROM_BYTES=$(python3 - "$ROM" "$BUILD/boot_rom.mem" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read()
if len(d) > 512 * 1024:
    sys.exit("the ROM image is larger than 512 KB")
n = len(d)
d += b'\0' * (n & 1)
with open(sys.argv[2], 'w') as f:
    for i in range(0, len(d), 2):
        f.write('%02x%02x\n' % (d[i + 1], d[i]))
print(n)
PY
)

# the MIG's project: the board's, with our changes
# (VC707_MIG_PRJ names it; else this Vivado's board files; else those of
# another version installed beside it: 2021.1 ships without them)
PRJ="${VC707_MIG_PRJ:-}"
[ -n "$PRJ" ] || PRJ=$(ls -d "$VROOT"/data/boards/board_files/vc707/*/mig.prj 2>/dev/null | sort -V | tail -1 || true)
[ -n "$PRJ" ] || PRJ=$(ls -d "$VROOT"/../*/data/boards/board_files/vc707/*/mig.prj 2>/dev/null | sort -V | tail -1 || true)
[ -n "$PRJ" ] || { echo "no VC707 board files (mig.prj) found: set VC707_MIG_PRJ" >&2; exit 2; }
python3 - "$PRJ" "$BUILD/mig_ddr3.prj" <<'PY'
import re, sys
s = open(sys.argv[1], encoding='utf-8-sig').read()
def sub(pat, rep, count=1):
    global s
    s, n = re.subn(pat, rep, s, flags=re.S)
    if n < count:
        sys.exit("mig.prj: nothing matches %r" % pat)
sub(r'<ModuleName>.*?</ModuleName>', '<ModuleName>mig_ddr3</ModuleName>')
# the clock comes from the top level's buffer, which also feeds the MMCM
sub(r'<SystemClock>.*?</SystemClock>', '<SystemClock>No Buffer</SystemClock>')
sub(r'[ \t]*<Pin [^>]*name="sys_clk_[np]"/>\n', '', 2)
sub(r'[ \t]*<Pin [^>]*name="sys_rst"/>\n', '')
sub(r'<System_Clock>.*?</System_Clock>',
    '<System_Clock>\n      <Pin Bank="Select Bank" PADName="No connect" name="sys_clk_i"/>\n    </System_Clock>')
# the native user interface, no spare clocks
sub(r'<PortInterface>.*?</PortInterface>', '<PortInterface>NATIVE</PortInterface>')
sub(r'[ \t]*<AXIParameters>.*?</AXIParameters>\n', '')
sub(r'<UIExtraClocks>.*?</UIExtraClocks>', '<UIExtraClocks>0</UIExtraClocks>')
open(sys.argv[2], 'w').write(s)
PY

cd "$BUILD"
echo "ROM $ROM ($ROM_BYTES bytes), $NCPU CPU modules, stage $STAGE, $(vivado -version | head -1)"
vivado -mode batch -nojournal -log "$BUILD/vivado_$STAGE.log" \
    -source "$ROOT/vc707/build.tcl" -tclargs "$BUILD" "$ROM_BYTES" "$NCPU" "$STAGE" "$SD_NATIVE" "$MHZ"
