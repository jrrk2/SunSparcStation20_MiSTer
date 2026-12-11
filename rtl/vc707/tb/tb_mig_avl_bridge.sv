// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_mig_avl_bridge: the Avalon-to-MIG bridge against a model of the MIG's
// user interface (512-bit blocks, app_rdy and app_wdf_rdy dropping at
// random, read data after a varying latency, in order) on a 200 MHz clock
// unrelated to the machine's 60 MHz.
//
// The Avalon master does what the machine's masters do: single writes with
// byte enables, 4-beat write bursts with pauses, single reads, cache-line
// reads (4 words), reads that cross 64-byte blocks, and reads sent before
// the earlier ones' data has returned. Every word read is checked against
// a model of the memory, and the MIG model checks the commands themselves
// (block-aligned addresses, one block per write).

module tb_mig_avl_bridge;
  import tb_pkg::*;

  logic clk, ui_clk, rst, ui_rst, calib;
  initial begin clk = 0; ui_clk = 0; end
  always #8.333 clk    = ~clk;
  always #2.5   ui_clk = ~ui_clk;

  logic         wait_rq, rd, wr, rdv, ready;
  logic [7:0]   bc, be;
  logic [28:0]  addr;
  logic [63:0]  wd, rdata;
  logic [27:0]  app_addr;
  logic [2:0]   app_cmd;
  logic         app_en, app_rdy, app_wdf_wren, app_wdf_end, app_wdf_rdy, app_rd_data_valid;
  logic [511:0] app_wdf_data, app_rd_data;
  logic [63:0]  app_wdf_mask;

  mig_avl_bridge dut (
    .clk, .rst, .avl_waitrequest(wait_rq), .avl_burstcount(bc), .avl_address(addr), .avl_read(rd),
    .avl_write(wr), .avl_writedata(wd), .avl_byteenable(be), .avl_readdata(rdata),
    .avl_readdatavalid(rdv), .ready_o(ready),
    .ui_clk, .ui_rst, .init_calib_complete(calib), .app_addr, .app_cmd, .app_en, .app_rdy,
    .app_wdf_data, .app_wdf_mask, .app_wdf_wren, .app_wdf_end, .app_wdf_rdy, .app_rd_data,
    .app_rd_data_valid);

  // ------------------------------------------------------- the MIG model --
  // 2**BW blocks in each half of the module (the window and below it)
  localparam int BW = 6;
  logic [511:0] blk [2**(BW+1)];
  function automatic int bidx(input logic [27:0] a);
    return int'({a[26], a[BW+2:3]});
  endfunction

  logic [511:0] rq_data [$];
  int           rq_due [$];
  int           ui_cyc;
  int           n_wr, n_rd;

  always @(posedge ui_clk) begin
    ui_cyc <= ui_cyc + 1;
    app_rdy     <= $urandom_range(0, 3) != 0;
    app_wdf_rdy <= $urandom_range(0, 4) != 0;
    app_rd_data_valid <= 1'b0;
    if (ui_rst) begin
      rq_data.delete(); rq_due.delete();
    end else begin
      if (app_en && app_rdy) begin
        check(app_addr[2:0] == 3'd0 && !app_addr[27], "a block-aligned address within the module");
        if (app_cmd == 3'b001) begin
          rq_data.push_back(blk[bidx(app_addr)]);
          rq_due.push_back(ui_cyc + 12 + int'($urandom_range(0, 6)));
          n_rd <= n_rd + 1;
        end else begin
          check(app_cmd == 3'b000, "a write command");
          check(app_wdf_wren && app_wdf_rdy && app_wdf_end, "a write's data with its command");
          for (int i = 0; i < 64; i++)
            if (!app_wdf_mask[i]) blk[bidx(app_addr)][8*i +: 8] <= app_wdf_data[8*i +: 8];
          n_wr <= n_wr + 1;
        end
      end
      if (app_wdf_wren && app_wdf_rdy) check(app_en && app_rdy && app_cmd == 3'b000, "data only with a write command");
      if (rq_due.size() != 0 && rq_due[0] <= ui_cyc) begin
        app_rd_data <= rq_data.pop_front();
        void'(rq_due.pop_front());
        app_rd_data_valid <= 1'b1;
      end
    end
  end

  // ------------------------------------------------------ the memory model --
  logic [63:0] model [2**(BW+4)];           // words: {half, block, word}
  function automatic int midx(input logic [28:0] a);
    return int'({~a[26], a[BW+2:0]});
  endfunction
  // an address in one of the two halves
  function automatic logic [28:0] rnd_addr(input int span);
    logic [28:0] a;
    a = '0;
    a[26] = $urandom_range(0, 9) != 0;      // mostly the FPGA window
    a[BW+2:0] = (BW+3)'($urandom_range(0, 2**(BW+3) - 1 - span));
    return a;
  endfunction

  // the words expected back, in order
  logic [63:0] exp_q [$];
  int          n_got;
  always @(posedge clk) begin
    if (rdv && !rst) begin
      if (exp_q.size() == 0) check(1'b0, "read data nobody asked for");
      else begin
        logic [63:0] e;
        e = exp_q.pop_front();
        if (rdata !== e) check(1'b0, $sformatf("word %0d: got %016x, expected %016x", n_got, rdata, e));
      end
      n_got <= n_got + 1;
    end
  end

  // one Avalon beat: presented until it is taken
  task automatic beat(input logic r, input logic w, input logic [28:0] a, input logic [7:0] n,
                      input logic [63:0] d, input logic [7:0] e);
    #1;                                    // (never at the clock edge itself)
    rd = r; wr = w; addr = a; bc = n; wd = d; be = e;
    // (waitrequest depends on the clk domain alone: sampled mid-cycle)
    forever begin @(negedge clk); if (!wait_rq) break; end
    @(posedge clk);
    #1 rd = 1'b0; wr = 1'b0;
  endtask

  task automatic do_write(input logic [28:0] a, input int n);
    for (int i = 0; i < n; i++) begin
      logic [63:0] d;
      logic [7:0]  e;
      d = {$urandom, $urandom};
      e = n == 1 ? 8'($urandom) : 8'hFF;
      for (int b = 0; b < 8; b++) if (e[b]) model[midx(a) + i][8*b +: 8] = d[8*b +: 8];
      beat(1'b0, 1'b1, i == 0 ? a : '0, 8'(n), d, e);   // (the address counts only at the first beat)
      if ($urandom_range(0, 3) == 0) repeat ($urandom_range(1, 3)) @(posedge clk);   // a pause inside the burst
    end
  endtask

  task automatic do_read(input logic [28:0] a, input int n);
    for (int i = 0; i < n; i++) exp_q.push_back(model[midx(a) + i]);
    beat(1'b1, 1'b0, a, 8'(n), '0, '0);
  endtask

  task automatic drain;
    int guard;
    guard = 0;
    while (exp_q.size() != 0 && guard < 20000) begin @(posedge clk); guard++; end
    check(exp_q.size() == 0, "every read answered");
  endtask

  // a stuck bus ends the run
  int idle;
  always @(posedge clk) begin
    idle <= (rd || wr) && wait_rq ? idle + 1 : 0;
    if (idle == 5000 && calib) begin
      $display("FAIL: stuck: rd %b wr %b addr %x bc %0d; c_full %b rd_more %b rd_out %0d wr_left %0d q_v %b c_empty %b r_empty %b",
               rd, wr, addr, bc, dut.c_full, dut.rd_more, dut.rd_out, dut.wr_left, dut.q_v, dut.c_empty, dut.r_empty);
      $fatal(1, "stuck");
    end
  end

  initial begin
    rst = 1'b1; ui_rst = 1'b1; calib = 1'b0;
    rd = 1'b0; wr = 1'b0; addr = '0; bc = 8'd1; wd = '0; be = '0;
    ui_cyc = 0; n_wr = 0; n_rd = 0; n_got = 0;
    app_rdy = 1'b0; app_wdf_rdy = 1'b0; app_rd_data_valid = 1'b0; app_rd_data = '0;
    for (int i = 0; i < 2**(BW+1); i++) blk[i] = '0;
    for (int i = 0; i < 2**(BW+4); i++) model[i] = '0;
    #300;
    @(posedge ui_clk); #1 ui_rst = 1'b0;
    @(posedge clk);    #1 rst = 1'b0;

    // nothing is taken before calibration
    rd = 1'b1; addr = 29'h0400_0000;
    repeat (20) begin @(negedge clk); check(wait_rq, "waits for the calibration"); end
    #1 rd = 1'b0;
    @(posedge ui_clk); #1 calib = 1'b1;
    while (!ready) @(posedge clk);
    @(posedge clk); #1;

    // every byte lane of every word of a block, then the block read back
    for (int w = 0; w < 8; w++) do_write(29'h0400_0000 + 29'(w), 1);
    for (int w = 0; w < 8; w++) do_read(29'h0400_0000 + 29'(w), 1);
    drain();
    do_read(29'h0400_0000, 8);
    drain();

    // a line written as a burst, read as a burst
    do_write(29'h0400_0104, 4);
    do_read(29'h0400_0104, 4);
    do_read(29'h0400_0100, 4);
    drain();
    check(n_rd == 8 + 1 + 2, "a read within a block is one MIG read");

    // a read across blocks: 5 + 8 + 8 + 3 words
    do_write(29'h0400_0040, 4);
    do_write(29'h0400_0044, 4);
    do_write(29'h0400_0048, 4);
    do_write(29'h0400_0050, 4);
    do_read(29'h0400_0043, 24);
    drain();
    check(n_rd == 11 + 4, "a read across blocks is one MIG read per block");

    // the two halves do not overlap
    do_write(29'h0400_0010, 1);
    do_write(29'h0000_0010, 1);
    do_write(29'h03FE_0010, 1);              // (the mailbox's place: bits above the module ignored)
    do_read(29'h0400_0010, 1);
    do_read(29'h0000_0010, 1);
    drain();

    // random traffic; reads are sent without waiting for earlier ones
    for (int i = 0; i < 6000; i++) begin
      int k;
      k = int'($urandom_range(0, 9));
      if (k < 3)       do_write(rnd_addr(1), 1);
      else if (k == 3) begin logic [28:0] a; a = rnd_addr(4); a[1:0] = '0; do_write(a, 4); end
      else if (k < 7)  do_read(rnd_addr(1), 1);
      else if (k < 9)  begin logic [28:0] a; a = rnd_addr(4); a[1:0] = '0; do_read(a, 4); end
      else             do_read(rnd_addr(40), int'($urandom_range(1, 40)));
      if ($urandom_range(0, 7) == 0) repeat ($urandom_range(1, 30)) @(posedge clk);
      // a write changes what a later read expects, not an earlier one's:
      // the model is updated at the write, the expectations were taken
      // before, and the bridge keeps the order.
    end
    drain();
    check(n_wr > 1000 && n_got > 5000, "the run moved data");
    tb_done("tb_mig_avl_bridge");
  end

endmodule
