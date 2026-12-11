// SPDX-License-Identifier: GPL-2.0-or-later
//
// adv7511_init: sets up the VC707's HDMI transmitter (an Analog Devices
// ADV7511) over the board's main I2C bus, write-only, and does it again
// every REPEAT_MS: the chip forgets its registers when it powers down,
// which it does on its own while no monitor is attached.
//
// From the ADV7511 Programming Guide (Analog Devices, "Quick Start": the
// power-up bit, the registers that must be written with fixed values, the
// input and output format) and the VC707 user guide UG885 (the PCA9548 bus
// switch at 0x74, the ADV7511 behind its channel 5 at 0x39).
//
// The picture the chip is told to expect: 24-bit RGB 4:4:4 with separate
// syncs and a data enable, each colour in the top eight bits of its twelve
// (R on D[35:28], G on D[23:16], B on D[11:4]), sent on as RGB, as DVI (no
// info frames, no audio), the syncs with the polarity they come in with.
//
// The I2C master: 100 kHz, open drain (scl_t_o/sda_t_o high release the
// line, low drive it low), no clock stretching and no arbitration, which
// nothing on this bus needs. Every write is START, the address, one or two
// bytes, STOP. nack_o goes high when a byte of the last pass was not
// acknowledged (no chip answered) and done_o after the first pass.

module adv7511_init #(
  parameter int CLK_HZ    = 60_000_000,
  parameter int I2C_HZ    = 100_000,
  parameter int REPEAT_MS = 500
)(
  input  logic clk,
  input  logic rst,
  output logic scl_t_o,
  output logic sda_t_o,
  input  logic sda_i,
  output logic done_o,
  output logic nack_o
);

  // the writes: {7-bit address, two bytes?, first byte, second byte}
  localparam int N = 17;
  function automatic logic [23:0] wr_step(input logic [4:0] i);
    case (i)
      5'd0:    return {7'h74, 1'b0, 8'h20, 8'h00};   // the bus switch: channel 5 alone
      5'd1:    return {7'h39, 1'b1, 8'hD6, 8'hC0};   // hot plug detect taken as high
      5'd2:    return {7'h39, 1'b1, 8'h41, 8'h10};   // power up
      5'd3:    return {7'h39, 1'b1, 8'h98, 8'h03};   // the fixed registers
      5'd4:    return {7'h39, 1'b1, 8'h9A, 8'hE0};
      5'd5:    return {7'h39, 1'b1, 8'h9C, 8'h30};
      5'd6:    return {7'h39, 1'b1, 8'h9D, 8'h61};
      5'd7:    return {7'h39, 1'b1, 8'hA2, 8'hA4};
      5'd8:    return {7'h39, 1'b1, 8'hA3, 8'hA4};
      5'd9:    return {7'h39, 1'b1, 8'hE0, 8'hD0};
      5'd10:   return {7'h39, 1'b1, 8'hF9, 8'h00};
      5'd11:   return {7'h39, 1'b1, 8'h15, 8'h00};   // input: RGB 4:4:4, separate syncs
      5'd12:   return {7'h39, 1'b1, 8'h16, 8'h30};   // output 4:4:4, 8 bits a colour, RGB
      5'd13:   return {7'h39, 1'b1, 8'h17, 8'h00};   // sync polarities passed through
      5'd14:   return {7'h39, 1'b1, 8'h18, 8'h46};   // no colour space conversion
      5'd15:   return {7'h39, 1'b1, 8'h48, 8'h00};   // the colours at the top of their lanes
      default: return {7'h39, 1'b1, 8'hAF, 8'h14};   // DVI
    endcase
  endfunction

  // a quarter of a bit
  localparam int QDIV = CLK_HZ / (4 * I2C_HZ);
  localparam int QW   = $clog2(QDIV + 1);
  localparam int GAP  = REPEAT_MS * 4 * (I2C_HZ / 1000);   // quarters between passes
  localparam int GW   = $clog2(GAP + 1);
  logic [QW-1:0] qcnt;
  logic          tick;
  always_ff @(posedge clk) begin
    if (rst || qcnt == QW'(QDIV - 1)) qcnt <= '0;
    else qcnt <= qcnt + 1'b1;
    tick <= !rst && qcnt == QW'(QDIV - 1);
  end

  typedef enum logic [1:0] {S_GAP, S_START, S_BITS, S_STOP} state_t;
  state_t        st;
  logic [1:0]    q;                        // the quarter within a bit
  logic [4:0]    idx;                      // the write
  logic [26:0]   sh;                       // its bits, each byte followed by a released ack slot
  logic [4:0]    left;                     // bits left
  logic [8:0]    slot;                     // one hot across a byte: its top bit marks the ack slot
  logic [GW-1:0] gap;
  logic          nack_pass;
  logic [23:0]   w;
  assign w = wr_step(idx);

  always_ff @(posedge clk) begin
    if (rst) begin
      st <= S_GAP; q <= '0; idx <= '0; sh <= '1; left <= '0; slot <= 9'd1; gap <= GW'(64);
      scl_t_o <= 1'b1; sda_t_o <= 1'b1; done_o <= 1'b0; nack_o <= 1'b0; nack_pass <= 1'b0;
    end else if (tick) begin
      q <= q + 2'd1;
      case (st)
        // the bus idle; then the next write
        S_GAP: begin
          scl_t_o <= 1'b1; sda_t_o <= 1'b1; q <= '0;
          gap <= gap - 1'b1;
          if (gap == '0) begin
            st   <= S_START;
            sh   <= {w[23:17], 1'b0, 1'b1, w[15:8], 1'b1, w[7:0], 1'b1};
            left <= w[16] ? 5'd27 : 5'd18;
            slot <= 9'd1;
          end
        end
        // SDA falls while SCL is high, then SCL falls
        S_START: begin
          if (q == 2'd1) sda_t_o <= 1'b0;
          if (q == 2'd3) begin scl_t_o <= 1'b0; st <= S_BITS; end
        end
        // a bit: SDA set while SCL is low, SCL high for two quarters
        S_BITS: begin
          case (q)
            2'd0: sda_t_o <= sh[26];
            2'd1: scl_t_o <= 1'b1;
            2'd2: if (slot[8] && sda_i) nack_pass <= 1'b1;
            default: begin
              scl_t_o <= 1'b0;
              sh   <= {sh[25:0], 1'b1};
              slot <= {slot[7:0], slot[8]};
              left <= left - 5'd1;
              if (left == 5'd1) st <= S_STOP;
            end
          endcase
        end
        // SDA low, SCL high, then SDA rises
        default: begin
          case (q)
            2'd0: sda_t_o <= 1'b0;
            2'd1: scl_t_o <= 1'b1;
            2'd2: sda_t_o <= 1'b1;
            default: begin
              st <= S_GAP;
              if (idx == 5'(N - 1)) begin
                idx <= '0; gap <= GW'(GAP); done_o <= 1'b1;
                nack_o <= nack_pass; nack_pass <= 1'b0;
              end else begin
                idx <= idx + 5'd1; gap <= GW'(8);
              end
            end
          endcase
        end
      endcase
    end
  end

endmodule
