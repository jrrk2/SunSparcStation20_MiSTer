# SPDX-License-Identifier: GPL-2.0-or-later
#
# ss20_vc707_timing.xdc: the clock domains of vc707/ss20_vc707.sv. Read
# after the MIG's own constraints (vc707/build.tcl marks it late), whose
# clocks it names.
#
#   sysclk    200 MHz    the board's oscillator: the MIG's system and
#                        reference clock, and the MMCM's input
#   clk_sys    60 MHz    MMCM CLKOUT1: the machine
#   clk_vid    64.865    MMCM CLKOUT0: the pixel clock
#   the MIG's clocks     ui_clk (200 MHz) and its PHY clocks, from its PLL
#   eth_refclk 125 MHz   the transceiver's reference
#   eth_txout  62.5 MHz  the transceiver's transmit clock; from it the
#                        transmit clocks (62.5 and 125 MHz, the PHY's MMCM)
#   eth_rxout  62.5 MHz  the transceiver's recovered clock; from it the
#                        receive clocks
#
# All of them come from the one oscillator, so the tools would time every
# path between them; but the logic treats the three groups as unrelated:
#  - clk_sys <-> clk_vid: the TCX's scan-out crosses through its own FIFO
#    and synchronisers, as on the MiSTer (SunSparcStation.sdc cuts the two
#    there as well);
#  - clk_sys <-> ui_clk: rtl/vc707/mig_avl_bridge, two rtl/lib/async_fifo
#    (Gray-coded pointers through two flip-flops) and synchronised status;
#  - sysclk -> the rest: only the MIG's reset counter;
#  - the Ethernet's transmit and receive clocks <-> clk_sys: rtl/vc707/
#    pkt_fifo each way, synchronised resets and link status; between the
#    two of them, the PHY's own crossings.
# A crossing added without a synchroniser must come with its own constraint.

# The transceiver's recovered clock is the link partner's, not the
# reference's: its own clock, and what the PHY's receive MMCM makes of it.
# Its transmit clock comes from the reference, but the tools do not follow
# it through the transceiver: named here too (62.5 MHz, as the PHY sets it).
create_clock -name eth_rxout -period 16.000 [get_pins u_phy/GTXE2_CHANNEL/RXOUTCLK]
create_clock -name eth_txout -period 16.000 [get_pins u_phy/GTXE2_CHANNEL/TXOUTCLK]

set c_sys [get_clocks -of_objects [get_pins u_mmcm/CLKOUT1]]
set c_vid [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]]
set c_brd [get_clocks -include_generated_clocks -filter "NAME != [get_property NAME $c_sys] && NAME != [get_property NAME $c_vid]" sysclk]
set c_etx [get_clocks -include_generated_clocks {eth_refclk eth_txout}]
set c_erx [get_clocks -include_generated_clocks eth_rxout]
set_clock_groups -asynchronous -group $c_sys -group $c_vid -group $c_brd -group $c_etx -group $c_erx

# the button, the switches and the LEDs are not timed
set_false_path -from [get_ports {CPU_RESET GPIO_DIP_SW[*]}]
set_false_path -to   [get_ports {GPIO_LED[*] IIC_MUX_RESET_B HDMI_SPDIF PHY_RESET}]
