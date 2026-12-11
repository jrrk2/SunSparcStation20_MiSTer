// SPDX-License-Identifier: GPL-2.0-or-later
//
// pkt_fifo: a store-and-forward FIFO of whole frames between two unrelated
// clocks, for the bytes between the Ethernet MAC and the machine.
//
// A frame is written a byte a cycle or slower (w_valid_i, w_last_i with its
// last byte) and becomes visible to the reader only when its last byte is
// in: the reader never sees part of a frame, and so can hand one to a MAC
// without a gap (the transmit MAC aborts a frame whose bytes stop coming).
// w_bad_i with the last byte discards the frame (a bad frame check
// sequence); so does running out of room in the middle of one. The writer
// is never held: a MAC's receive side cannot wait. w_room_o says a frame of
// ROOM bytes will fit, for a writer that can choose when to start.
//
// The reader's side is a byte stream with the first byte shown before it
// is asked for: r_valid_o, r_data_o, r_last_o, taken by r_ready_i, one
// every cycle if the reader wants.
//
// 2**AW bytes in a block RAM. The pointers cross as Gray codes through two
// flip-flops, as in rtl/lib/async_fifo.sv: the committed write pointer to
// the reader, the read pointer to the writer (for the room).

module pkt_fifo #(
  parameter int AW   = 14,                 // 2**AW bytes
  parameter int ROOM = 2048
)(
  input  logic       wclk,
  input  logic       wrst,
  input  logic       w_valid_i,
  input  logic [7:0] w_data_i,
  input  logic       w_last_i,
  input  logic       w_bad_i,
  output logic       w_room_o,

  input  logic       rclk,
  input  logic       rrst,
  output logic       r_valid_o,
  output logic [7:0] r_data_o,
  output logic       r_last_o,
  input  logic       r_ready_i
);

  logic [8:0] mem [2**AW];                 // {last, byte}

  function automatic logic [AW:0] g2b(input logic [AW:0] g);
    logic [AW:0] b;
    b[AW] = g[AW];
    for (int i = AW - 1; i >= 0; i--) b[i] = b[i+1] ^ g[i];
    return b;
  endfunction

  // ---------------------------------------------------------------- write --
  logic [AW:0] wptr, wcommit, wcgray;      // the next byte's place; the end of the last whole frame
  logic        over;                       // this frame ran out of room
  (* ASYNC_REG = "TRUE" *) logic [AW:0] rgray_w1, rgray_w2;
  logic [AW:0] rgray, used;
  logic        full;
  assign used = wptr - g2b(rgray_w2);
  assign full = used[AW];                  // 2**AW bytes in

  always_ff @(posedge wclk) begin
    if (w_valid_i && !full && !over) mem[wptr[AW-1:0]] <= {w_last_i, w_data_i};
    if (wrst) begin
      wptr <= '0; wcommit <= '0; wcgray <= '0; over <= 1'b0; w_room_o <= 1'b0;
      rgray_w1 <= '0; rgray_w2 <= '0;
    end else begin
      rgray_w1 <= rgray; rgray_w2 <= rgray_w1;
      w_room_o <= used < (AW+1)'(2**AW - ROOM);
      if (w_valid_i) begin
        if (w_last_i) begin
          over <= 1'b0;
          if (full || over || w_bad_i) wptr <= wcommit;          // the frame is gone
          else begin
            wptr    <= wptr + 1'b1;
            wcommit <= wptr + 1'b1;
            wcgray  <= (wptr + 1'b1) ^ ((wptr + 1'b1) >> 1);
          end
        end else if (full) over <= 1'b1;
        else if (!over) wptr <= wptr + 1'b1;
      end
    end
  end

  // ----------------------------------------------------------------- read --
  // The RAM is read a cycle ahead: its address is the byte the reader will
  // be looking at after this cycle.
  logic [AW:0] rptr, rnext, rngray;
  (* ASYNC_REG = "TRUE" *) logic [AW:0] wcgray_r1, wcgray_r2;
  logic [8:0]  q;
  assign rnext  = rptr + (AW+1)'(r_valid_o && r_ready_i);
  assign rngray = rnext ^ (rnext >> 1);

  always_ff @(posedge rclk) begin
    q <= mem[rnext[AW-1:0]];
    if (rrst) begin
      rptr <= '0; rgray <= '0; r_valid_o <= 1'b0; wcgray_r1 <= '0; wcgray_r2 <= '0;
    end else begin
      wcgray_r1 <= wcgray; wcgray_r2 <= wcgray_r1;
      rptr      <= rnext;
      rgray     <= rngray;
      r_valid_o <= rngray != wcgray_r2;
    end
  end
  assign r_data_o = q[7:0];
  assign r_last_o = q[8];

endmodule
