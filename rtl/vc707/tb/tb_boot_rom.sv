// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_boot_rom: the PROM image sent as an hps_io download. A 127-byte image
// (rtl/vc707/tb/boot_rom_test.mem, 64 words) against a receiver that holds
// ioctl_wait for a random time after some words, as ss20_loader does while
// a doubleword waits for DDR: every word once, in order, at its byte
// address, none while waiting, none closer than four cycles to the one
// before, all inside the download, and the download sent once.

module tb_boot_rom;
  import tb_pkg::*;

  logic        clk, rst;
  logic        dl, wr, wt, done;
  logic [7:0]  index;
  logic [26:0] addr;
  logic [15:0] dout;
  initial clk = 0;
  always #5 clk = ~clk;

  boot_rom #(.ROM_FILE("rtl/vc707/tb/boot_rom_test.mem"), .ROM_BYTES(127), .AW(7)) dut (
    .clk, .rst, .ioctl_download_o(dl), .ioctl_index_o(index), .ioctl_wr_o(wr), .ioctl_addr_o(addr),
    .ioctl_dout_o(dout), .ioctl_wait_i(wt), .done_o(done));

  logic [15:0] image [64];
  initial $readmemh("rtl/vc707/tb/boot_rom_test.mem", image);

  int n, since, hold, downloads;
  logic wt_d, dl_d;
  always @(posedge clk) begin
    wt_d <= wt; dl_d <= dl;
    if (rst) begin n <= 0; since <= 100; hold <= 0; wt <= 1'b0; downloads <= 0; end
    else begin
      since <= since + 1;
      if (dl && !dl_d) downloads <= downloads + 1;
      if (wr) begin
        check(dl && index == 8'd0, "a word inside the download, index 0");
        check(!wt_d, "no word while waiting");
        check(since >= 4, "four cycles from the word before");
        check(addr == 27'(2 * n), $sformatf("word %0d at byte %0d", n, addr));
        if (n < 64) check32({16'd0, dout}, {16'd0, image[n]}, $sformatf("word %0d", n));
        n <= n + 1; since <= 1;
        // the receiver is busy for a while after some words
        if ($urandom_range(0, 2) == 0) begin wt <= 1'b1; hold <= int'($urandom_range(1, 25)); end
      end else if (hold != 0) begin
        hold <= hold - 1;
        if (hold == 1) wt <= 1'b0;
      end
    end
  end

  initial begin
    rst = 1'b1;
    repeat (5) @(posedge clk);
    #1 rst = 1'b0;
    begin
      int guard;
      guard = 0;
      while (!done && guard < 20000) begin @(posedge clk); guard++; end
    end
    check(done, "the download ends");
    check(n == 64, $sformatf("%0d words of 64", n));
    check(!dl, "download low at the end");
    repeat (500) @(posedge clk);
    check(n == 64 && downloads == 1 && !dl, "sent once");
    tb_done("tb_boot_rom");
  end

endmodule
