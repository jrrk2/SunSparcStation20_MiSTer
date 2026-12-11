// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_sd_native: the SD-mode driver (sd_native above the LGPL engines of
// rtl/vc707/sdhost) against a model of an SD card on the CMD and DAT lines
// (sd_native_model, below): a block-addressed card and a byte-addressed
// one come up, blocks are read and written and compared with the card's
// memory, the card checks every CRC the host sends (CRC7 on commands,
// CRC16 a lane on written blocks) and the host must catch a block the card
// sends with a bad CRC, a write the card refuses, and an empty socket.

module tb_sd_native;
  import tb_pkg::*;

  logic clk;
  initial clk = 0;
  always #8.333 clk = ~clk;

  logic done_hc, done_sc, done_none;
  native_rig #(.SDHC(1'b1), .CARD(1'b1), .NAME("sdhc"))    rig_hc   (.clk, .done(done_hc));
  native_rig #(.SDHC(1'b0), .CARD(1'b1), .NAME("sdsc"))    rig_sc   (.clk, .done(done_sc));
  native_rig #(.SDHC(1'b1), .CARD(1'b0), .NAME("no card")) rig_none (.clk, .done(done_none));

  logic done_media;
  native_media_rig rig_media (.clk, .done(done_media));

  initial begin
    fork
      begin
        while (!(done_hc && done_sc && done_none && done_media)) @(posedge clk);
      end
      begin
        repeat (20_000_000) @(posedge clk);
        check(1'b0, $sformatf("timed out: done %b %b %b", done_hc, done_sc, done_none));
      end
    join_any
    tb_done("tb_sd_native");
  end
endmodule

module native_rig #(
  parameter bit    SDHC = 1'b1,
  parameter bit    CARD = 1'b1,
  parameter string NAME = ""
)(
  input  logic clk,
  output logic done
);
  import tb_pkg::*;

  localparam int BLOCKS = 64;

  logic        rst;
  logic        sd_clk, h_cmd, h_cmd_oe, h_dat_oe, c_cmd, c_cmd_oe, c_dat_oe;
  logic [3:0]  h_dat, c_dat;
  logic        ready, fail, start, we, done_p, err, rd_valid;
  logic [31:0] lba;
  logic [7:0]  rd_data, wr_data;
  logic [13:0] wr_idx;
  logic [5:0]  count;
  logic        bad_rd_crc, refuse_wr;

  // the lines: pulled up, driven by one end at a time
  wire       cmd_line = h_cmd_oe ? h_cmd : (CARD && c_cmd_oe) ? c_cmd : 1'b1;
  wire [3:0] dat_line = h_dat_oe ? h_dat : (CARD && c_dat_oe) ? c_dat : 4'hF;
  logic      clash;
  always @(posedge clk) clash <= (h_cmd_oe && c_cmd_oe) || (h_dat_oe && c_dat_oe);

  sd_native #(.SIMU(1'b1)) dut (
    .clk, .rst, .sd_clk_o(sd_clk), .sd_cmd_o(h_cmd), .sd_cmd_oe_o(h_cmd_oe), .sd_cmd_i(cmd_line),
    .sd_dat_o(h_dat), .sd_dat_oe_o(h_dat_oe), .sd_dat_i(dat_line),
    .ready_o(ready), .fail_o(fail), .start_i(start), .we_i(we), .lba_i(lba), .count_i(count),
    .done_o(done_p),
    .err_o(err), .rd_data_o(rd_data), .rd_valid_o(rd_valid), .wr_idx_o(wr_idx), .wr_data_i(wr_data));

  sd_native_model #(.BLOCKS(BLOCKS), .SDHC(SDHC)) u_card (
    .sck(sd_clk), .cmd_i(cmd_line), .cmd_o(c_cmd), .cmd_oe(c_cmd_oe),
    .dat_i(dat_line), .dat_o(c_dat), .dat_oe(c_dat_oe),
    .bad_rd_crc_i(bad_rd_crc), .refuse_wr_i(refuse_wr));

  /* verilator lint_off BLKSEQ */
  // the caller's side: a write's bytes by index, three cycles late, as
  // vc707_media gives them; a read's bytes collected
  logic [7:0] wblk [16384];
  logic [7:0] rblk [16384];
  logic [7:0] w1, w2;
  int         n_rd, clashes;
  always @(posedge clk) begin
    w1 <= wblk[wr_idx]; w2 <= w1; wr_data <= w2;
    if (rd_valid) begin
      if (n_rd < 16384) rblk[n_rd] = rd_data;
      n_rd <= n_rd + 1;
    end
    if (clash && !rst) clashes <= clashes + 1;
  end
  /* verilator lint_on BLKSEQ */

  task automatic xfer(input logic w, input int blk, output logic e, input int n = 1);
    int guard;
    @(posedge clk); #1;
    n_rd = 0;
    start = 1'b1; we = w; lba = 32'(blk); count = 6'(n);
    @(posedge clk); #1 start = 1'b0;
    guard = 0;
    while (!done_p && guard < 6_000_000) begin @(posedge clk); guard++; end
    check(done_p, {NAME, ": the transfer ends"});
    e = err;
    @(posedge clk);
  endtask

  task automatic read_chk(input int blk, input int n = 1);
    logic e;
    int   errs;
    xfer(1'b0, blk, e, n);
    check(!e, $sformatf("%s: read block %0d: no error", NAME, blk));
    check(n_rd == 512 * n, $sformatf("%s: read block %0d x %0d: %0d bytes", NAME, blk, n, n_rd));
    errs = 0;
    for (int i = 0; i < 512 * n; i++) if (rblk[i] !== u_card.mem[blk * 512 + i]) errs++;
    check(errs == 0, $sformatf("%s: read block %0d: %0d bytes differ", NAME, blk, errs));
  endtask

  task automatic write_chk(input int blk, input int n = 1);
    logic e;
    int   errs;
    for (int i = 0; i < 512 * n; i++) wblk[i] = 8'($urandom);
    xfer(1'b1, blk, e, n);
    check(!e, $sformatf("%s: write block %0d: no error", NAME, blk));
    errs = 0;
    for (int i = 0; i < 512 * n; i++) if (wblk[i] !== u_card.mem[blk * 512 + i]) errs++;
    check(errs == 0, $sformatf("%s: write block %0d: %0d bytes differ", NAME, blk, errs));
  endtask

  initial begin
    done = 1'b0; rst = 1'b1; start = 1'b0; we = 1'b0; lba = '0; count = 6'd1; n_rd = 0; clashes = 0;
    bad_rd_crc = 1'b0; refuse_wr = 1'b0;
    for (int i = 0; i < BLOCKS * 512; i++) u_card.mem[i] = 8'(i * 11 + (i >> 9) * 3 + (i >> 4));
    repeat (10) @(posedge clk);
    #1 rst = 1'b0;
    begin
      int guard;
      guard = 0;
      while (!ready && !fail && guard < 4_000_000) begin @(posedge clk); guard++; end
    end
    if (!CARD) begin
      check(fail && !ready, {NAME, ": fail, not ready"});
    end else begin
      logic e;
      check(ready && !fail, {NAME, ": the card comes up"});
      check(u_card.wide, {NAME, ": four data lines"});
      read_chk(0);
      read_chk(5);
      read_chk(BLOCKS - 1);
      write_chk(7);
      read_chk(7);
      write_chk(8);
      write_chk(9);
      read_chk(8);
      read_chk(6);                           // (the neighbours of what was written)
      read_chk(10);
      for (int i = 0; i < 12; i++) begin
        if ($urandom_range(0, 1) == 0) write_chk(int'($urandom_range(0, BLOCKS - 1)));
        else read_chk(int'($urandom_range(0, BLOCKS - 1)));
      end
      // runs of blocks: one command, CMD12 at the end
      begin
        int stops;
        stops = u_card.n_stop;
        read_chk(12, 2);
        read_chk(20, 32);                    // the longest a request asks for
        write_chk(13, 3);
        read_chk(12, 5);
        write_chk(30, 32);
        read_chk(29, 32);
        read_chk(BLOCKS - 4, 4);             // to the card's last block
        write_chk(40, 1);                    // a single block still is one
        check(u_card.n_stop == stops + 7, $sformatf("%s: a CMD12 after each run (%0d)", NAME, u_card.n_stop - stops));
        // a run with a bad CRC in it, a run the card refuses
        bad_rd_crc = 1'b1;
        xfer(1'b0, 16, e, 4);
        check(e, {NAME, ": a bad CRC in a run is an error"});
        bad_rd_crc = 1'b0;
        read_chk(16, 4);
        refuse_wr = 1'b1;
        for (int i = 0; i < 2048; i++) wblk[i] = 8'h5A;
        xfer(1'b1, 44, e, 4);
        check(e, {NAME, ": a refused run is an error"});
        refuse_wr = 1'b0;
        write_chk(44, 4);
        read_chk(43, 6);
      end
      // a block that arrives with a wrong CRC
      bad_rd_crc = 1'b1;
      xfer(1'b0, 3, e);
      check(e, {NAME, ": a bad CRC on a read is an error"});
      bad_rd_crc = 1'b0;
      read_chk(3);
      // a write the card refuses
      begin
        logic [7:0] was;
        was = u_card.mem[4 * 512];
        refuse_wr = 1'b1;
        for (int i = 0; i < 512; i++) wblk[i] = ~u_card.mem[4 * 512 + i];
        xfer(1'b1, 4, e);
        check(e, {NAME, ": a refused write is an error"});
        check(u_card.mem[4 * 512] === was, {NAME, ": and nothing was written"});
        refuse_wr = 1'b0;
      end
      write_chk(4);
      read_chk(4);
      check(u_card.bad == 0, $sformatf("%s: the card saw %0d faults (CRC, order, framing)", NAME, u_card.bad));
      check(u_card.n_cmd_crc > 10 && u_card.n_wr > 3, {NAME, ": the card checked CRCs"});
    end
    check(clashes == 0, $sformatf("%s: both ends drove a line %0d times", NAME, clashes));
    done = 1'b1;
  end
endmodule

// vc707_media over sd_native (NATIVE = 1): the partitions mounted, a chunk
// read and a chunk written through hps_io's block interface, the timing of
// the two drivers' byte ports being different.
module native_media_rig (
  input  logic clk,
  output logic done
);
  import tb_pkg::*;

  localparam int BLOCKS = 256;
  logic        rst;
  logic        sd_clk, h_cmd, h_cmd_oe, c_cmd, c_cmd_oe, c_dat_oe;
  logic [3:0]  h_dat, h_dat_oe, c_dat;
  logic        ready, card, busy, error;
  logic [3:0]  slots, img_mounted, sd_rd, sd_wr, sd_ack;
  logic        img_readonly;
  logic [63:0] img_size;
  logic [31:0] sd_lba [4];
  logic [5:0]  sd_blk_cnt [4];
  logic [12:0] sd_buff_addr;
  logic [15:0] sd_buff_dout;
  logic [15:0] sd_buff_din [4];
  logic        sd_buff_wr;

  wire       cmd_line = h_cmd_oe ? h_cmd : c_cmd_oe ? c_cmd : 1'b1;
  wire [3:0] dat_line = h_dat_oe[0] ? h_dat : c_dat_oe ? c_dat : 4'hF;

  vc707_media #(.SIMU(1'b1), .NATIVE(1'b1)) dut (
    .clk, .rst, .sd_clk_o(sd_clk), .sd_cmd_o(h_cmd), .sd_cmd_oe_o(h_cmd_oe), .sd_cmd_i(cmd_line),
    .sd_dat_o(h_dat), .sd_dat_oe_o(h_dat_oe), .sd_dat_i(dat_line),
    .ready_o(ready), .card_o(card), .slots_o(slots), .busy_o(busy), .error_o(error),
    .img_mounted_o(img_mounted), .img_readonly_o(img_readonly), .img_size_o(img_size),
    .sd_lba_i(sd_lba), .sd_blk_cnt_i(sd_blk_cnt), .sd_rd_i(sd_rd), .sd_wr_i(sd_wr),
    .sd_ack_o(sd_ack), .sd_buff_addr_o(sd_buff_addr), .sd_buff_dout_o(sd_buff_dout),
    .sd_buff_din_i(sd_buff_din), .sd_buff_wr_o(sd_buff_wr));

  sd_native_model #(.BLOCKS(BLOCKS)) u_card (
    .sck(sd_clk), .cmd_i(cmd_line), .cmd_o(c_cmd), .cmd_oe(c_cmd_oe),
    .dat_i(dat_line), .dat_o(c_dat), .dat_oe(c_dat_oe), .bad_rd_crc_i(1'b0), .refuse_wr_i(1'b0));

  /* verilator lint_off BLKSEQ */
  logic [15:0] wbuf [8192];
  logic [15:0] rbuf [8192];
  int          n_words;
  always @(posedge clk) begin
    for (int k = 0; k < 4; k++) sd_buff_din[k] <= wbuf[sd_buff_addr];
    if (sd_buff_wr) begin rbuf[sd_buff_addr] = sd_buff_dout; n_words <= n_words + 1; end
  end
  /* verilator lint_on BLKSEQ */

  task automatic request(input int slot, input logic wr, input int lba, input int cnt);
    int guard;
    @(posedge clk); #1;
    n_words = 0;
    sd_lba[slot] = 32'(lba); sd_blk_cnt[slot] = 6'(cnt - 1);
    if (wr) sd_wr[slot] = 1'b1; else sd_rd[slot] = 1'b1;
    guard = 0;
    while (!sd_ack[slot] && guard < 100000) begin @(posedge clk); guard++; end
    #1 sd_rd = '0; sd_wr = '0;
    guard = 0;
    while (sd_ack[slot] && guard < 4_000_000) begin @(posedge clk); guard++; end
    check(!sd_ack[slot], "media: the transfer ends");
    @(posedge clk);
  endtask

  initial begin
    int errs;
    done = 1'b0; rst = 1'b1; sd_rd = '0; sd_wr = '0; n_words = 0;
    for (int k = 0; k < 4; k++) begin sd_lba[k] = '0; sd_blk_cnt[k] = '0; end
    for (int i = 0; i < BLOCKS * 512; i++) u_card.mem[i] = 8'(i * 13 + (i >> 9) * 7 + (i >> 3));
    for (int i = 446; i < 512; i++) u_card.mem[i] = 8'h00;
    // partition 1 at block 32, 100 blocks; partition 4 at 200, 16 blocks
    u_card.mem[446 + 4] = 8'h83; u_card.mem[446 + 8] = 8'd32;  u_card.mem[446 + 12] = 8'd100;
    u_card.mem[494 + 4] = 8'hDA; u_card.mem[494 + 8] = 8'd200; u_card.mem[494 + 12] = 8'd16;
    u_card.mem[510] = 8'h55; u_card.mem[511] = 8'hAA;
    repeat (10) @(posedge clk);
    #1 rst = 1'b0;
    begin
      int guard;
      guard = 0;
      while (!ready && guard < 4_000_000) begin @(posedge clk); guard++; end
    end
    check(ready && card && slots == 4'b1001, "media: the card's two partitions");

    request(0, 1'b0, 3, 5);
    check(n_words == 5 * 256, $sformatf("media: %0d words read", n_words));
    errs = 0;
    for (int w = 0; w < 5 * 256; w++)
      if (rbuf[w] !== {u_card.mem[(32 + 3) * 512 + 2 * w + 1], u_card.mem[(32 + 3) * 512 + 2 * w]}) errs++;
    check(errs == 0, $sformatf("media: read: %0d words differ", errs));

    for (int w = 0; w < 8192; w++) wbuf[w] = 16'($urandom);
    request(0, 1'b1, 40, 4);
    errs = 0;
    for (int w = 0; w < 4 * 256; w++)
      if (wbuf[w] !== {u_card.mem[(32 + 40) * 512 + 2 * w + 1], u_card.mem[(32 + 40) * 512 + 2 * w]}) errs++;
    check(errs == 0, $sformatf("media: write: %0d words differ", errs));
    // a chunk that runs off the partition's end: its two blocks inside, then zeros
    request(0, 1'b0, 98, 4);
    errs = 0;
    for (int w = 0; w < 4 * 256; w++)
      if (rbuf[w] !== (w < 512 ? {u_card.mem[(32 + 98) * 512 + 2 * w + 1], u_card.mem[(32 + 98) * 512 + 2 * w]} : 16'h0000)) errs++;
    check(n_words == 4 * 256 && errs == 0, $sformatf("media: off the end: %0d words, %0d differ", n_words, errs));
    check(u_card.n_stop >= 3, "media: chunks moved as runs of blocks");
    request(3, 1'b0, 15, 1);
    check(rbuf[0] === {u_card.mem[215 * 512 + 1], u_card.mem[215 * 512]}, "media: the NVRAM's last block");
    check(!error && u_card.bad == 0, "media: no errors, no faults at the card");
    done = 1'b1;
  end
endmodule

// An SD card in SD mode, as far as sd_native drives one (SD Physical Layer
// Simplified Specification, chapter 4): CMD0, 8, 55 + ACMD41 (busy for the
// first polls), 2, 3, 7, 55 + ACMD6, 16, 17, 18, 24, 25, 12 (which ends a
// run of blocks, after which a written card is busy a while). The card takes CMD and
// DAT as the clock rises and changes its own as it falls. Every command's
// CRC7 and every written block's CRC16s are checked (bad counts what was
// wrong, with states and framing). Blocks go on four lines once ACMD6 has
// said so, the top nibble of a byte first, DAT3 its top bit.
module sd_native_model #(
  parameter int BLOCKS     = 64,
  parameter bit SDHC       = 1'b1,
  parameter int IDLE_POLLS = 3
)(
  input  logic       sck,
  input  logic       cmd_i,
  output logic       cmd_o,
  output logic       cmd_oe,
  input  logic [3:0] dat_i,
  output logic [3:0] dat_o,
  output logic       dat_oe,
  input  logic       bad_rd_crc_i,
  input  logic       refuse_wr_i
);
  logic [7:0] mem [BLOCKS * 512];
  int   bad, n_rd, n_wr, n_cmd_crc, polls, n_stop;
  initial n_stop = 0;
  logic wide, acmd, selected, ident;

  function automatic logic [6:0] crc7(input logic [6:0] c, input logic b);
    logic inv;
    inv = b ^ c[6];
    return {c[5:3], c[2] ^ inv, c[1:0], inv};
  endfunction
  function automatic logic [15:0] crc16(input logic [15:0] c, input logic b);
    logic inv;
    inv = b ^ c[15];
    return {c[14:12], c[11] ^ inv, c[10:5], c[4] ^ inv, c[3:0], inv};
  endfunction

  // a response of n bits (48 or 136) from the top of r, after a few clocks
  task automatic respond(input logic [135:0] r, input int n);
    repeat (4) @(negedge sck);
    for (int i = n - 1; i >= 0; i--) begin
      cmd_oe = 1'b1; cmd_o = r[i];
      @(negedge sck);
    end
    cmd_oe = 1'b0; cmd_o = 1'b1;
  endtask

  // a 48-bit response with its CRC: {0, 0, index, payload, crc, 1}
  task automatic r48(input logic [5:0] index, input logic [31:0] payload, input logic with_crc);
    logic [39:0] body;
    logic [6:0]  c;
    body = {2'b00, index, payload};
    c = '0;
    for (int i = 39; i >= 0; i--) c = crc7(c, body[i]);
    respond({88'd0, body, with_crc ? c : 7'h7F, 1'b1}, 48);
  endtask

  // what the command side asks of the data side
  int   d_mode;                              // 0 nothing, 1 send blocks, 2 take blocks
  int   d_blk;
  logic d_many;                              // until CMD12
  logic stop;                                // CMD12 came

  task automatic send_block(input int blk);
    logic [15:0] c [4];
    logic [3:0]  nib;
    for (int l = 0; l < 4; l++) c[l] = '0;
    dat_oe = 1'b1; dat_o = 4'h0;                      // the start bits
    @(negedge sck);
    for (int i = 0; i < 1024 && !stop; i++) begin
      nib = i[0] ? mem[blk * 512 + i / 2][3:0] : mem[blk * 512 + i / 2][7:4];
      for (int l = 0; l < 4; l++) c[l] = crc16(c[l], nib[l]);
      dat_o = nib;
      @(negedge sck);
    end
    if (bad_rd_crc_i) c[2] = ~c[2];
    for (int i = 15; i >= 0 && !stop; i--) begin
      dat_o = {c[3][i], c[2][i], c[1][i], c[0][i]};
      @(negedge sck);
    end
    dat_o = 4'hF;                                     // the end bits
    if (!stop) begin @(negedge sck); n_rd++; end
    dat_oe = 1'b0;
  endtask

  // a block from the host; got says one came (not a CMD12 instead), ok that it was taken
  task automatic take_block(input int blk, output logic got, output logic ok);
    logic [15:0] c [4];
    logic [15:0] rcv [4];
    logic [7:0]  buf_ [512];
    int          guard;
    got = 1'b0; ok = 1'b0;
    guard = 0;
    do begin @(posedge sck); guard++; end while (dat_i[0] && !stop && guard < 100000);
    if (stop || dat_i[0]) return;
    got = 1'b1;
    if (dat_i != 4'h0) bad++;                         // start bits on all four lines
    for (int l = 0; l < 4; l++) c[l] = '0;
    for (int i = 0; i < 1024; i++) begin
      @(posedge sck);
      for (int l = 0; l < 4; l++) c[l] = crc16(c[l], dat_i[l]);
      if (i[0]) buf_[i / 2][3:0] = dat_i; else buf_[i / 2][7:4] = dat_i;
    end
    for (int i = 15; i >= 0; i--) begin
      @(posedge sck);
      for (int l = 0; l < 4; l++) rcv[l][i] = dat_i[l];
    end
    @(posedge sck);
    if (dat_i != 4'hF) bad++;                         // end bits
    ok = 1'b1;
    for (int l = 0; l < 4; l++) if (rcv[l] != c[l]) ok = 1'b0;
    if (!ok) bad++;
    if (blk >= BLOCKS) begin ok = 1'b0; bad++; end
    if (refuse_wr_i) ok = 1'b0;
    // the CRC status on DAT0 two clocks on: 0, 010 taken / 101 CRC / 110 write error, 1; then busy
    repeat (3) @(negedge sck);
    begin
      logic [4:0] st;
      st = {1'b0, refuse_wr_i ? 3'b110 : ok ? 3'b010 : 3'b101, 1'b1};
      for (int i = 4; i >= 0; i--) begin
        dat_oe = 1'b1; dat_o = {3'b111, st[i]};
        @(negedge sck);
      end
    end
    if (ok) begin
      dat_o = 4'hE;
      repeat (40) @(negedge sck);
      for (int i = 0; i < 512; i++) mem[blk * 512 + i] = buf_[i];
      n_wr++;
    end
    dat_o = 4'hF;
    @(negedge sck);
    dat_oe = 1'b0;
  endtask

  // the data lines
  initial begin
    dat_o = 4'hF; dat_oe = 1'b0; d_mode = 0; d_blk = 0; d_many = 1'b0; stop = 1'b0;
    n_rd = 0; n_wr = 0;
    forever begin
      @(negedge sck);
      if (d_mode == 1) begin
        repeat (6) @(negedge sck);
        do begin
          if (d_blk >= BLOCKS) break;          // the card's end: nothing more until CMD12
          send_block(d_blk);
          d_blk++;
        end while (d_many && !stop);
        d_mode = 0;
      end else if (d_mode == 2) begin
        logic got, ok;
        do begin
          take_block(d_blk, got, ok);
          d_blk++;
        end while (d_many && got && ok && !stop);
        // a run ends with CMD12; the card is then busy a while longer
        if (d_many) begin
          while (!stop) @(negedge sck);
          dat_oe = 1'b1; dat_o = 4'hE;
          repeat (60) @(negedge sck);
          dat_o = 4'hF;
          @(negedge sck);
          dat_oe = 1'b0;
        end
        d_mode = 0;
      end
    end
  end

  logic [47:0] f;
  logic [6:0]  c7;
  logic [5:0]  ci;
  logic [31:0] arg;
  int          blk;

  // the command line
  initial begin
    cmd_o = 1'b1; cmd_oe = 1'b0;
    bad = 0; n_cmd_crc = 0; polls = 0;
    wide = 1'b0; acmd = 1'b0; selected = 1'b0; ident = 1'b0;
    forever begin
      // a command frame: 0, 1, index, argument, CRC7, 1
      do @(posedge sck); while (cmd_i);
      f[47] = 1'b0;
      for (int i = 46; i >= 0; i--) begin @(posedge sck); f[i] = cmd_i; end
      c7 = '0;
      for (int i = 47; i >= 8; i--) c7 = crc7(c7, f[i]);
      n_cmd_crc++;
      if (!f[46] || !f[0] || f[7:1] != c7) begin bad++; continue; end
      ci = f[45:40]; arg = f[39:8];
      blk = SDHC ? int'(arg) : int'(arg >> 9);
      if (d_mode != 0 && ci != 6'd12) bad++;          // only CMD12 during a transfer
      case (ci)
        6'd0:  begin wide = 1'b0; selected = 1'b0; ident = 1'b0; polls = 0; end
        6'd8:  r48(6'd8, {20'd0, arg[11:0]}, 1'b1);
        6'd55: begin acmd = 1'b1; r48(6'd55, 32'h0000_0120, 1'b1); end
        6'd41: begin
          if (!acmd) bad++;
          polls++;
          // R3: no index, no CRC
          r48(6'h3F, {polls > IDLE_POLLS, SDHC, 6'd0, 24'hFF8000}, 1'b0);
        end
        6'd2:  begin
          if (polls <= IDLE_POLLS) bad++;
          respond({2'b00, 6'h3F, 120'h012345_6789ABCD_EF001122_33445566, 7'h55, 1'b1}, 136);
          ident = 1'b1;
        end
        6'd3:  begin if (!ident) bad++; r48(6'd3, 32'hB36A_0500, 1'b1); end
        6'd7:  begin
          if (arg[31:16] != 16'hB36A) bad++; else selected = 1'b1;
          r48(6'd7, 32'h0000_0700, 1'b1);
        end
        6'd6:  begin
          if (!acmd || !selected) bad++;
          if (arg[1:0] == 2'b10) wide = 1'b1;
          r48(6'd6, 32'h0000_0920, 1'b1);
        end
        6'd16: begin if (arg != 32'd512 || !selected) bad++; r48(6'd16, 32'h0000_0900, 1'b1); end
        6'd17, 6'd18, 6'd24, 6'd25: begin
          if (!selected || !wide || blk >= BLOCKS || (!SDHC && arg[8:0] != '0)) begin
            bad++; r48(ci, 32'h8000_0900, 1'b1);
          end else begin
            r48(ci, 32'h0000_0900, 1'b1);
            stop = 1'b0; d_blk = blk; d_many = ci == 6'd18 || ci == 6'd25;
            d_mode = (ci == 6'd17 || ci == 6'd18) ? 1 : 2;
          end
        end
        6'd12: begin
          stop = 1'b1; n_stop++;
          r48(6'd12, 32'h0000_0900, 1'b1);
        end
        default: bad++;
      endcase
      if (ci != 6'd55) acmd = 1'b0;
    end
  end
endmodule
