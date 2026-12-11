#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# vc707/program.sh [FILE.bit] - load the bitstream (default
# build/vc707/ss20_vc707.bit) into the board over JTAG. Vivado from VIVADO
# (its directory) or the PATH, as for build.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIT="$(realpath "${1:-$ROOT/build/vc707/ss20_vc707.bit}")"
[ -r "$BIT" ] || { echo "no bitstream $BIT" >&2; exit 2; }
if [ -n "${VIVADO:-}" ]; then set +u; . "$VIVADO/settings64.sh"; set -u; fi
command -v vivado >/dev/null || { echo "vivado not found: set VIVADO to its directory" >&2; exit 2; }
cd "${TMPDIR:-/tmp}"
vivado -mode batch -nojournal -nolog -source "$ROOT/vc707/program.tcl" -tclargs "$BIT"
