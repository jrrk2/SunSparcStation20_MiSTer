// SPDX-License-Identifier: GPL-2.0-or-later
//
// boot_rom: the boot PROM image, held in block RAM and sent once after
// power-up the way hps_io sends boot.rom on a MiSTer: as ioctl index 0,
// 16-bit words (ioctl_dout[7:0] the byte at ioctl_addr, [15:8] the next),
// ioctl_addr counting bytes, ioctl_wr for one cycle a word, nothing sent
// while ioctl_wait is high. ss20_loader writes it into DDR3 and starts the
// machine, and from then on the image is the one in memory: a reset does
// not send it again.
//
// ROM_FILE is the image as $readmemh text, one 16-bit word a line in
// ioctl_dout's layout (vc707/build.sh makes it from a ROM file); ROM_BYTES
// its length, rounded up here to whole words. The words are at least four
// cycles apart, so a wait raised by one word holds the next.

module boot_rom #(
  parameter        ROM_FILE  = "boot_rom.mem",
  parameter int    ROM_BYTES = 524288,
  parameter int    AW        = 18            // 2**AW words: 512 KB
)(
  input  logic        clk,
  input  logic        rst,                   // power-up only
  output logic        ioctl_download_o,
  output logic [7:0]  ioctl_index_o,
  output logic        ioctl_wr_o,
  output logic [26:0] ioctl_addr_o,
  output logic [15:0] ioctl_dout_o,
  input  logic        ioctl_wait_i,
  output logic        done_o
);

  localparam int WORDS = (ROM_BYTES + 1) / 2;

  logic [15:0] rom [2**AW];
  initial $readmemh(ROM_FILE, rom);

  logic [AW:0]   widx;                       // the word being sent
  logic [15:0]   rom_q;
  logic [2:0]    pace;
  logic [5:0]    lead;                       // cycles of download before the first word and after the last
  always_ff @(posedge clk) rom_q <= rom[widx[AW-1:0]];

  assign ioctl_index_o = 8'd0;

  always_ff @(posedge clk) begin
    ioctl_wr_o <= 1'b0;
    if (rst) begin
      widx <= '0; pace <= '0; lead <= '0; done_o <= 1'b0;
      ioctl_download_o <= 1'b0; ioctl_addr_o <= '0; ioctl_dout_o <= '0;
    end else if (!done_o) begin
      ioctl_download_o <= 1'b1;
      if (lead != '1) lead <= lead + 6'd1;
      else if (widx == (AW+1)'(WORDS)) begin
        // the last word is out: the download ends once nothing waits
        if (!ioctl_wait_i && pace == 3'd7) begin ioctl_download_o <= 1'b0; done_o <= 1'b1; end
        else if (pace != 3'd7) pace <= pace + 3'd1;
      end else begin
        pace <= pace + 3'd1;
        if (pace[1:0] == 2'd3 && !ioctl_wait_i) begin
          ioctl_wr_o   <= 1'b1;
          ioctl_addr_o <= {26'(widx), 1'b0};
          ioctl_dout_o <= rom_q;
          widx         <= widx + 1'b1;
          pace         <= '0;
        end else if (pace[1:0] == 2'd3) begin
          pace <= pace;                      // waiting
        end
      end
    end
  end

endmodule
