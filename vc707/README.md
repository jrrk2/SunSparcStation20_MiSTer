# The SPARCstation 20 on a Xilinx VC707

The same machine (`rtl/machine/ss20_machine.sv`) on the Virtex-7 VC707
evaluation board (XC7VX485T-2). `ss20_vc707.sv` is the board's top level,
as `SunSparcStation.sv` is the MiSTer's; the blocks that take the place of
the MiSTer's framework are in `rtl/vc707/`.

**State (2026-12-11): NetBSD boots on the board.** With the first
bitstream (the SD card in SPI mode, `build.sh --spi`) OpenBIOS came up on
the USB UART with 464 MB and both CPUs and drew its console on the HDMI
screen when told to; with a card from `mkcard.sh` it found the disks at
SCSI IDs 1 and 3 and the CD at 6, and NetBSD 11.0's install CD booted to
its installer (`boot /iommu/sbus/espdma/esp/sd@6,0:d`; OpenBIOS's `cdrom`
alias does not point at the CD). The default build, the card in SD mode
on four data lines, has since brought the same card up on the board and
booted the installed NetBSD from it; and with the Ethernet in, NetBSD's
`le0` took a DHCP lease and an IPv6 address on a gigabit switch (that
bitstream's transmit clock was not constrained yet; the constraint is in
now, and that build has not been on the board). Every new block has
a bench (`rtl/tb/run.sh`); `vc707/sim/run.sh` runs this top level under
Verilator.

## What the board gives the machine

| The MiSTer's | Here |
|---|---|
| DDR3 through the HPS (main memory, the PROM image) | the 1 GB SODIMM through a MIG and `mig_avl_bridge` |
| the SDRAM module (the TCX's VRAM) | block RAM (`vram_bram`, `VRAM_BRAM = 1`) |
| `boot.rom` sent by Main | an image built into the bitstream (`boot_rom`), sent the same way |
| disk, CD and NVRAM images served by Main | the partitions of the SD card (`vc707_media`; `sd_native` over the LGPL engines in `rtl/vc707/sdhost/`, or `sd_card` for SPI mode) |
| the UART to the HPS (ttya) | the USB UART, 115200 8N1 |
| the HDMI scaler | the ADV7511, 1024x768 direct (`adv7511_init`) |
| the OSD | the DIP switches, read at reset |
| PS/2 keyboard and mouse events | none: the console is ttya |
| the network through Main | the board's gigabit PHY: `vc707_eth` serves the LANCE's frame mailbox as Main does, through `pkt_fifo`s to a MAC and an SGMII PHY (`rtl/vc707/eth/`, MIT and BSD) |
| audio | none yet |

The CPUs run at 60 MHz, as on the MiSTer. The pixel clock is 64.865 MHz
(59.9 Hz) rather than 65: one MMCM makes both clocks from the board's
200 MHz.

## Building

Vivado 2021.1 with a licence for the XC7VX485T, and Python 3. (2020.2's
synthesis crashes on the machine, in its multiplexer optimisation; 2021.1
does not ship the VC707 board files, and the script takes them from
another version installed beside it, or from `VC707_MIG_PRJ`.)

```bash
VIVADO=/opt/Xilinx/Vivado/2021.1 vc707/build.sh            # OpenBIOS (releases/boot.rom)
VIVADO=/opt/Xilinx/Vivado/2021.1 vc707/build.sh --synth    # synthesis only
VIVADO=/opt/Xilinx/Vivado/2021.1 vc707/build.sh --spi      # the SD card in SPI mode
VIVADO=/opt/Xilinx/Vivado/2021.1 vc707/build.sh --mhz 75   # the machine at 75 MHz (an experiment)
vc707/build.sh --rom my-ss20-prom.bin                      # another PROM (vivado on the PATH)
VIVADO=/opt/Xilinx/Vivado/2021.1 vc707/program.sh          # load it over JTAG
```

`--mhz` (60, 75, 80 or 100) sets the machine's clock and builds in
`build/vc707-N/`. Trial builds at 75 and at 100 MHz both met timing (the
machine's clock with 0.67 and 0.03 ns to spare; the paths that limit it
are the SCSI CD model's MSF arithmetic, not the CPU); neither has been
on the board.

The first build (SPI): 77.8k LUTs (26 %), 50.6k flip-flops, 488 block RAM
tiles (47 %: the VRAM and the PROM image), 30 DSPs; every clock met, the
worst setup slack 0.18 ns.

The bitstream is `build/vc707/ss20_vc707.bit`, with `timing_summary.rpt`,
`utilization.rpt` and the checkpoints beside it. The script prints the
worst slack and says `TIMING NOT MET` if a clock misses.

The boot PROM is part of the bitstream. A bitstream with Sun's PROM in it
is for your own board only: Sun's images are not ours to pass on.

The DDR3 controller is generated at build time from the board files of
your Vivado (`data/boards/board_files/vc707/*/mig.prj`), changed to the
native user interface with the clock taken from the top level.

## Without Vivado

[synthgui/README.md](synthgui/README.md): the same top built by synthgui's
open flow (Verilator's mapper, nextpnr, prjxray), with LiteDRAM in the
MIG's place and the machine's own CPU levelling the DDR3 before it starts
the PROM. `python3 vc707/synthgui/make_project.py` writes the project. On
the board it runs SunOS 4.1.4 and NetBSD, with no Vivado in the flow.

## The SD card

The machine's four image slots are the four primary partitions of the
card (a DOS partition table; the type bytes do not matter):

| Partition | Slot | What |
|---|---|---|
| 1 | Pri. disk | the disk at SCSI ID 3, the one the PROM boots |
| 2 | Disk | the disk at SCSI ID 1 |
| 3 | CD-ROM | an ISO image, at SCSI ID 6 |
| 4 | NVRAM | the 8 KB NVRAM image (at least 16 blocks) |

A partition that is not there is an empty slot. A disk is as large as its
partition, so make the partition at least as large as the image.

`vc707/mkcard.sh` makes such a card (as root; it shows the device and asks
before it writes, and takes only a removable disk with nothing mounted):

```bash
sudo vc707/mkcard.sh /dev/sdX --disk sol8-ss20.img --cd netbsd.iso
sudo vc707/mkcard.sh /dev/sdX --cd NetBSD-11.0-sparc.iso   # empty disks to install on
```

`--keep-disks --cd other.iso` changes the CD (and blanks the NVRAM) on a
card made this way and leaves the two disks alone.

Without `--disk` partition 1 is an empty 4 GB disk (`--disk-mb`), without
`--nvram` the NVRAM is blank, and the core fills it in at its first start.

[docs/disk-images.md](../docs/disk-images.md) says how to make the images;
the README's notes on the NVRAM image (one per PROM) apply here too.

The card is read when the FPGA is configured and again at `CPU_RESET`:
put it in first, or press the button after. It is driven in SD mode on
four data lines at 15 MHz, a request's blocks (up to 32) in one transfer;
`--spi` builds the SPI driver instead, a block at a time, about 1 MB/s.
(Transfers of several blocks pass their benches and have not been on the
board yet; with one block a command, NetBSD unpacked its compiler set at
about 0.3 MB/s, waiting on the card.)

A card that has been used in SPI mode stays in it until it loses power:
after loading an SD-mode bitstream over an SPI one (or the reverse is
harmless), take the card out and put it back, then press `CPU_RESET`.
LED 1 dark is the sign.

## Running

1. Load `ss20_vc707.bit` (the Vivado hardware manager, or any JTAG tool).
2. Open the USB UART at 115200 8N1 (`picocom -b 115200 /dev/ttyUSB0`).
   Type, do not paste: characters sent back to back are lost (a pause of
   30 ms a character is enough for a script).
3. The PROM's banner comes a few seconds after the load: the DDR3
   calibrates, the PROM image is copied in, memory is cleared.

DIP switches (SW2; on = 1), read at reset:

| Switch | Off | On |
|---|---|---|
| 1 | console on ttya (the UART) | console on the screen (no keyboard to go with it yet) |
| 2 | autoboot | stop at `ok` |
| 4:3 | memory 464 MB (off, off) | 256 MB (3 on), 128 MB (4 on), 64 MB (both) |
| 5 | network on | no network |

LEDs:

| LED | Lit when |
|---|---|
| 0 | the DDR3 has calibrated |
| 1 | an SD card came up |
| 2 | the machine is out of reset |
| 3 | disk activity |
| 4 | the machine's own LED (the Aux register) |
| 5 | the SD card failed a block three times |
| 6 | the Ethernet link is up (dark for a moment at each frame) |
| 7 | blinking: `clk_sys` runs |

`CPU_RESET` resets the machine as the OSD's reset does on a MiSTer: memory
is cleared, the PROM image is kept, the card's partitions are read again.

## Not done

- A keyboard and mouse (the board has no PS/2 port; USB would need a host
  controller).
- The network at 10 or 100 Mb/s: only a gigabit link has been tried, and
  the MAC is not told the speed the PHY negotiated.
- The machine's Ethernet address from the board: it is the default
  08:00:20:12:34:56 unless an NVRAM image says otherwise, so two boards on
  one network need different NVRAM images.
- Sound: the ADV7511 takes S/PDIF or I2S for HDMI audio.
- The time of day: there is no clock to set the M48T08 from, so the PROM
  finds the date wrong at every power-up.
- A faster card: high-speed mode (a 50 MHz card clock).
- The console's input losing characters sent back to back.
- The PROM image without a rebuild (from the card, or `updatemem`).
