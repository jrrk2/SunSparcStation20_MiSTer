# SPDX-License-Identifier: GPL-2.0-or-later
#
# program.tcl: load a bitstream into the VC707's FPGA over JTAG (the
# board's Digilent USB cable, through a local hw_server).
#   vivado -mode batch -source vc707/program.tcl -tclargs FILE.bit
lassign $argv bit
open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target
set dev [lindex [get_hw_devices xc7vx485t*] 0]
if {$dev eq ""} { error "no XC7VX485T on the JTAG chain" }
current_hw_device $dev
set_property PROGRAM.FILE $bit $dev
program_hw_devices $dev
refresh_hw_device $dev
puts "program.tcl: DONE pin [get_property REGISTER.IR.BIT5_DONE $dev]"
close_hw_target
