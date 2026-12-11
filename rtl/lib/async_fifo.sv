// SPDX-License-Identifier: GPL-2.0-or-later
//
// async_fifo: a first-word-fall-through FIFO between two unrelated clocks.
//
// 2**AW entries in a small RAM that is written in wclk and read
// combinationally in rclk; the read and write pointers cross as Gray codes
// through two flip-flops each (the classic scheme: Cummings, "Simulation
// and Synthesis Techniques for Asynchronous FIFO Design", SNUG 2002). An
// entry is written a full synchroniser delay before the read side can see
// its pointer, so the combinational read never sees a word in flight.
//
// wfull_o and rempty_o are registered and conservative: each side learns of
// the other's progress two of its own clocks late, never early.
//   write: wen_i with !wfull_o stores wdata_i (wen_i while full is ignored);
//   read:  rdata_o is the oldest word whenever !rempty_o; ren_i with
//          !rempty_o drops it.
//
// The two resets are each synchronous to their side and must cover the same
// stretch of time (both sides empty when either leaves reset): derive them
// from one source.
//
// Timing constraints: the two clocks are asynchronous to each other; the
// only crossings are the Gray pointers (wgray -> wgray_r1, rgray ->
// rgray_w1) and the RAM's data, stable long before it is read.

module async_fifo #(
  parameter int DW = 8,
  parameter int AW = 4                      // 2**AW entries, AW >= 2
)(
  input  logic          wclk,
  input  logic          wrst,
  input  logic          wen_i,
  input  logic [DW-1:0] wdata_i,
  output logic          wfull_o,

  input  logic          rclk,
  input  logic          rrst,
  input  logic          ren_i,
  output logic [DW-1:0] rdata_o,
  output logic          rempty_o
);

  logic [DW-1:0] mem [2**AW];

  logic [AW:0] wbin, wgray, wbin_n, wgray_n;
  logic [AW:0] rbin, rgray, rbin_n, rgray_n;
  (* ASYNC_REG = "TRUE" *) logic [AW:0] rgray_w1, rgray_w2;   // the read pointer in wclk
  (* ASYNC_REG = "TRUE" *) logic [AW:0] wgray_r1, wgray_r2;   // the write pointer in rclk

  // ---------------------------------------------------------------- write --
  logic wr;
  assign wr      = wen_i && !wfull_o;
  assign wbin_n  = wbin + (AW+1)'(wr);
  assign wgray_n = wbin_n ^ (wbin_n >> 1);

  always_ff @(posedge wclk) begin
    if (wr) mem[wbin[AW-1:0]] <= wdata_i;
    if (wrst) begin
      wbin <= '0; wgray <= '0; wfull_o <= 1'b1;        // (full in reset: nothing is taken)
      rgray_w1 <= '0; rgray_w2 <= '0;
    end else begin
      wbin <= wbin_n; wgray <= wgray_n;
      // full: the write pointer one lap ahead of the read pointer
      wfull_o <= wgray_n == {~rgray_w2[AW:AW-1], rgray_w2[AW-2:0]};
      rgray_w1 <= rgray; rgray_w2 <= rgray_w1;
    end
  end

  // ----------------------------------------------------------------- read --
  logic rd;
  assign rd      = ren_i && !rempty_o;
  assign rbin_n  = rbin + (AW+1)'(rd);
  assign rgray_n = rbin_n ^ (rbin_n >> 1);

  always_ff @(posedge rclk) begin
    if (rrst) begin
      rbin <= '0; rgray <= '0; rempty_o <= 1'b1;
      wgray_r1 <= '0; wgray_r2 <= '0;
    end else begin
      rbin <= rbin_n; rgray <= rgray_n;
      rempty_o <= rgray_n == wgray_r2;
      wgray_r1 <= wgray; wgray_r2 <= wgray_r1;
    end
  end

  assign rdata_o = mem[rbin[AW-1:0]];

endmodule
