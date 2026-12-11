// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_async_fifo: the two-clock FIFO between unrelated clocks, in three
// ratios (writer faster, reader faster, nearly equal): a counting pattern
// goes in with random gaps and must come out complete and in order with
// random gaps on the read side; full and empty are both reached.

module tb_async_fifo;
  import tb_pkg::*;

  localparam int DW = 16;
  localparam int AW = 3;
  localparam int N  = 4000;

  logic          wclk, rclk, wrst, rrst;
  logic          wen, ren, wfull, rempty;
  logic [DW-1:0] wdata, rdata;
  int            wgap, rgap;       // one cycle in (gap + 1) is active

  // four free-running clocks; each side picks one
  logic       c60, c200, c143, c137;
  logic [1:0] wsel, rsel;
  initial begin c60 = 0; c200 = 0; c143 = 0; c137 = 0; end
  always #8.333 c60  = ~c60;
  always #2.5   c200 = ~c200;
  always #3.5   c143 = ~c143;
  always #3.65  c137 = ~c137;
  assign wclk = wsel == 2'd0 ? c60 : wsel == 2'd1 ? c200 : wsel == 2'd2 ? c143 : c137;
  assign rclk = rsel == 2'd0 ? c60 : rsel == 2'd1 ? c200 : rsel == 2'd2 ? c143 : c137;

  async_fifo #(.DW(DW), .AW(AW)) dut (
    .wclk, .wrst, .wen_i(wen), .wdata_i(wdata), .wfull_o(wfull),
    .rclk, .rrst, .ren_i(ren), .rdata_o(rdata), .rempty_o(rempty));

  int sent, got, fulls, empties;

  always @(posedge wclk) begin
    if (wrst) begin
      sent <= 0; wen <= 1'b0; wdata <= '0; fulls <= 0;
    end else begin
      if (wen && !wfull) sent <= sent + 1;
      if (wen && wfull) fulls <= fulls + 1;
      // the next word once this one is in
      if (!wen || !wfull) begin
        wen   <= (sent + ((wen && !wfull) ? 1 : 0)) < N && $urandom_range(0, wgap) == 0;
        wdata <= DW'(sent + ((wen && !wfull) ? 1 : 0)) ^ DW'(16'h5A5A);
      end
    end
  end

  always @(posedge rclk) begin
    if (rrst) begin
      got <= 0; ren <= 1'b0; empties <= 0;
    end else begin
      ren <= $urandom_range(0, rgap) == 0;
      if (ren && rempty) empties <= empties + 1;
      if (ren && !rempty) begin
        if (rdata !== (DW'(got) ^ DW'(16'h5A5A))) check(1'b0, $sformatf("word %0d: got %04x", got, rdata));
        got <= got + 1;
      end
    end
  end

  task automatic run(input logic [1:0] ws, input logic [1:0] rs, input int wg, input int rg, input string what);
    wrst = 1'b1; rrst = 1'b1;
    #200;
    wsel = ws; rsel = rs; wgap = wg; rgap = rg;
    #400;
    @(posedge wclk); wrst = 1'b0;
    @(posedge rclk); rrst = 1'b0;
    fork
      begin wait (got == N); end
      begin repeat (N * 40 * (1 + wg + rg)) @(posedge c60); end
    join_any
    disable fork;
    check(got == N, $sformatf("%s: %0d of %0d words came out", what, got, N));
    check(sent == N, $sformatf("%s: %0d of %0d words went in", what, sent, N));
    #400;
    check(rempty, $sformatf("%s: empty at the end", what));
  endtask

  initial begin
    wsel = 2'd0; rsel = 2'd0; wgap = 0; rgap = 0;
    wrst = 1'b1; rrst = 1'b1;
    run(2'd0, 2'd1, 0, 0, "slow writer, fast reader");
    check(empties > 0, "the reader saw it empty");
    run(2'd1, 2'd0, 0, 0, "fast writer, slow reader");
    check(fulls > 0, "the writer saw it full");
    run(2'd2, 2'd3, 1, 1, "nearly equal clocks, gaps");
    run(2'd0, 2'd1, 3, 0, "slow writer with gaps");
    run(2'd1, 2'd0, 0, 3, "slow reader with gaps");
    tb_done("tb_async_fifo");
  end

endmodule
