#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# vc707/sim/run.sh [--rom FILE] [--litedram] [--build-only] [+cycles=N] [+send=TEXT]
#
# The VC707 top level under Verilator: vc707/ss20_vc707.sv with stand-ins
# for the Xilinx parts (xilinx_sim.sv), the bench tb_ss20_vc707.sv around
# it. It boots the PROM (default releases/boot.rom) to its prompt on the
# console and prints what the console shows; see the bench for the options.
# The model is built in build/vc707/sim/.
#
# --litedram builds the open flow's top (SS20_LITEDRAM): litedram_boot and
# the DDR3 start-up program (vc707/ddrinit, built with DDRINIT_SIM: the
# stand-in core, litedram_sim.sv, has no PHY to level, so the program checks
# the register path and the memory and sets init_done), the hand-over, the
# PROM sent again, and the machine on litedram_ui's memory.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ROM="$ROOT/releases/boot.rom"
RUN=1
LD=0
ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --rom) ROM="$2"; shift 2 ;;
        --build-only) RUN=0; shift ;;
        --litedram) LD=1; shift ;;
        +*) ARGS+=("$1"); shift ;;
        *) echo "usage: $0 [--rom FILE] [--litedram] [--build-only] [+cycles=N] [+send=TEXT]" >&2; exit 2 ;;
    esac
done
OBJ="$ROOT/build/vc707/sim"
MDIR="$OBJ/obj"
[ "$LD" = 1 ] && MDIR="$OBJ/obj-litedram"
mkdir -p "$OBJ"
cd "$ROOT"

ROM_BYTES=$(python3 - "$ROM" "$OBJ/boot_rom.mem" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read()
n = len(d)
d += b'\0' * (n & 1)
with open(sys.argv[2], 'w') as f:
    for i in range(0, len(d), 2):
        f.write('%02x%02x\n' % (d[i + 1], d[i]))
print(n)
PY
)

LDARGS=()
if [ "$LD" = 1 ]; then
    python3 "$ROOT/vc707/ddrinit/build.py" --sim --out "$OBJ/ddrinit" > /dev/null
    cp "$OBJ/ddrinit/ddrinit.mem" "$OBJ/ddrinit.mem"
    LDARGS=(+define+SS20_LITEDRAM vc707/sim/litedram_sim.sv)
fi

SRCS=()
while read -r f; do SRCS+=("$f"); done \
    < <(sed -n 's/^set_global_assignment -name SYSTEMVERILOG_FILE \(rtl\/.*\.sv\)$/\1/p' files.qip)

verilator --binary --timing --timescale 1ns/1ps -j "${SIM_JOBS:-0}" \
    -O3 --x-assign fast --x-initial fast --noassert \
    -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Wno-MULTIDRIVENPROC -Wno-BLKSEQ -Wno-ZERODLY \
    -CFLAGS "-O2" -MAKEFLAGS "OPT_FAST=-O2 OPT_SLOW=-O1" \
    "+define+ROM_BYTES=$ROM_BYTES" \
    --top-module tb_ss20_vc707 --Mdir "$MDIR" -o Vtb_ss20_vc707 \
    -Irtl/vc707/sdhost rtl/vc707/sdhost/sdhost.vlt rtl/vc707/sdhost/sd_*.v rtl/vc707/sdhost/sd_*.sv \
    "${SRCS[@]}" rtl/lib/async_fifo.sv rtl/vc707/*.sv vc707/ss20_vc707.sv \
    rtl/vc707/eth/eth_mac_1g.sv rtl/vc707/eth/axis_gmii_rx.sv rtl/vc707/eth/axis_gmii_tx.sv rtl/vc707/eth/rgmii_lfsr.sv \
    vc707/sim/xilinx_sim.sv "${LDARGS[@]}" rtl/vc707/tb/tb_sd_native.sv rtl/tb/tb_pkg.sv vc707/sim/tb_ss20_vc707.sv \
    > "$MDIR.build.log" 2>&1 || { grep -v '^- ' "$MDIR.build.log" | tail -30; exit 1; }
[ "$RUN" = 1 ] || exit 0
exec "$MDIR/Vtb_ss20_vc707" "${ARGS[@]}"
