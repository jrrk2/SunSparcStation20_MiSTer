// SPDX-License-Identifier: GPL-2.0-or-later
//
// sd_native: an SD card in SD mode on four data lines, 512-byte blocks, one
// or a run of up to 32 a transfer, with the port towards vc707_media that
// sd_card (the SPI driver) has, and a block count.
//
// The bits are moved by the OpenCores SD controller's engines in
// rtl/vc707/sdhost/ (LGPL): sd_cmd_serial_host sends a command and takes
// its response, sd_data_serial_host sends or takes a block with its CRCs.
// This module is the sequencer above them, the part a processor's driver
// plays elsewhere. From the SD Physical Layer Simplified Specification
// (SD Association), chapter 4 "SD Memory Card Functional Description":
//
//   start-up, at 400 kHz, one data line:
//     CMD0   go idle
//     CMD8   0x1AA: a version 2 card echoes it
//     CMD55 + ACMD41 (HCS for a version 2 card, 3.2-3.4 V) until the card
//            is no longer busy; its OCR's CCS says it addresses blocks
//     CMD2   the CID (not kept)       CMD3   the card's address, RCA
//     CMD7   select it                CMD55 + ACMD6  four data lines
//     CMD16  512-byte blocks
//   then at the fast clock (clk / (2 * FAST_DIV), 15 MHz from 60: default
//   speed, no CMD6 switch):
//     CMD17  read one block           CMD24  write one block
//     CMD18  read blocks              CMD25  write blocks
//     CMD12  ends CMD18 and CMD25 (the card sends, or waits for, blocks
//            until it comes), and gets the card back after any transfer
//            that failed; the card may then be busy (DAT0 low) while it
//            programs, and nothing more is sent until it is not
//
// The SD clock runs all the time. The engines advance on the tick that
// makes the pin fall, so the host's bits change as the clock falls and the
// card takes them as it rises; the card's bits, which it changes after the
// clock falls, are registered at the pad and taken a whole clock later.
//
// The port (see sd_card.sv): ready_o / fail_o after the start-up;
// start_i with we_i, lba_i and count_i (blocks, 1 to 32) begins a
// transfer; a read's bytes come on rd_data_o with rd_valid_o, four clk
// cycles apart within a word, block after block; a write's bytes are
// fetched ahead by index, wr_data_i being byte wr_idx_o of the whole
// transfer within four cycles of wr_idx_o changing; done_o ends it, with
// err_o for no or a bad response, a CRC error either way, a block the
// card refused, or a time-out. After an error the caller cannot tell how
// many blocks went: it repeats the transfer.

module sd_native #(
  parameter int CLK_HZ   = 60_000_000,
  parameter int FAST_DIV = 2,              // clk cycles in half an SD clock once the card is up (>= 2)
  parameter bit SIMU     = 1'b0
)(
  input  logic        clk,
  input  logic        rst,

  output logic        sd_clk_o,
  output logic        sd_cmd_o,
  output logic        sd_cmd_oe_o,
  input  logic        sd_cmd_i,
  output logic [3:0]  sd_dat_o,
  output logic        sd_dat_oe_o,
  input  logic [3:0]  sd_dat_i,

  output logic        ready_o,
  output logic        fail_o,

  input  logic        start_i,
  input  logic        we_i,
  input  logic [31:0] lba_i,
  input  logic [5:0]  count_i,
  output logic        done_o,
  output logic        err_o,
  output logic [7:0]  rd_data_o,
  output logic        rd_valid_o,
  output logic [13:0] wr_idx_o,
  input  logic [7:0]  wr_data_i
);

  localparam int SLOW_DIV = SIMU ? 4 : CLK_HZ / 800_000;       // 400 kHz
  localparam int DVW      = $clog2(SLOW_DIV > FAST_DIV ? SLOW_DIV : FAST_DIV) + 1;
  localparam logic [31:0] CMD_TMO  = 32'd400;                  // SD clocks to wait for a response
  localparam logic [31:0] DATA_TMO = SIMU ? 32'd40_000 : 32'd8_000_000;   // 0.5 s at 15 MHz

  // ------------------------------------------------------------ the clock --
  logic           fast;
  logic [DVW-1:0] div;
  logic           ce, ce_n;                // the pin falls / rises after this cycle
  always_ff @(posedge clk) begin
    ce <= 1'b0; ce_n <= 1'b0;
    if (rst) begin div <= '0; sd_clk_o <= 1'b0; end
    else if (div != '0) div <= div - 1'b1;
    else begin
      div <= fast ? DVW'(FAST_DIV - 1) : DVW'(SLOW_DIV - 1);
      sd_clk_o <= !sd_clk_o;
      ce   <= sd_clk_o;
      ce_n <= !sd_clk_o;
    end
  end

  // the pads' input registers
  logic       cmd_q;
  logic [3:0] dat_q;
  always_ff @(posedge clk) begin cmd_q <= sd_cmd_i; dat_q <= sd_dat_i; end

  // ---------------------------------------------------------- the engines --
  logic [2:0]   c_setting;                 // [0] a response, [1] a long one, [2] data follows
  logic [37:0]  c_cmd;                     // {index, argument}
  logic         c_start, c_finish, c_crc_ok;
  logic [133:0] c_resp;
  logic [31:0]  c_wait;
  /* verilator lint_off UNUSEDSIGNAL */
  logic         c_index_ok, c_start_data;
  logic [6:0]   c_crc_val;
  logic [47:0]  c_packet;
  /* verilator lint_on UNUSEDSIGNAL */

  sd_cmd_serial_host u_cmd (
    .sd_clk(clk), .sd_ce(ce), .rst(rst),
    .setting_i(c_setting), .cmd_i(c_cmd), .start_i(c_start), .timeout_i(CMD_TMO),
    .response_o(c_resp), .crc_ok_o(c_crc_ok), .index_ok_o(c_index_ok), .finish_o(c_finish),
    .wait_reg_o(c_wait), .crc_val_o(c_crc_val), .packet_o(c_packet), .start_data_o(c_start_data),
    .cmd_dat_i(cmd_q), .cmd_out_o(sd_cmd_o), .cmd_oe_o(sd_cmd_oe_o));

  logic [31:0] d_in, d_out;
  logic        d_rd, d_we, d_finish, d_crc_ok, d_busy;
  logic [1:0]  d_start;                    // 01 write, 10 read, 11 abort
  logic        bus4;
  logic [5:0]  count;                      // the transfer's blocks
  logic [31:0] d_wait;
  logic        d_card_busy;                // DAT0 is low
  /* verilator lint_off UNUSEDSIGNAL */
  logic [15:0] d_cnt;
  /* verilator lint_on UNUSEDSIGNAL */

  sd_data_serial_host u_data (
    .sd_clk(clk), .sd_ce(ce), .sd_ce_n(ce_n), .rst(rst),
    .data_in(d_in), .rd(d_rd), .data_out(d_out), .we(d_we),
    .DAT_oe_o(sd_dat_oe_o), .DAT_dat_o(sd_dat_o), .DAT_dat_i(dat_q),
    .blksize(12'd512), .bus_4bit(bus4), .blkcnt({10'd0, count}), .blk_go(1'b1), .start(d_start),
    .byte_alignment(2'd0), .timeout_i(DATA_TMO),
    .sd_data_busy(d_card_busy), .busy(d_busy), .crc_ok(d_crc_ok), .finish_o(d_finish),
    .wait_reg_o(d_wait), .transf_cnt_o(d_cnt));

  // ------------------------------------------------------ a read's bytes --
  // each word the data engine hands over, its four bytes four cycles apart
  logic        d_we_q;
  logic [31:0] rx_w;
  logic [4:0]  rx_n;                       // cycles left of this word (0: idle)
  always_ff @(posedge clk) begin
    d_we_q <= d_we;
    rd_valid_o <= 1'b0;
    if (rst) rx_n <= '0;
    else if (d_we && !d_we_q && d_start == 2'b10) begin rx_w <= d_out; rx_n <= 5'd16; end
    else if (rx_n != '0) begin
      rx_n <= rx_n - 5'd1;
      if (rx_n[1:0] == 2'd0) begin
        rd_data_o  <= rx_w[31:24];
        rd_valid_o <= 1'b1;
        rx_w       <= {rx_w[23:0], 8'h00};
      end
    end
  end

  // ----------------------------------------------------- a write's bytes --
  // the word after the one the engine has, put together ahead of its call
  logic        d_rd_q;
  logic [31:0] tx_next;
  logic [2:0]  tx_byte;                    // bytes of tx_next fetched (4: ready)
  logic [2:0]  tx_wait;
  logic        tx_clr;                     // a transfer starts: from byte 0
  always_ff @(posedge clk) begin
    d_rd_q <= d_rd;
    if (rst || tx_clr) begin
      wr_idx_o <= '0; tx_byte <= '0; tx_wait <= '0; d_in <= '0;
    end else begin
      if (d_rd && !d_rd_q) begin           // the engine takes the next word
        d_in <= tx_next; tx_byte <= '0; tx_wait <= '0;
      end else if (tx_byte != 3'd4) begin
        tx_wait <= tx_wait + 3'd1;
        if (tx_wait == 3'd4) begin
          tx_next  <= {tx_next[23:0], wr_data_i};
          tx_byte  <= tx_byte + 3'd1;
          tx_wait  <= '0;
          wr_idx_o <= wr_idx_o + 14'd1;
        end
      end
    end
  end

  // -------------------------------------------------------- the sequencer --
  typedef enum logic [4:0] {
    Q_UP, Q_CMD0, Q_CMD8, Q_CMD55, Q_ACMD41, Q_CMD2, Q_CMD3, Q_CMD7, Q_CMD55B, Q_ACMD6, Q_CMD16,
    Q_IDLE, Q_RD, Q_WR, Q_WR_DATA, Q_XFER, Q_DROP, Q_CMD12, Q_STOPPED, Q_DONE, Q_FAIL
  } qstate_t;
  typedef enum logic [1:0] {P_GO, P_RUN, P_END, P_PAUSE} phase_t;

  qstate_t     qs;
  phase_t      ph;                         // of the command in this state
  logic [15:0] pause;                      // SD clocks before the next state
  logic        responded, resp_ok;
  logic [31:0] resp;                       // a short response's 32 bits
  logic        v2, ccs, op_err, is_wr, multi;
  logic [31:0] busy_cnt;                   // SD clocks waited for the card after CMD12
  logic [4:0]  free_cnt;                   // ... of them the last with DAT0 high
  logic [15:0] rca;
  logic [11:0] tries;
  logic [3:0]  restarts;
  logic [31:0] addr;

  // the command of each state
  logic [5:0]  idx;
  logic [31:0] arg;
  logic [2:0]  setting;
  always_comb begin
    idx = 6'd0; arg = 32'd0; setting = 3'b001;
    case (qs)
      Q_CMD0:   begin idx = 6'd0;  setting = 3'b000; end
      Q_CMD8:   begin idx = 6'd8;  arg = 32'h0000_01AA; end
      Q_CMD55:  begin idx = 6'd55; end
      Q_ACMD41: begin idx = 6'd41; arg = {1'b0, v2, 6'd0, 24'hFF8000}; end
      Q_CMD2:   begin idx = 6'd2;  setting = 3'b011; end
      Q_CMD3:   begin idx = 6'd3; end
      Q_CMD7:   begin idx = 6'd7;  arg = {rca, 16'd0}; end
      Q_CMD55B: begin idx = 6'd55; arg = {rca, 16'd0}; end
      Q_ACMD6:  begin idx = 6'd6;  arg = 32'd2; end
      Q_CMD16:  begin idx = 6'd16; arg = 32'd512; end
      Q_RD:     begin idx = multi ? 6'd18 : 6'd17; arg = addr; setting = 3'b101; end
      Q_WR:     begin idx = multi ? 6'd25 : 6'd24; arg = addr; end
      Q_CMD12:  begin idx = 6'd12; end
      default:  ;
    endcase
  end
  assign c_cmd     = {idx, arg};
  assign c_setting = setting;

  // a response is good when it came and its CRC is right (R3, the OCR, has
  // none; R2's is the CID's own and the CID is not used)
  logic good;
  assign good = responded && (resp_ok || qs == Q_ACMD41 || qs == Q_CMD2);

  task automatic next(input qstate_t s, input logic [15:0] gap);
    qs <= s; pause <= gap; ph <= gap == 16'd0 ? P_GO : P_PAUSE;
  endtask

  always_ff @(posedge clk) begin
    done_o <= 1'b0; tx_clr <= 1'b0;
    if (rst) begin
      qs <= Q_UP; ph <= P_PAUSE; pause <= 16'd200;     // (the command engine's 74 clocks first)
      c_start <= 1'b0; d_start <= 2'b00; bus4 <= 1'b0; fast <= 1'b0;
      ready_o <= 1'b0; fail_o <= 1'b0; err_o <= 1'b0; op_err <= 1'b0;
      responded <= 1'b0; resp_ok <= 1'b0; resp <= '0; v2 <= 1'b0; ccs <= 1'b0; rca <= '0;
      tries <= '0; restarts <= '0; addr <= '0; is_wr <= 1'b0; multi <= 1'b0; count <= 6'd1;
      busy_cnt <= '0; free_cnt <= '0;
    end else begin
      case (ph)
        // a pause, counted in SD clocks
        P_PAUSE: if (ce) begin
          pause <= pause - 16'd1;
          if (pause == 16'd1) ph <= P_GO;
        end

        // the state's command out; its response in
        P_GO: begin
          case (qs)
            Q_UP:   next(Q_CMD0, 16'd0);
            Q_IDLE: begin
              ready_o <= 1'b1;                         // (from here on a start is taken)
              if (start_i) begin
              addr <= ccs ? lba_i : {lba_i[22:0], 9'd0};
              op_err <= 1'b0; tx_clr <= 1'b1; is_wr <= we_i;
              count <= count_i == 6'd0 ? 6'd1 : count_i; multi <= count_i > 6'd1;
              if (we_i) next(Q_WR, 16'd8);             // (the first word is fetched meanwhile)
              else begin d_start <= 2'b10; next(Q_RD, 16'd4); end
              end
            end
            Q_WR_DATA: begin d_start <= 2'b01; qs <= Q_XFER; end
            // the block: until the data engine is done (and, for a read, its last bytes are out)
            Q_XFER: if (d_finish && rx_n == '0) begin
              // (the engine's CRC flag is a read's; a write that failed or timed
              // out leaves its wait count at or beyond the time-out)
              if ((!is_wr && !d_crc_ok) || d_wait >= DATA_TMO) op_err <= 1'b1;
              qs <= Q_DROP;
            end
            // the data engine back to idle; a run of blocks, or a failed transfer,
            // is followed by CMD12
            Q_DROP: begin
              d_start <= d_finish || !d_busy ? 2'b00 : 2'b11;
              if (ce && !d_busy && !d_finish && d_start == 2'b00)
                next(op_err || multi ? Q_CMD12 : Q_DONE, multi && !is_wr ? 16'd2 : 16'd16);
            end
            // after CMD12: until DAT0 has been high for 16 clocks together
            Q_STOPPED: if (ce) begin
              busy_cnt <= busy_cnt + 32'd1;
              free_cnt <= d_card_busy ? '0 : free_cnt + 5'd1;
              if (free_cnt == 5'd16) qs <= Q_DONE;
              else if (busy_cnt >= DATA_TMO) begin op_err <= 1'b1; qs <= Q_DONE; end
            end
            Q_DONE: begin done_o <= 1'b1; err_o <= op_err; qs <= Q_IDLE; end
            Q_FAIL: fail_o <= 1'b1;
            default: begin c_start <= 1'b1; ph <= P_RUN; end
          endcase
        end

        P_RUN: if (c_finish) begin
          c_start   <= 1'b0;
          responded <= c_wait < CMD_TMO;
          resp_ok   <= c_crc_ok;
          resp      <= c_resp[38:7];
          ph        <= P_END;
        end

        // the engine idle again; then what the response means
        default: if (!c_finish) begin
          case (qs)
            Q_CMD0:   next(Q_CMD8, 16'd16);
            Q_CMD8:   begin v2 <= good && resp[11:0] == 12'h1AA; next(Q_CMD55, 16'd16); end
            Q_CMD55:  begin
              // no card answers neither CMD8 nor CMD55: start over a few times
              if (good) next(Q_ACMD41, 16'd16);
              else if (restarts == 4'd15) next(Q_FAIL, 16'd0);
              else begin restarts <= restarts + 4'd1; next(Q_CMD0, 16'd400); end
            end
            Q_ACMD41: begin
              tries <= tries + 12'd1;
              if (good && resp[31]) begin ccs <= resp[30]; next(Q_CMD2, 16'd16); end
              else if (!good || &tries) next(Q_FAIL, 16'd0);
              else next(Q_CMD55, 16'd400);             // 1 ms, then ask again
            end
            Q_CMD2:   next(good ? Q_CMD3 : Q_FAIL, 16'd16);
            Q_CMD3:   begin rca <= resp[31:16]; next(good ? Q_CMD7 : Q_FAIL, 16'd16); end
            Q_CMD7:   next(good ? Q_CMD55B : Q_FAIL, 16'd64);   // (R1b: the card may be busy a while)
            Q_CMD55B: next(good ? Q_ACMD6 : Q_FAIL, 16'd16);
            Q_ACMD6:  begin bus4 <= good; next(good ? Q_CMD16 : Q_FAIL, 16'd16); end
            Q_CMD16: begin
              if (good) begin fast <= 1'b1; next(Q_IDLE, 16'd16); end
              else next(Q_FAIL, 16'd0);
            end
            // R1: bits 31:19 are errors (but 25, the card is locked)
            Q_RD: begin
              if (good && resp[31:26] == '0 && resp[24:19] == '0) next(Q_XFER, 16'd0);
              else begin op_err <= 1'b1; next(Q_DROP, 16'd0); end
            end
            Q_WR: begin
              if (good && resp[31:26] == '0 && resp[24:19] == '0) next(Q_WR_DATA, 16'd2);
              else begin op_err <= 1'b1; next(Q_DONE, 16'd16); end
            end
            Q_CMD12:  begin busy_cnt <= '0; free_cnt <= '0; next(Q_STOPPED, 16'd4); end
            default:  next(Q_FAIL, 16'd0);
          endcase
        end
      endcase
    end
  end

  /* verilator lint_off UNUSEDSIGNAL */
  wire unused_ok = ^{c_resp[133:39], c_resp[6:0], lba_i[31:23], resp[18:12]};
  /* verilator lint_on UNUSEDSIGNAL */

endmodule
