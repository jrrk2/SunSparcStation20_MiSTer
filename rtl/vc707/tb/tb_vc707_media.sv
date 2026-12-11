// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_vc707_media: the SD card's partitions as the machine's image slots
// (vc707_media + sd_card) against a model of an SD card in SPI mode
// (sd_card_model, below) holding a partition table and four partitions.
//
// Three rigs run side by side: a block-addressed card (SDHC), a
// byte-addressed one, and no card at all. Each checks the mounts (which
// slots, their sizes, the NVRAM first), then moves blocks the way the
// machine's SCSI targets and nvram_sd do through hps_io's block interface
// and compares them with the card's memory: single blocks and chunks of up
// to 32, reads and writes, a block beyond the partition (zeros, nothing
// written), a card that fails a block once (retried) and three times
// (zeros, error_o).

module tb_vc707_media;
  import tb_pkg::*;

  logic clk;
  initial clk = 0;
  always #8.333 clk = ~clk;

  logic done_hc, done_sc, done_none;
  media_rig #(.SDHC(1'b1), .CARD(1'b1), .NAME("sdhc"))    rig_hc   (.clk, .done(done_hc));
  media_rig #(.SDHC(1'b0), .CARD(1'b1), .NAME("sdsc"))    rig_sc   (.clk, .done(done_sc));
  media_rig #(.SDHC(1'b1), .CARD(1'b0), .NAME("no card")) rig_none (.clk, .done(done_none));

  initial begin
    fork
      begin
        while (!(done_hc && done_sc && done_none)) @(posedge clk);
      end
      begin
        repeat (40_000_000) @(posedge clk);
        check(1'b0, $sformatf("timed out: done %b %b %b", done_hc, done_sc, done_none));
      end
    join_any
    tb_done("tb_vc707_media");
  end
endmodule

module media_rig #(
  parameter bit    SDHC = 1'b1,
  parameter bit    CARD = 1'b1,
  parameter string NAME = ""
)(
  input  logic clk,
  output logic done
);
  import tb_pkg::*;

  localparam int BLOCKS = 512;
  // the partitions: first block and size
  localparam int P_START [4] = '{64, 200, 300, 400};
  localparam int P_SIZE  [4] = '{100, 50, 40, 20};

  logic        rst;
  logic        sck, mosi, cs_n, miso, card_miso;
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
  logic        fail_rd, fail_wr;

  logic [3:0] dat_o, dat_oe;
  logic       cmd_oe;
  assign cs_n = dat_o[3];
  vc707_media #(.SIMU(1'b1), .NATIVE(1'b0)) dut (
    .clk, .rst, .sd_clk_o(sck), .sd_cmd_o(mosi), .sd_cmd_oe_o(cmd_oe), .sd_cmd_i(1'b1),
    .sd_dat_o(dat_o), .sd_dat_oe_o(dat_oe), .sd_dat_i({3'b111, miso}),
    .ready_o(ready), .card_o(card), .slots_o(slots), .busy_o(busy), .error_o(error),
    .img_mounted_o(img_mounted), .img_readonly_o(img_readonly), .img_size_o(img_size),
    .sd_lba_i(sd_lba), .sd_blk_cnt_i(sd_blk_cnt), .sd_rd_i(sd_rd), .sd_wr_i(sd_wr),
    .sd_ack_o(sd_ack), .sd_buff_addr_o(sd_buff_addr), .sd_buff_dout_o(sd_buff_dout),
    .sd_buff_din_i(sd_buff_din), .sd_buff_wr_o(sd_buff_wr));

  sd_card_model #(.BLOCKS(BLOCKS), .SDHC(SDHC)) u_card (
    .sck, .mosi, .cs_n, .miso(card_miso), .fail_rd_i(fail_rd), .fail_wr_i(fail_wr));
  assign miso = CARD ? card_miso : 1'b1;     // an empty socket: the pull-up

  // ----------------------------------------------------- the machine's side --
  /* verilator lint_off BLKSEQ */            // (the bench's own bookkeeping)
  logic [15:0] wbuf [8192];                  // what a slot gives for a write
  logic [15:0] rbuf [8192];                  // what a read brought
  int          n_words;
  always @(posedge clk) begin
    for (int k = 0; k < 4; k++) sd_buff_din[k] <= wbuf[sd_buff_addr];
    if (sd_buff_wr) begin
      rbuf[sd_buff_addr] = sd_buff_dout;
      n_words <= n_words + 1;
      if (sd_ack == '0) check(1'b0, {NAME, ": a word outside a transfer"});
    end
  end

  // the mounts, in the order they come
  int          n_mounts;
  logic [1:0]  m_slot [4];
  logic [63:0] m_size [4];
  logic [3:0]  mnt_d;
  always @(posedge clk) begin
    mnt_d <= rst ? '0 : img_mounted;
    if (!rst)
      for (int k = 0; k < 4; k++)
        if (img_mounted[k] && !mnt_d[k]) begin
          if (n_mounts < 4) begin m_slot[n_mounts] = 2'(k); m_size[n_mounts] = img_size; end
          n_mounts <= n_mounts + 1;
          if (ready) check(1'b0, {NAME, ": a mount after ready"});
        end
  end

  function automatic logic [7:0] card_byte(input int slot, input int lba, input int i);
    return u_card.mem[(P_START[slot] + lba) * 512 + i];
  endfunction

  // one request, as hps_io's clients make it: held until the ack rises,
  // over when it falls
  task automatic request(input int slot, input logic wr, input int lba, input int cnt);
    int guard;
    @(posedge clk); #1;
    n_words = 0;
    sd_lba[slot] = 32'(lba); sd_blk_cnt[slot] = 6'(cnt - 1);
    if (wr) sd_wr[slot] = 1'b1; else sd_rd[slot] = 1'b1;
    guard = 0;
    while (!sd_ack[slot] && guard < 100000) begin @(posedge clk); guard++; end
    check(sd_ack == 4'(1 << slot), {NAME, ": the slot's ack alone"});
    #1 sd_rd = '0; sd_wr = '0;
    guard = 0;
    while (sd_ack[slot] && guard < 30_000_000) begin @(posedge clk); guard++; end
    check(!sd_ack[slot], {NAME, ": the transfer ends"});
    @(posedge clk);
  endtask

  task automatic read_chk(input int slot, input int lba, input int cnt, input bit zeros);
    int errs;
    for (int w = 0; w < 8192; w++) rbuf[w] = 16'hDEAD;
    request(slot, 1'b0, lba, cnt);
    check(n_words == cnt * 256, $sformatf("%s: read slot %0d lba %0d: %0d words for %0d blocks", NAME, slot, lba, n_words, cnt));
    errs = 0;
    for (int w = 0; w < cnt * 256; w++) begin
      logic [15:0] e;
      e = zeros ? 16'h0000 : {card_byte(slot, lba, 2 * w + 1), card_byte(slot, lba, 2 * w)};
      if (rbuf[w] !== e) begin
        if (errs < 4) check(1'b0, $sformatf("%s: read slot %0d lba %0d word %0d: got %04x, expected %04x", NAME, slot, lba, w, rbuf[w], e));
        errs++;
      end
    end
    check(errs == 0, $sformatf("%s: read slot %0d lba %0d x %0d", NAME, slot, lba, cnt));
  endtask

  task automatic write_chk(input int slot, input int lba, input int cnt, input bit dropped);
    int errs;
    for (int w = 0; w < 8192; w++) wbuf[w] = 16'($urandom);
    request(slot, 1'b1, lba, cnt);
    errs = 0;
    if (!dropped)
      for (int w = 0; w < cnt * 256; w++)
        if ({card_byte(slot, lba, 2 * w + 1), card_byte(slot, lba, 2 * w)} !== wbuf[w]) errs++;
    check(errs == 0, $sformatf("%s: write slot %0d lba %0d x %0d: %0d words differ", NAME, slot, lba, cnt, errs));
  endtask

  initial begin
    done = 1'b0; rst = 1'b1;
    sd_rd = '0; sd_wr = '0; fail_rd = 1'b0; fail_wr = 1'b0; n_words = 0; n_mounts = 0;
    for (int k = 0; k < 4; k++) begin sd_lba[k] = '0; sd_blk_cnt[k] = '0; end
    // the card: a pattern, then the partition table
    for (int i = 0; i < BLOCKS * 512; i++) u_card.mem[i] = 8'(i * 7 + (i >> 9) * 13 + (i >> 5));
    for (int i = 446; i < 512; i++) u_card.mem[i] = 8'h00;
    for (int k = 0; k < 4; k++) begin
      u_card.mem[446 + 16 * k + 4] = 8'h83;
      for (int b = 0; b < 4; b++) begin
        u_card.mem[446 + 16 * k + 8 + b]  = 8'(P_START[k] >> (8 * b));
        u_card.mem[446 + 16 * k + 12 + b] = 8'(P_SIZE[k] >> (8 * b));
      end
    end
    u_card.mem[510] = 8'h55; u_card.mem[511] = 8'hAA;
    repeat (10) @(posedge clk);
    #1 rst = 1'b0;

    begin
      int guard;
      guard = 0;
      while (!ready && guard < 3_000_000) begin @(posedge clk); guard++; end
    end
    check(ready, {NAME, ": ready"});
    repeat (20) @(posedge clk);

    if (!CARD) begin
      check(!card && slots == '0 && n_mounts == 0, {NAME, ": nothing mounted"});
      // a request is still answered: zeros
      read_chk(2, 0, 2, 1'b1);
    end else begin
      check(card && slots == 4'b1111, {NAME, ": four slots"});
      check(n_mounts == 4, $sformatf("%s: %0d mounts", NAME, n_mounts));
      check(m_slot[0] == 2'd3 && m_size[0] == 64'd8192, {NAME, ": the NVRAM first, 8192 bytes"});
      check(m_slot[1] == 2'd0 && m_size[1] == 64'(P_SIZE[0]) * 512, {NAME, ": slot 0's size"});
      check(m_slot[2] == 2'd1 && m_size[2] == 64'(P_SIZE[1]) * 512, {NAME, ": slot 1's size"});
      check(m_slot[3] == 2'd2 && m_size[3] == 64'(P_SIZE[2]) * 512, {NAME, ": slot 2's size"});

      read_chk(0, 0, 1, 1'b0);
      read_chk(0, 5, 3, 1'b0);
      read_chk(1, 49, 1, 1'b0);              // a partition's last block
      read_chk(3, 15, 1, 1'b0);
      write_chk(1, 7, 1, 1'b0);
      read_chk(1, 7, 1, 1'b0);
      write_chk(0, 20, 4, 1'b0);
      read_chk(0, 19, 6, 1'b0);
      write_chk(3, 3, 1, 1'b0);
      if (SDHC) begin
        read_chk(0, 30, 32, 1'b0);           // hps_io's largest chunk
        write_chk(0, 60, 32, 1'b0);
        read_chk(0, 60, 32, 1'b0);
      end

      // beyond the partition: zeros, and nothing written (the next
      // partition's blocks stay)
      read_chk(2, 32'h4000_0000, 2, 1'b1);   // (the CD's track table is asked for up there)
      read_chk(1, 50, 1, 1'b1);
      begin
        int n0;
        n0 = u_card.n_wr;
        write_chk(1, 50, 2, 1'b1);
        check(u_card.n_wr == n0, {NAME, ": no write beyond the partition"});
      end
      // a chunk that runs off the end: its blocks inside are read
      read_chk(2, 38, 2, 1'b0);

      // the card fails a block once: the retry reads it
      begin
        fork
          begin
            fail_rd = 1'b1;
            @(posedge clk iff (dut.c_done && dut.c_err));
            fail_rd = 1'b0;
          end
          read_chk(0, 9, 1, 1'b0);
        join
        check(!error, {NAME, ": a retried block is no error"});
        // three times: zeros and the error flag
        fail_rd = 1'b1;
        read_chk(0, 9, 1, 1'b1);
        fail_rd = 1'b0;
        check(error, {NAME, ": error_o after three failures"});
        read_chk(0, 9, 1, 1'b0);
        fail_wr = 1'b1;
        request(0, 1'b1, 10, 1);
        fail_wr = 1'b0;
        write_chk(0, 10, 1, 1'b0);
      end
      check(u_card.bad == 0, $sformatf("%s: the card saw %0d protocol faults", NAME, u_card.bad));
    end
    done = 1'b1;
  end
endmodule

// sd_card_model: an SD card in SPI mode for the benches, as far as sd_card
// drives one (SD Physical Layer Simplified Specification, chapter 7):
// CMD0, CMD8, CMD55/ACMD41 (idle for the first IDLE_POLLS), CMD58, CMD16,
// CMD17 and CMD24 on a memory of BLOCKS 512-byte blocks. SDHC = 1 answers
// as a block-addressed card, 0 as a byte-addressed one. MOSI is sampled as
// SCK rises, MISO changes as it falls. Bytes with CS high are ignored.
//
// fail_rd_i / fail_wr_i make the next reads / writes fail (an error token,
// a "write error" data response) while they are high. n_rd/n_wr count the
// blocks moved; bad counts protocol faults the model saw.

module sd_card_model #(
  parameter int BLOCKS     = 1024,
  parameter bit SDHC       = 1'b1,
  parameter int IDLE_POLLS = 3
)(
  input  logic sck,
  input  logic mosi,
  input  logic cs_n,
  output logic miso,
  input  logic fail_rd_i,
  input  logic fail_wr_i
);

  logic [7:0] mem [BLOCKS * 512];
  int n_rd, n_wr, bad;

  // one byte each way; ok says CS was low throughout
  task automatic xfer(input logic [7:0] tx, output logic [7:0] rx, output logic ok);
    ok = 1'b1;
    for (int i = 7; i >= 0; i--) begin
      miso = cs_n ? 1'b1 : tx[i];
      @(posedge sck);
      rx[i] = mosi;
      if (cs_n) ok = 1'b0;
      @(negedge sck);
    end
  endtask

  task automatic put(input logic [7:0] tx);
    logic [7:0] rx;
    logic       ok;
    xfer(tx, rx, ok);
  endtask

  logic [7:0]  rx, c;
  logic        ok, idle, acmd;
  logic [31:0] arg, blk;
  int          polls;

  initial begin
    miso = 1'b1; n_rd = 0; n_wr = 0; bad = 0; idle = 1'b1; acmd = 1'b0; polls = 0;
    forever begin
      xfer(8'hFF, rx, ok);
      if (!ok || rx[7:6] != 2'b01) continue;
      c = {2'b00, rx[5:0]};
      for (int i = 3; i >= 0; i--) begin xfer(8'hFF, rx, ok); arg[8*i +: 8] = rx; end
      xfer(8'hFF, rx, ok);                 // the CRC
      put(8'hFF);                          // a byte before the response
      blk = SDHC ? arg : arg >> 9;
      case (c)
        8'd0:  begin idle = 1'b1; polls = 0; put(8'h01); end
        8'd8:  begin put(8'h01); put(8'h00); put(8'h00); put(arg[15:8]); put(arg[7:0]); end
        8'd55: begin acmd = 1'b1; put({7'd0, idle}); end
        8'd41: begin
          if (!acmd) bad++;
          polls++;
          if (polls > IDLE_POLLS) idle = 1'b0;
          put({7'd0, idle});
        end
        8'd58: begin put({7'd0, idle}); put({1'b1, SDHC, 6'd0}); put(8'hFF); put(8'h80); put(8'h00); end
        8'd16: begin if (arg != 32'd512) bad++; put(8'h00); end
        8'd17: begin
          if (idle || blk >= BLOCKS || (!SDHC && arg[8:0] != 9'd0)) begin bad++; put(8'h04); end
          else begin
            put(8'h00); put(8'hFF); put(8'hFF);
            if (fail_rd_i) put(8'h09);     // a data error token
            else begin
              put(8'hFE);
              for (int i = 0; i < 512; i++) put(mem[blk * 512 + i]);
              put(8'hAB); put(8'hCD);
              n_rd++;
            end
          end
        end
        8'd24: begin
          if (idle || blk >= BLOCKS) begin bad++; put(8'h04); end
          else begin
            logic [7:0] buf_ [512];
            put(8'h00);
            do xfer(8'hFF, rx, ok); while (rx != 8'hFE);
            for (int i = 0; i < 512; i++) begin xfer(8'hFF, rx, ok); buf_[i] = rx; end
            xfer(8'hFF, rx, ok); xfer(8'hFF, rx, ok);
            if (fail_wr_i) put(8'hED);     // data response: write error
            else begin
              put(8'hE5);                  // accepted
              for (int i = 0; i < 512; i++) mem[blk * 512 + i] = buf_[i];
              n_wr++;
            end
            repeat (5) put(8'h00);         // busy
          end
        end
        default: begin bad++; put(8'h04); end
      endcase
      if (c != 8'd55) acmd = 1'b0;
    end
  end

endmodule
