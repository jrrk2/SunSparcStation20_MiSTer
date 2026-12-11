# The SD host's bit engines (LGPL)

The command and data engines of the OpenCores SD card controller
(`sd_card_controller`, Marek Czerski and Adam Edvardsson; the CRC units by
Kay Gorontzi), GNU LGPL 2.1 or later, which the GPL allows us to combine
with the rest. They are the copies lowRISC's VC707 board uses, as changed
by Jonathan Kimmitt for that board (jrrk2/lowrisc-fpga, commit `5029ad8`,
`board/vc707/src`; the changes are marked "local change" in the files:
the engines run on the system clock with enables for the SD clock's
edges, multi-block transfers, the write acknowledgement). `sd_defines.h`
is the controller's header as lowRISC's tree has it.

| File | What |
|---|---|
| `sd_cmd_serial_host.v` | a command out on CMD, its response in, CRC7 |
| `sd_data_serial_host.sv` | a block out or in on DAT[3:0] (or DAT0), CRC16 a lane, the write acknowledgement and busy |
| `sd_crc_7.v`, `sd_crc_16.v` | the CRC registers |
| `sd_defines.h` | field widths |

They are unchanged here, and are driven by `rtl/vc707/sd_native.sv`, which
is ours. Nothing else of lowRISC's SD host is used: not its top level, its
registers, or its driver.

`sdhost.vlt` keeps Verilator's style warnings about these files out of
the benches.
