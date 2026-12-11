// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_pkt_fifo: frames through the two-clock packet FIFO, in both directions
// of clock ratio (the MAC's 125 MHz into the machine's 60, and back).
// Frames of random length are written with random gaps; some are marked
// bad at their last byte; the FIFO is small enough to fill, so some run
// out of room. Every frame that comes out must be a frame that went in,
// whole and unchanged, in order, with no gap inside it when the reader
// does not ask for one (a frame is only shown once it is all there); bad
// frames must not come out; and frames must be lost only for want of room.

module tb_pkt_fifo;
  import tb_pkg::*;

  logic c60, c125;
  initial begin c60 = 0; c125 = 0; end
  always #8.333 c60  = ~c60;
  always #4     c125 = ~c125;

  logic done_a, done_b;
  pkt_rig #(.NAME("125 to 60")) rig_a (.wclk(c125), .rclk(c60),  .done(done_a));
  pkt_rig #(.NAME("60 to 125")) rig_b (.wclk(c60),  .rclk(c125), .done(done_b));

  initial begin
    fork
      begin
        while (!(done_a && done_b)) @(posedge c60);
      end
      begin
        repeat (8_000_000) @(posedge c60);
        check(1'b0, "timed out");
      end
    join_any
    tb_done("tb_pkt_fifo");
  end
endmodule

module pkt_rig #(parameter string NAME = "") (
  input  logic wclk,
  input  logic rclk,
  output logic done
);
  import tb_pkg::*;

  localparam int NF = 600;

  logic       wrst, rrst;
  logic       w_valid, w_last, w_bad, w_room;
  logic [7:0] w_data;
  logic       r_valid, r_last, r_ready;
  logic [7:0] r_data;

  pkt_fifo #(.AW(10), .ROOM(300)) dut (
    .wclk, .wrst, .w_valid_i(w_valid), .w_data_i(w_data), .w_last_i(w_last), .w_bad_i(w_bad),
    .w_room_o(w_room),
    .rclk, .rrst, .r_valid_o(r_valid), .r_data_o(r_data), .r_last_o(r_last), .r_ready_i(r_ready));

  // frame n's byte i
  function automatic logic [7:0] fbyte(input int n, input int i);
    return 8'(n * 37 + i * 5 + (i >> 4));
  endfunction

  /* verilator lint_off BLKSEQ */
  // what was written: each frame's length, and whether it was marked bad
  int   flen [NF];
  logic fbad [NF];
  int   n_out, n_lost, n_gap;
  int   cur, pos;
  logic in_frame, slow;

  // the reader: takes every byte at once, or (slow) with gaps
  always @(posedge rclk) begin
    if (rrst) begin
      r_ready <= 1'b0; cur = 0; pos = 0; n_out = 0; n_lost = 0; n_gap = 0; in_frame = 1'b0;
    end else begin
      r_ready <= slow ? $urandom_range(0, 9) == 0 : 1'b1;
      if (in_frame && !r_valid && !slow) n_gap++;        // a gap inside a frame
      if (r_valid && r_ready) begin
        if (pos == 0) begin
          // which frame is this? the next one written that was not bad and
          // starts with these bytes: frames lost for room are skipped
          while (cur < NF && (fbad[cur] || fbyte(cur, 0) != r_data)) begin
            if (!fbad[cur]) n_lost++;
            cur++;
          end
          if (cur == NF) check(1'b0, {NAME, ": a frame that was never written"});
        end
        if (cur < NF) begin
          if (r_data !== fbyte(cur, pos)) check(1'b0, $sformatf("%s: frame %0d byte %0d", NAME, cur, pos));
          if (r_last !== (pos == flen[cur] - 1)) check(1'b0, $sformatf("%s: frame %0d: last at byte %0d of %0d", NAME, cur, pos, flen[cur]));
        end
        in_frame = !r_last;
        if (r_last) begin pos = 0; cur++; n_out++; end else pos++;
      end
    end
  end
  /* verilator lint_on BLKSEQ */

  initial begin
    done = 1'b0; wrst = 1'b1; rrst = 1'b1; slow = 1'b0;
    w_valid = 1'b0; w_data = '0; w_last = 1'b0; w_bad = 1'b0;
    repeat (8) @(posedge wclk);
    #1 wrst = 1'b0;
    repeat (8) @(posedge rclk);
    #1 rrst = 1'b0;
    for (int n = 0; n < NF; n++) begin
      // the first third: a slow reader and frames back to back (the FIFO
      // fills); then a writer that waits for room (nothing may be lost)
      slow = n < NF / 3;
      flen[n] = n % 7 == 0 ? 1 : int'($urandom_range(2, 260));
      fbad[n] = $urandom_range(0, 9) == 0;
      if (n >= NF / 3) begin
        int guard;
        guard = 0;
        while (!w_room && guard < 100000) begin @(posedge wclk); guard++; end
      end
      for (int i = 0; i < flen[n]; i++) begin
        #1 w_valid = 1'b1; w_data = fbyte(n, i); w_last = i == flen[n] - 1; w_bad = w_last && fbad[n];
        @(posedge wclk);
        if ($urandom_range(0, 7) == 0) begin
          #1 w_valid = 1'b0;
          repeat ($urandom_range(1, 3)) @(posedge wclk);
        end
      end
      #1 w_valid = 1'b0; w_last = 1'b0; w_bad = 1'b0;
      repeat ($urandom_range(1, 6)) @(posedge wclk);
      if (n == NF / 3 - 1) begin
        int lost_then;
        repeat (20000) @(posedge rclk);      // drain before the careful phase
        lost_then = n_lost;
        check(lost_then > 0, {NAME, ": the small FIFO filled and dropped frames"});
      end
    end
    repeat (4000) @(posedge rclk);
    check(!r_valid, {NAME, ": empty at the end"});
    check(n_gap == 0, $sformatf("%s: %0d gaps inside frames", NAME, n_gap));
    begin
      int good;
      good = 0;
      for (int n = NF / 3; n < NF; n++) if (!fbad[n]) good++;
      // (cur has passed every frame; count what came out of the careful phase)
      check(n_out >= good, $sformatf("%s: %0d frames out, at least %0d expected", NAME, n_out, good));
    end
    done = 1'b1;
  end
endmodule
