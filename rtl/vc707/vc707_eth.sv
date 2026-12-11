// SPDX-License-Identifier: GPL-2.0-or-later
//
// vc707_eth: Main's side of the LANCE's frame mailbox, in hardware.
//
// On a MiSTer the machine's Ethernet (rtl/sun4m/lance.sv with
// rtl/mister/eth_hps.sv inside) ends at a mailbox in the DDR3, protocol
// SSETH002, and Main (support/sun) moves the frames between it and a
// network interface of the ARM's Linux. This block does what Main does
// there, against the same words in memory, so the machine is unchanged:
// frames eth_hps posts go out as a byte stream to a MAC, frames from the
// MAC are posted for eth_hps. rtl/mister/eth_hps.sv describes the mailbox
// (its header says which words are whose); in short, in 64-bit words from
// ARM physical 0x1FF0_0000:
//
//   0 MAGIC "SSETH002"   1 GEN: a new value at each start of eth_hps
//   2 TX_WPTR (its)      3 TX_RPTR (ours): frames it posted / we took
//   4 RX_WPTR (ours)     5 RX_RPTR (its):  frames we posted / it took
//   0x200 + 0x100 s  TX slot s of 8:  a header word (11:0 the length), the frame
//   0xA00 + 0x100 s  RX slot s of 16: a header word (11:0 the length with
//                    the four FCS bytes, 21:16 the LADRF index of the
//                    destination address), the frame
//   frame byte i is byte i mod 8 of its word.
//
// The round, repeated: MAGIC must be there (eth_hps writes it last); a new
// GEN zeroes our two counts, as eth_hps has zeroed the words; one frame is
// taken from the TX ring if TX_WPTR is ahead of our count; one frame is
// posted from the MAC if there is one and the RX ring is not full
// (RX_RPTR is read each time). The machine's own filter (PADR, broadcast,
// LADRF, promiscuous) is eth_hps's: everything the MAC received is posted.
//
// The streams (the MAC side crosses clocks in rtl/vc707/pkt_fifo.sv):
//  - tx_*: a frame from the machine, a byte a cycle, tx_last_o with its
//    last, without a frame check sequence and not padded (the MAC does
//    both). A frame is only begun while tx_room_i says it will fit; with
//    link_i low the frame is taken from the ring and dropped, as on a
//    cable that is not plugged in.
//  - rx_*: a frame from the MAC, with its four FCS bytes, as the mailbox
//    wants it; taken with rx_ready_o. Frames longer than a slot are cut
//    (eth_hps drops anything over 1522 bytes anyway).
//
// The LADRF index is what the LANCE computes (rtl/sun4m/wish7990_le_filt):
// the Ethernet CRC-32 over the six destination bytes, least significant
// bit first, and of its running remainder bits 31:26.
//
// The Avalon master: single 64-bit beats, one access at a time, beside
// the machine's own on a ddram_arb.

module vc707_eth (
  input  logic        clk,
  input  logic        rst,

  input  logic        link_i,             // the PHY has a link

  output logic        tx_valid_o,
  output logic [7:0]  tx_data_o,
  output logic        tx_last_o,
  input  logic        tx_room_i,

  input  logic        rx_valid_i,
  input  logic [7:0]  rx_data_i,
  input  logic        rx_last_i,
  output logic        rx_ready_o,

  output logic        tx_frame_o,         // a frame went out / was posted (a cycle each, for an LED)
  output logic        rx_frame_o,

  input  logic        avl_waitrequest,
  output logic [28:0] avl_address,
  output logic        avl_read,
  output logic        avl_write,
  output logic [63:0] avl_writedata,
  output logic [7:0]  avl_byteenable,
  output logic [7:0]  avl_burstcount,
  input  logic [63:0] avl_readdata,
  input  logic        avl_readdatavalid
);

  localparam logic [28:0] BASE    = 29'(32'h1FF0_0000 / 8);
  localparam logic [28:0] W_MAGIC = 29'd0, W_GEN = 29'd1, W_TXW = 29'd2, W_TXR = 29'd3,
                          W_RXW = 29'd4, W_RXR = 29'd5;
  localparam logic [28:0] W_TX    = 29'h200, W_RX = 29'hA00;
  localparam logic [63:0] MAGIC   = 64'h5353_4554_4830_3032;   // "SSETH002"
  localparam int          RX_RING = 16;
  localparam int          MAXLEN  = 2048 - 8;

  typedef enum logic [3:0] {
    E_WAIT, E_MAGIC, E_GEN, E_TXW, E_TXHDR, E_TXWORD, E_TXBYTES, E_TXR,
    E_RXR, E_RXBYTES, E_RXHDR, E_RXW
  } state_t;

  state_t      st;
  logic        acc_rd, acc_wr, acc_wait;
  logic [28:0] acc_a;
  logic [63:0] acc_d;
  logic [7:0]  pause;
  logic [31:0] gen_seen;
  logic        gen_ok;
  logic [31:0] tx_rptr, rx_wptr;
  logic [11:0] len, cnt;                  // the frame's bytes, and how many are done
  logic [63:0] w;                         // the word being sent or filled
  logic [3:0]  nb;                        // its bytes left to send
  logic        send;                      // this TX frame goes to the MAC
  logic [31:0] crc;                       // over the destination address
  logic [5:0]  hash;
  logic        rx_end;                    // the frame's last byte has been taken

  assign avl_address    = acc_a;
  assign avl_read       = acc_rd;
  assign avl_write      = acc_wr;
  assign avl_writedata  = acc_d;
  assign avl_byteenable = 8'hFF;
  assign avl_burstcount = 8'd1;

  logic [28:0] tx_slot, rx_slot;
  assign tx_slot = BASE + W_TX + {18'd0, tx_rptr[2:0], 8'd0};
  assign rx_slot = BASE + W_RX + {17'd0, rx_wptr[3:0], 8'd0};

  function automatic logic [31:0] crc_byte(input logic [31:0] c, input logic [7:0] d);
    logic [31:0] r;
    r = c;
    for (int i = 0; i < 8; i++) r = {1'b0, r[31:1]} ^ ((r[0] ^ d[i]) ? 32'hEDB8_8320 : 32'h0);
    return r;
  endfunction

  // no access in flight, and a read's data (avl_readdata) here if one was
  logic go;
  assign go = !acc_rd && !acc_wr && (!acc_wait || avl_readdatavalid);

  // a byte is taken from the MAC's stream while a word is being filled
  assign rx_ready_o = st == E_RXBYTES && go && !rx_end;

  task automatic rd(input logic [28:0] a);
    acc_rd <= 1'b1; acc_wait <= 1'b1; acc_a <= a;
  endtask
  task automatic wr(input logic [28:0] a, input logic [63:0] d);
    acc_wr <= 1'b1; acc_a <= a; acc_d <= d;
  endtask

  always_ff @(posedge clk) begin
    tx_valid_o <= 1'b0; tx_last_o <= 1'b0; tx_frame_o <= 1'b0; rx_frame_o <= 1'b0;
    if ((acc_rd || acc_wr) && !avl_waitrequest) begin acc_rd <= 1'b0; acc_wr <= 1'b0; end
    if (acc_wait && avl_readdatavalid) acc_wait <= 1'b0;

    if (rst) begin
      st <= E_WAIT; acc_rd <= 1'b0; acc_wr <= 1'b0; acc_wait <= 1'b0; acc_a <= '0; acc_d <= '0;
      pause <= '0; gen_seen <= '0; gen_ok <= 1'b0; tx_rptr <= '0; rx_wptr <= '0;
      len <= '0; cnt <= '0; w <= '0; nb <= '0; send <= 1'b0; crc <= '1; hash <= '0; rx_end <= 1'b0;
      tx_data_o <= '0;
    end else if (go) begin
      case (st)
        // a pause between rounds, then the magic
        E_WAIT: begin
          pause <= pause + 8'd1;
          if (&pause) begin rd(BASE + W_MAGIC); st <= E_MAGIC; end
        end
        E_MAGIC: begin
          if (avl_readdata == MAGIC) begin rd(BASE + W_GEN); st <= E_GEN; end
          else begin gen_ok <= 1'b0; st <= E_WAIT; end
        end
        // a new generation: eth_hps has started again and zeroed the counts
        E_GEN: begin
          if (!gen_ok || avl_readdata[31:0] != gen_seen) begin
            gen_seen <= avl_readdata[31:0]; gen_ok <= 1'b1;
            tx_rptr <= '0; rx_wptr <= '0;
          end
          rd(BASE + W_TXW); st <= E_TXW;
        end

        // ---- a frame from the machine
        E_TXW: begin
          if (avl_readdata[31:0] != tx_rptr && (tx_room_i || !link_i)) begin
            rd(tx_slot); st <= E_TXHDR;
          end else if (rx_valid_i) begin
            rd(BASE + W_RXR); st <= E_RXR;
          end else st <= E_WAIT;
        end
        E_TXHDR: begin
          len  <= avl_readdata[11:0];
          cnt  <= '0;
          send <= link_i && avl_readdata[11:0] >= 12'd14 && avl_readdata[11:0] <= 12'(MAXLEN);
          if (avl_readdata[11:0] >= 12'd14 && avl_readdata[11:0] <= 12'(MAXLEN)) begin
            rd(tx_slot + 29'd1); st <= E_TXWORD;
          end else begin
            wr(BASE + W_TXR, {32'd0, tx_rptr + 32'd1}); tx_rptr <= tx_rptr + 32'd1; st <= E_TXR;
          end
        end
        E_TXWORD: begin
          w  <= avl_readdata;
          nb <= (len - cnt) > 12'd8 ? 4'd8 : 4'(len - cnt);
          st <= E_TXBYTES;
        end
        // the word's bytes, one a cycle; the next word is asked for with
        // the last of them
        E_TXBYTES: begin
          tx_valid_o <= send;
          tx_data_o  <= w[7:0];
          tx_last_o  <= send && cnt + 12'd1 == len;
          w   <= {8'h00, w[63:8]};
          nb  <= nb - 4'd1;
          cnt <= cnt + 12'd1;
          if (cnt + 12'd1 == len) begin
            tx_frame_o <= send;
            wr(BASE + W_TXR, {32'd0, tx_rptr + 32'd1}); tx_rptr <= tx_rptr + 32'd1; st <= E_TXR;
          end else if (nb == 4'd1) begin
            rd(tx_slot + 29'd1 + 29'(cnt[11:3]) + 29'd1); st <= E_TXWORD;
          end
        end
        E_TXR: begin
          if (rx_valid_i) begin rd(BASE + W_RXR); st <= E_RXR; end
          else st <= E_WAIT;
        end

        // ---- a frame from the MAC, if the ring has a slot
        E_RXR: begin
          if (rx_wptr - avl_readdata[31:0] < 32'(RX_RING)) begin
            cnt <= '0; w <= '0; crc <= '1; rx_end <= 1'b0; st <= E_RXBYTES;
          end else st <= E_WAIT;
        end
        // bytes into the word; a full word, or the last one, is written
        E_RXBYTES: begin
          if (rx_end) begin
            st <= E_RXHDR;
            wr(rx_slot, {42'd0, hash, 4'd0, cnt > 12'(MAXLEN) ? 12'(MAXLEN) : cnt});
          end else if (rx_valid_i) begin
            w[{cnt[2:0], 3'b000} +: 8] <= rx_data_i;
            cnt <= cnt + 12'd1;
            if (cnt < 12'd6) begin
              crc <= crc_byte(crc, rx_data_i);
              if (cnt == 12'd5) hash <= 6'(crc_byte(crc, rx_data_i) >> 26);
            end
            if (rx_last_i) rx_end <= 1'b1;
            if ((cnt[2:0] == 3'd7 || rx_last_i) && cnt < 12'(MAXLEN)) begin
              logic [63:0] wv;
              wv = cnt[2:0] == 3'd0 ? '0 : w;         // (a word's first byte: nothing of the last word)
              wv[{cnt[2:0], 3'b000} +: 8] = rx_data_i;
              wr(rx_slot + 29'd1 + 29'(cnt[11:3]), wv);
            end
            if (cnt[2:0] == 3'd7) w <= '0;
          end
        end
        E_RXHDR: begin
          wr(BASE + W_RXW, {32'd0, rx_wptr + 32'd1}); rx_wptr <= rx_wptr + 32'd1;
          rx_frame_o <= 1'b1;
          st <= E_RXW;
        end
        E_RXW: st <= E_WAIT;

        default: st <= E_WAIT;
      endcase
    end
  end

endmodule
