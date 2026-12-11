// SPDX-License-Identifier: GPL-2.0-or-later
//
// sd_card: an SD card in SPI mode, 512-byte blocks one at a time.
//
// From the SD Physical Layer Simplified Specification (SD Association),
// chapter 7 "SPI Mode": the power-up sequence, the command frame, R1/R3/R7,
// the data tokens.
//
// Start-up: 2 ms, 80 clocks with CS high, then at 400 kHz
//   CMD0 (go idle; repeated until the card answers: no answer = no card)
//   CMD8 (0x1AA: a version 2 card answers, a version 1 card rejects it)
//   CMD55 + ACMD41 (HCS for a version 2 card) until the card leaves idle
//   CMD58 (the OCR: CCS says the card addresses blocks, not bytes)
//   CMD16 (512-byte blocks) for a byte-addressed card
// and from then on the fast clock (clk / (2 * FAST_DIV)). ready_o rises
// when the card is up; fail_o when it did not come up (no card, or one that
// does not answer as the specification says).
//
// A transfer: start_i for one cycle with we_i and lba_i while idle
// (ready_o and no transfer running).
//  - read (CMD17): the 512 bytes come on rd_data_o with rd_valid_o, at
//    least 16 * FAST_DIV cycles apart;
//  - write (CMD24): the block's bytes are taken from wr_data_i, which must
//    be byte wr_idx_o of the block within eight cycles of wr_idx_o changing
//    (it is 0 from the start).
// done_o for one cycle ends it, with err_o if the card refused the command,
// sent an error token or timed out; a read may have delivered some bytes
// by then. The caller repeats a failed transfer if it wants to.
//
// SCK idles low; MOSI changes as SCK falls and the card samples it as SCK
// rises (SPI mode 0). MISO, which the card changes after SCK falls, is
// registered once and taken at the next fall: a full SCK period, less one
// clk cycle, after it was launched.

module sd_card #(
  parameter int CLK_HZ   = 60_000_000,
  parameter int FAST_DIV = 2,              // clk cycles in half an SCK period once the card is up
  parameter bit SIMU     = 1'b0            // 1: short waits (benches)
)(
  input  logic        clk,
  input  logic        rst,

  output logic        sck_o,
  output logic        mosi_o,
  output logic        cs_n_o,
  input  logic        miso_i,

  output logic        ready_o,
  output logic        fail_o,

  input  logic        start_i,
  input  logic        we_i,
  input  logic [31:0] lba_i,
  output logic        done_o,
  output logic        err_o,
  output logic [7:0]  rd_data_o,
  output logic        rd_valid_o,
  output logic [8:0]  wr_idx_o,
  input  logic [7:0]  wr_data_i
);

  localparam int SLOW_DIV = SIMU ? 4 : CLK_HZ / 800_000;      // 400 kHz
  localparam int PWR_WAIT = SIMU ? 200 : CLK_HZ / 500;        // 2 ms
  localparam int DVW      = $clog2(SLOW_DIV > FAST_DIV ? SLOW_DIV : FAST_DIV) + 1;
  localparam int PWW      = $clog2(PWR_WAIT + 1);

  // ------------------------------------------------------- the byte mover --
  logic           fast;
  logic           x_go, x_busy, x_done;
  logic [7:0]     x_tx, x_rx;
  logic [6:0]     sh;                      // the bits still to send
  logic [3:0]     x_ph;                    // the half-bit: even SCK rises, odd it falls
  logic [DVW-1:0] x_div, div_top;
  logic           miso_q;
  assign div_top = fast ? DVW'(FAST_DIV - 1) : DVW'(SLOW_DIV - 1);

  always_ff @(posedge clk) begin
    miso_q <= miso_i;
    x_done <= 1'b0;
    if (rst) begin
      x_busy <= 1'b0; sck_o <= 1'b0; mosi_o <= 1'b1; x_ph <= '0; x_div <= '0; sh <= '1; x_rx <= '1;
    end else if (!x_busy) begin
      if (x_go) begin
        x_busy <= 1'b1; sh <= x_tx[6:0]; mosi_o <= x_tx[7]; x_ph <= '0; x_div <= div_top;
      end
    end else if (x_div != '0) begin
      x_div <= x_div - 1'b1;
    end else begin
      x_div <= div_top;
      x_ph  <= x_ph + 4'd1;
      if (!x_ph[0]) begin
        sck_o <= 1'b1;
      end else begin
        sck_o  <= 1'b0;
        x_rx   <= {x_rx[6:0], miso_q};
        sh     <= {sh[5:0], 1'b1};
        mosi_o <= sh[6];
        if (x_ph == 4'd15) begin x_busy <= 1'b0; x_done <= 1'b1; end
      end
    end
  end

  // ---------------------------------------------------------- the commands --
  typedef enum logic [3:0] {
    T_PWR, T_CLK80, T_CMD, T_R1, T_R4, T_GAP, T_NEXT, T_IDLE, T_FAIL,
    T_TOKEN, T_DATA, T_WPRE, T_WDATA, T_WRESP, T_WBUSY
  } tstate_t;
  typedef enum logic [3:0] {
    I_CMD0, I_CMD8, I_CMD55, I_ACMD41, I_CMD58, I_CMD16, I_RD, I_WR
  } step_t;

  tstate_t        ts;
  step_t          step;
  logic           x_pend;                  // a byte is on its way
  logic [47:0]    cmd;                     // the frame, first byte on top
  logic [9:0]     n;                       // bytes left in this state / the data index
  logic [7:0]     r1;
  logic [31:0]    r32;
  logic           want4;                   // four more bytes after R1
  logic           v2, sdhc, op_err;
  logic [7:0]     tries0;                  // CMD0s sent
  logic [11:0]    tries41;                 // ACMD41s sent
  logic [19:0]    tmo;                     // bytes waited for a token or for busy to end
  logic [PWW-1:0] pwr;

  function automatic logic [47:0] frame(input logic [5:0] c, input logic [31:0] arg, input logic [7:0] crc);
    return {2'b01, c, arg, crc};
  endfunction

  // start a command: its frame, and whether R1 is followed by four bytes
  task automatic issue(input step_t s, input logic [5:0] c, input logic [31:0] arg,
                       input logic [7:0] crc, input logic w4);
    step <= s; cmd <= frame(c, arg, crc); want4 <= w4; n <= 10'd6;
    cs_n_o <= 1'b0; ts <= T_CMD;
  endtask

  logic [31:0] addr;                       // the card's address of the block
  assign addr = sdhc ? lba_i : {lba_i[22:0], 9'd0};

  always_ff @(posedge clk) begin
    x_go <= 1'b0; done_o <= 1'b0; rd_valid_o <= 1'b0;
    if (rst) begin
      ts <= T_PWR; step <= I_CMD0; x_pend <= 1'b0; cs_n_o <= 1'b1; fast <= 1'b0;
      ready_o <= 1'b0; fail_o <= 1'b0; err_o <= 1'b0; op_err <= 1'b0;
      cmd <= '1; n <= '0; r1 <= '1; r32 <= '0; want4 <= 1'b0; v2 <= 1'b0; sdhc <= 1'b0;
      tries0 <= '0; tries41 <= '0; tmo <= '0; pwr <= PWW'(PWR_WAIT);
      x_tx <= '1; rd_data_o <= '0; wr_idx_o <= '0;
    end else begin
      case (ts)
        T_PWR: begin
          pwr <= pwr - 1'b1;
          if (pwr == '0) begin ts <= T_CLK80; n <= 10'd10; end
        end

        // every state below moves one byte at a time: send, then look
        default: begin
          if (!x_pend) begin
            if (ts != T_IDLE && ts != T_FAIL && ts != T_NEXT) begin
              x_go <= 1'b1; x_pend <= 1'b1;
              case (ts)
                T_CMD:   begin x_tx <= cmd[47:40]; cmd <= {cmd[39:0], 8'hFF}; end
                T_WPRE:  x_tx <= n == 10'd1 ? 8'hFE : 8'hFF;
                T_WDATA: begin
                  // the block, then two CRC bytes (not checked in SPI mode)
                  x_tx <= n > 10'd2 ? wr_data_i : 8'hFF;
                  wr_idx_o <= wr_idx_o + 9'd1;
                end
                default: x_tx <= 8'hFF;
              endcase
            end
          end else if (x_done) begin
            x_pend <= 1'b0;
            n <= n - 10'd1;
            tmo <= tmo + 20'd1;
            case (ts)
              T_CLK80: if (n == 10'd1) issue(I_CMD0, 6'd0, 32'd0, 8'h95, 1'b0);

              T_CMD: if (n == 10'd1) begin ts <= T_R1; n <= 10'd16; end

              // R1: the first byte with its top bit clear, within 16
              T_R1: begin
                if (!x_rx[7] || n == 10'd1) begin
                  r1 <= x_rx;
                  if (x_rx[7]) ts <= T_GAP;
                  else if (want4) begin ts <= T_R4; n <= 10'd4; end
                  else if (step == I_RD && x_rx == 8'h00) begin ts <= T_TOKEN; tmo <= '0; end
                  else if (step == I_WR && x_rx == 8'h00) begin ts <= T_WPRE; n <= 10'd2; end
                  else ts <= T_GAP;
                end
              end

              T_R4: begin
                r32 <= {r32[23:0], x_rx};
                if (n == 10'd1) ts <= T_GAP;
              end

              // CS has gone high: eight clocks let the card release MISO
              T_GAP: ts <= T_NEXT;

              // a read: the start token, 512 bytes, two CRC bytes
              T_TOKEN: begin
                if (x_rx == 8'hFE) begin ts <= T_DATA; n <= 10'd514; end
                else if (x_rx != 8'hFF || &tmo) begin op_err <= 1'b1; ts <= T_GAP; end
              end
              T_DATA: begin
                if (n > 10'd2) begin rd_data_o <= x_rx; rd_valid_o <= 1'b1; end
                if (n == 10'd1) ts <= T_GAP;
              end

              // a write: a byte of clocks, the token, 512 bytes, two CRC
              // bytes; then the data response and the busy time
              T_WPRE:  if (n == 10'd1) begin ts <= T_WDATA; n <= 10'd514; end
              T_WDATA: if (n == 10'd1) begin ts <= T_WRESP; n <= 10'd8; end
              T_WRESP: begin
                if (x_rx != 8'hFF) begin
                  if (x_rx[4:0] != 5'b00101) op_err <= 1'b1;
                  ts <= T_WBUSY; tmo <= '0;
                end else if (n == 10'd1) begin op_err <= 1'b1; ts <= T_GAP; end
              end
              T_WBUSY: begin
                if (x_rx == 8'hFF) ts <= T_GAP;
                else if (&tmo) begin op_err <= 1'b1; ts <= T_GAP; end
              end
              default: ;
            endcase
          end

          // CS up for the gap
          if (ts == T_GAP) cs_n_o <= 1'b1;

          // what comes after a command
          if (ts == T_NEXT) begin
            case (step)
              I_CMD0: begin
                tries0 <= tries0 + 8'd1;
                if (r1 == 8'h01) issue(I_CMD8, 6'd8, 32'h0000_01AA, 8'h87, 1'b1);
                else if (&tries0) ts <= T_FAIL;
                else issue(I_CMD0, 6'd0, 32'd0, 8'h95, 1'b0);
              end
              I_CMD8: begin
                v2 <= r1 == 8'h01 && r32[11:0] == 12'h1AA;
                issue(I_CMD55, 6'd55, 32'd0, 8'h01, 1'b0);
              end
              I_CMD55: issue(I_ACMD41, 6'd41, {1'b0, v2, 30'd0}, 8'h01, 1'b0);
              I_ACMD41: begin
                tries41 <= tries41 + 12'd1;
                if (r1 == 8'h00) issue(I_CMD58, 6'd58, 32'd0, 8'h01, 1'b1);
                else if (r1 != 8'h01 || &tries41) ts <= T_FAIL;
                else issue(I_CMD55, 6'd55, 32'd0, 8'h01, 1'b0);
              end
              I_CMD58: begin
                sdhc <= r32[30];
                if (r1 != 8'h00) ts <= T_FAIL;
                else if (r32[30]) begin ts <= T_IDLE; ready_o <= 1'b1; fast <= 1'b1; end
                else issue(I_CMD16, 6'd16, 32'd512, 8'h01, 1'b0);
              end
              I_CMD16: begin
                if (r1 != 8'h00) ts <= T_FAIL;
                else begin ts <= T_IDLE; ready_o <= 1'b1; fast <= 1'b1; end
              end
              default: begin           // I_RD, I_WR: the transfer is over
                done_o <= 1'b1;
                err_o  <= op_err || r1 != 8'h00;
                ts     <= T_IDLE;
              end
            endcase
          end

          if (ts == T_IDLE && start_i) begin
            op_err <= 1'b0; wr_idx_o <= '0; tmo <= '0;
            if (we_i) issue(I_WR, 6'd24, addr, 8'h01, 1'b0);
            else      issue(I_RD, 6'd17, addr, 8'h01, 1'b0);
          end

          if (ts == T_FAIL) begin fail_o <= 1'b1; cs_n_o <= 1'b1; end
        end
      endcase
    end
  end

  /* verilator lint_off UNUSEDSIGNAL */
  wire unused_ok = ^{r32[31], r32[29:12], lba_i[31:23]};
  /* verilator lint_on UNUSEDSIGNAL */

endmodule
