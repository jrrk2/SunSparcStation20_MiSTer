# SPDX-License-Identifier: GPL-2.0-or-later
#
# build.tcl: the VC707 bitstream, in Vivado's non-project mode. Run by
# vc707/build.sh, which prepares the build directory (the PROM image as
# boot_rom.mem, the MIG's project file mig_ddr3.prj) and passes:
#
#   vivado -mode batch -source vc707/build.tcl -tclargs BUILD_DIR ROM_BYTES NCPU STAGE SD_NATIVE CLK_MHZ LITEDRAM
#
# STAGE is synth (stop after synthesis: a check of the sources and a first
# utilisation report) or bit (place, route, bitstream). LITEDRAM 1 builds
# the open flow's design (SS20_LITEDRAM: LiteDRAM and the start-up program,
# build.sh has put ddrinit/ and ddr3_pins.xdc in BUILD_DIR) and no MIG.
#
# The machine's sources are the ones files.qip lists for Quartus (under
# rtl/, in its order: packages first), so this build cannot drift from the
# MiSTer's; the board's own are added here.

lassign $argv build rom_bytes ncpu stage sd_native clk_mhz litedram
if {$litedram eq ""} { set litedram 0 }
set root  [file normalize [file join [file dirname [info script]] ..]]
set build [file normalize $build]
set part  xc7vx485tffg1761-2
set top   ss20_vc707

create_project -in_memory -part $part
set_param general.maxThreads 8

if {!$litedram} {
# ---------------------------------------------------------------- the MIG --
set ipdir [file join $build ip]
file mkdir $ipdir
create_ip -name mig_7series -vendor xilinx.com -library ip -module_name mig_ddr3 -dir $ipdir
set_property -dict [list \
    CONFIG.XML_INPUT_FILE [file join $build mig_ddr3.prj] \
    CONFIG.RESET_BOARD_INTERFACE {Custom} \
    CONFIG.MIG_DONT_TOUCH_PARAM {Custom} \
    CONFIG.BOARD_MIG_PARAM {Custom}] [get_ips mig_ddr3]
generate_target all [get_ips mig_ddr3]
synth_ip [get_ips mig_ddr3]

}

# ------------------------------------------------------------ the sources --
set fh [open [file join $root files.qip]]
set srcs {}
foreach line [split [read $fh] "\n"] {
    if {[regexp {SYSTEMVERILOG_FILE (rtl/\S+\.sv)} $line -> f]} { lappend srcs [file join $root $f] }
}
close $fh
lappend srcs [file join $root rtl lib async_fifo.sv]
foreach f [lsort [glob [file join $root rtl vc707 *.sv]]] { lappend srcs $f }
# (the SD host's bit engines, LGPL: rtl/vc707/sdhost/README.md)
foreach f [lsort [glob [file join $root rtl vc707 sdhost sd_*]]] {
    if {[file extension $f] ne ".h"} { lappend srcs $f }
}
# (the Ethernet MAC and SGMII PHY, MIT and BSD: rtl/vc707/eth/README.md)
foreach f [lsort [glob [file join $root rtl vc707 eth *.sv] [file join $root rtl vc707 eth *.v]]] { lappend srcs $f }
if {$litedram} { lappend srcs [file join $root rtl vc707 litedram litedram_core.v] }
lappend srcs [file join $root vc707 ss20_vc707.sv]
read_verilog -sv $srcs

read_xdc [file join $root vc707 ss20_vc707.xdc]
if {$litedram} {
    read_xdc [file join $build ddr3_pins.xdc]
    read_xdc [file join $root rtl vc707 litedram litedram_core.xdc]
}
read_xdc [file join $root vc707 ss20_vc707_timing.xdc]
set_property PROCESSING_ORDER LATE [get_files ss20_vc707_timing.xdc]

# --------------------------------------------------------------- the flow --
set rom [file join $build boot_rom.mem]
set extra {}
if {$litedram} {
    lappend extra -verilog_define SS20_LITEDRAM -verilog_define RAM_SDP_BIT_SPLIT \
        -generic "DDRINIT_FILE=\"[file join $build ddrinit ddrinit.mem]\""
}
synth_design -top $top -part $part -include_dirs [file join $root rtl vc707 sdhost] \
    -generic "ROM_FILE=\"$rom\"" -generic ROM_BYTES=$rom_bytes -generic NCPU=$ncpu -generic SD_NATIVE=$sd_native -generic CLK_MHZ=$clk_mhz \
    {*}$extra
write_checkpoint -force [file join $build post_synth.dcp]
report_utilization -file [file join $build post_synth_util.rpt]
report_utilization -hierarchical -hierarchical_depth 3 -file [file join $build post_synth_util_hier.rpt]
if {$stage eq "synth"} { return }

opt_design
place_design
phys_opt_design
write_checkpoint -force [file join $build post_place.dcp]
route_design
phys_opt_design
write_checkpoint -force [file join $build post_route.dcp]
report_timing_summary -max_paths 10 -file [file join $build timing_summary.rpt]
report_utilization -file [file join $build utilization.rpt]
report_clock_interaction -file [file join $build clock_interaction.rpt]
report_drc -file [file join $build drc.rpt]
report_cdc -file [file join $build cdc.rpt]

set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
puts "ss20_vc707: worst setup slack $wns ns, worst hold slack $whs ns"
write_bitstream -force [file join $build ss20_vc707.bit]
if {$wns < 0 || $whs < 0} { puts "ss20_vc707: TIMING NOT MET" }
