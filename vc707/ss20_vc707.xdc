# SPDX-License-Identifier: GPL-2.0-or-later
#
# ss20_vc707.xdc: the VC707's pins for vc707/ss20_vc707.sv.
#
# From the VC707 Evaluation Board User Guide (UG885, the master constraints
# listing) and the board's schematic. The DDR3 SODIMM's pins are not here:
# the MIG (mig_ddr3) brings its own constraints for the ddr3_* ports.

set_property CFGBVS GND [current_design]
set_property CONFIG_VOLTAGE 1.8 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

# the 200 MHz system clock (U51)
set_property -dict {PACKAGE_PIN E19 IOSTANDARD LVDS} [get_ports SYSCLK_P]
set_property -dict {PACKAGE_PIN E18 IOSTANDARD LVDS} [get_ports SYSCLK_N]
create_clock -name sysclk -period 5.000 [get_ports SYSCLK_P]

# CPU_RESET (SW8), high when pressed
set_property -dict {PACKAGE_PIN AV40 IOSTANDARD LVCMOS18} [get_ports CPU_RESET]

# the USB UART (CP2103, U44): the bridge's RXD and TXD
set_property -dict {PACKAGE_PIN AU36 IOSTANDARD LVCMOS18} [get_ports USB_UART_TXD]
set_property -dict {PACKAGE_PIN AU33 IOSTANDARD LVCMOS18} [get_ports USB_UART_RXD]

# the SD card socket (through the level shifter U50)
set_property -dict {PACKAGE_PIN AN30 IOSTANDARD LVCMOS18} [get_ports SD_CLK]
set_property -dict {PACKAGE_PIN AP30 IOSTANDARD LVCMOS18 PULLUP TRUE} [get_ports SD_CMD]
set_property -dict {PACKAGE_PIN AR30 IOSTANDARD LVCMOS18 PULLUP TRUE} [get_ports {SD_DAT[0]}]
set_property -dict {PACKAGE_PIN AU31 IOSTANDARD LVCMOS18 PULLUP TRUE} [get_ports {SD_DAT[1]}]
set_property -dict {PACKAGE_PIN AV31 IOSTANDARD LVCMOS18 PULLUP TRUE} [get_ports {SD_DAT[2]}]
set_property -dict {PACKAGE_PIN AT30 IOSTANDARD LVCMOS18 PULLUP TRUE} [get_ports {SD_DAT[3]}]

# Ethernet: the 88E1111 (U50) on SGMII, the transceiver in MGT bank 113, its
# 125 MHz reference from the ICS844021 (U2); the PHY's reset
set_property PACKAGE_PIN AH8 [get_ports SGMIICLK_Q0_P]
set_property PACKAGE_PIN AH7 [get_ports SGMIICLK_Q0_N]
set_property PACKAGE_PIN AN2 [get_ports SGMII_TX_P]
set_property PACKAGE_PIN AN1 [get_ports SGMII_TX_N]
set_property PACKAGE_PIN AM8 [get_ports SGMII_RX_P]
set_property PACKAGE_PIN AM7 [get_ports SGMII_RX_N]
set_property -dict {PACKAGE_PIN AJ33 IOSTANDARD LVCMOS18} [get_ports PHY_RESET]
create_clock -name eth_refclk -period 8.000 [get_ports SGMIICLK_Q0_P]

# HDMI: the ADV7511 (U48), 36 data bits
set_property -dict {PACKAGE_PIN AM22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[0]}]
set_property -dict {PACKAGE_PIN AL22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[1]}]
set_property -dict {PACKAGE_PIN AJ20 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[2]}]
set_property -dict {PACKAGE_PIN AJ21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[3]}]
set_property -dict {PACKAGE_PIN AM21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[4]}]
set_property -dict {PACKAGE_PIN AL21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[5]}]
set_property -dict {PACKAGE_PIN AK22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[6]}]
set_property -dict {PACKAGE_PIN AJ22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[7]}]
set_property -dict {PACKAGE_PIN AL20 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[8]}]
set_property -dict {PACKAGE_PIN AK20 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[9]}]
set_property -dict {PACKAGE_PIN AK23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[10]}]
set_property -dict {PACKAGE_PIN AJ23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[11]}]
set_property -dict {PACKAGE_PIN AN21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[12]}]
set_property -dict {PACKAGE_PIN AP22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[13]}]
set_property -dict {PACKAGE_PIN AP23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[14]}]
set_property -dict {PACKAGE_PIN AN23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[15]}]
set_property -dict {PACKAGE_PIN AM23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[16]}]
set_property -dict {PACKAGE_PIN AN24 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[17]}]
set_property -dict {PACKAGE_PIN AY24 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[18]}]
set_property -dict {PACKAGE_PIN BB22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[19]}]
set_property -dict {PACKAGE_PIN BA22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[20]}]
set_property -dict {PACKAGE_PIN BA25 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[21]}]
set_property -dict {PACKAGE_PIN AY25 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[22]}]
set_property -dict {PACKAGE_PIN AY22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[23]}]
set_property -dict {PACKAGE_PIN AY23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[24]}]
set_property -dict {PACKAGE_PIN AV24 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[25]}]
set_property -dict {PACKAGE_PIN AU24 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[26]}]
set_property -dict {PACKAGE_PIN AW21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[27]}]
set_property -dict {PACKAGE_PIN AV21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[28]}]
set_property -dict {PACKAGE_PIN AT24 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[29]}]
set_property -dict {PACKAGE_PIN AR24 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[30]}]
set_property -dict {PACKAGE_PIN AU21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[31]}]
set_property -dict {PACKAGE_PIN AT21 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[32]}]
set_property -dict {PACKAGE_PIN AW22 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[33]}]
set_property -dict {PACKAGE_PIN AW23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[34]}]
set_property -dict {PACKAGE_PIN AV23 IOSTANDARD LVCMOS18} [get_ports {HDMI_D[35]}]
set_property -dict {PACKAGE_PIN AU23 IOSTANDARD LVCMOS18} [get_ports HDMI_CLK]
set_property -dict {PACKAGE_PIN AP21 IOSTANDARD LVCMOS18} [get_ports HDMI_DE]
set_property -dict {PACKAGE_PIN AU22 IOSTANDARD LVCMOS18} [get_ports HDMI_HSYNC]
set_property -dict {PACKAGE_PIN AT22 IOSTANDARD LVCMOS18} [get_ports HDMI_VSYNC]
set_property -dict {PACKAGE_PIN AR23 IOSTANDARD LVCMOS18} [get_ports HDMI_SPDIF]

# the main I2C bus (the PCA9548 switch U52, the ADV7511 on its channel 5)
set_property -dict {PACKAGE_PIN AT35 IOSTANDARD LVCMOS18} [get_ports IIC_SCL_MAIN]
set_property -dict {PACKAGE_PIN AU32 IOSTANDARD LVCMOS18} [get_ports IIC_SDA_MAIN]
set_property -dict {PACKAGE_PIN AY42 IOSTANDARD LVCMOS18} [get_ports IIC_MUX_RESET_B]

# the DIP switches (SW2) and the LEDs
set_property -dict {PACKAGE_PIN AV30 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[0]}]
set_property -dict {PACKAGE_PIN AY33 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[1]}]
set_property -dict {PACKAGE_PIN BA31 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[2]}]
set_property -dict {PACKAGE_PIN BA32 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[3]}]
set_property -dict {PACKAGE_PIN AW30 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[4]}]
set_property -dict {PACKAGE_PIN AY30 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[5]}]
set_property -dict {PACKAGE_PIN BA30 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[6]}]
set_property -dict {PACKAGE_PIN BB31 IOSTANDARD LVCMOS18} [get_ports {GPIO_DIP_SW[7]}]
set_property -dict {PACKAGE_PIN AM39 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[0]}]
set_property -dict {PACKAGE_PIN AN39 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[1]}]
set_property -dict {PACKAGE_PIN AR37 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[2]}]
set_property -dict {PACKAGE_PIN AT37 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[3]}]
set_property -dict {PACKAGE_PIN AR35 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[4]}]
set_property -dict {PACKAGE_PIN AP41 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[5]}]
set_property -dict {PACKAGE_PIN AP42 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[6]}]
set_property -dict {PACKAGE_PIN AU39 IOSTANDARD LVCMOS18} [get_ports {GPIO_LED[7]}]
