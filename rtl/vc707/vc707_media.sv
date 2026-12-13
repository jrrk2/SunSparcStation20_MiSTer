// SPDX-License-Identifier: GPL-2.0-or-later
//
// vc707_media: the machine's four image slots served from the partitions
// of an SD card, in place of the MiSTer's hps_io and Main.
//
// The machine side is hps_io's block interface exactly as ss20_machine
// uses it (VDNUM = 4, WIDE, 512-byte blocks; sys/hps_io.sv is the
// reference): a slot is mounted with a pulse on img_mounted and its size
// in bytes on img_size; a slot's sd_rd or sd_wr with sd_lba and sd_blk_cnt
// (blocks - 1, up to 32) is answered with sd_ack high for the whole
// transfer while the 16-bit words go by, sd_buff_addr counting them: for a
// read each word on sd_buff_dout with sd_buff_wr, for a write each word
// taken from the slot's sd_buff_din. A word holds the image's even byte in
// [7:0] and the odd one in [15:8].
//
// The card carries a DOS (MBR) partition table; primary partition n + 1 is
// slot n, whatever its type byte says (0, the empty entry, excepted):
//
//   partition 1   slot 0   the disk at SCSI ID 3 (the boot disk)
//   partition 2   slot 1   the disk at SCSI ID 1
//   partition 3   slot 2   the CD-ROM at ID 6 (an ISO image)
//   partition 4   slot 3   the NVRAM image: its first 8192 bytes
//
// An image is put on the card with dd into its partition. A disk is as
// large as its partition; the NVRAM slot is mounted as 8192 bytes, the
// size nvram_sd asks for, if the partition has at least 16 blocks.
//
// After reset the card is brought up (sd_card), block 0 is read, and the
// partitions found are mounted, the NVRAM first: nvram_sd gives a mount
// three seconds from power-up. ready_o rises when that is done or when
// there is no usable card (fail, no 0x55AA signature): the top level holds
// the machine in reset until then, as Main does while it mounts.
//
// A block beyond the end of its partition reads as zeros and is not
// written: the CD's track table (scsi_targets reads it at LBA 0xC000_0000
// from Main's CD support) so reads as "one data track". A block the card
// fails on is tried three times, then reads as zeros or is dropped;
// error_o stays up from then on.
//
// At a 15 MHz card clock: in SD mode on four data lines (NATIVE = 1,
// sd_native over the engines in sdhost/), a request's blocks in one
// transfer (CMD18/CMD25) as far as they lie in the partition; or in SPI
// mode (NATIVE = 0, sd_card), a block at a time, about 1 MB/s. A transfer
// the card fails is repeated whole.

module vc707_media #(
  parameter int CLK_HZ   = 60_000_000,
  parameter int FAST_DIV = 2,
  parameter bit NATIVE   = 1'b1,           // 1: SD mode, four data lines (sd_native); 0: SPI (sd_card)
  parameter bit SIMU     = 1'b0
)(
  input  logic        clk,
  input  logic        rst,

  // the card's lines, each with its output enable (in SPI mode CMD is
  // MOSI, DAT0 is MISO and DAT3 is CS)
  output logic        sd_clk_o,
  output logic        sd_cmd_o,
  output logic        sd_cmd_oe_o,
  input  logic        sd_cmd_i,
  output logic [3:0]  sd_dat_o,
  output logic [3:0]  sd_dat_oe_o,
  input  logic [3:0]  sd_dat_i,

  output logic        ready_o,          // the slots are mounted, or there is nothing to mount
  output logic        card_o,           // a card came up
  output logic [3:0]  slots_o,          // the slots with a partition
  output logic        busy_o,           // a transfer is running
  output logic        error_o,          // a block failed three times

  // hps_io's block interface
  output logic [3:0]  img_mounted_o,
  output logic        img_readonly_o,
  output logic [63:0] img_size_o,
  input  logic [31:0] sd_lba_i [4],
  input  logic [5:0]  sd_blk_cnt_i [4],
  input  logic [3:0]  sd_rd_i,
  input  logic [3:0]  sd_wr_i,
  output logic [3:0]  sd_ack_o,
  output logic [12:0] sd_buff_addr_o,
  output logic [15:0] sd_buff_dout_o,
  input  logic [15:0] sd_buff_din_i [4],
  output logic        sd_buff_wr_o
);

  // ------------------------------------------------------------- the card --
  logic        c_ready, c_fail, c_start, c_we, c_done, c_err, c_rdv;
  logic [31:0] c_lba;
  logic [7:0]  c_rd, c_wd;
  logic [13:0] c_widx;
  logic [5:0]  c_count;

  generate if (NATIVE) begin : g_native
    logic dat_oe;
    sd_native #(.CLK_HZ(CLK_HZ), .FAST_DIV(FAST_DIV), .SIMU(SIMU)) u_card (
      .clk, .rst, .sd_clk_o, .sd_cmd_o, .sd_cmd_oe_o, .sd_cmd_i,
      .sd_dat_o, .sd_dat_oe_o(dat_oe), .sd_dat_i,
      .ready_o(c_ready), .fail_o(c_fail),
      .start_i(c_start), .we_i(c_we), .lba_i(c_lba), .count_i(c_count), .done_o(c_done), .err_o(c_err),
      .rd_data_o(c_rd), .rd_valid_o(c_rdv), .wr_idx_o(c_widx), .wr_data_i(c_wd));
    assign sd_dat_oe_o = {4{dat_oe}};
  end else begin : g_spi
    logic       cs_n;
    logic [8:0] widx;
    assign c_widx = {5'd0, widx};
    sd_card #(.CLK_HZ(CLK_HZ), .FAST_DIV(FAST_DIV), .SIMU(SIMU)) u_card (
      .clk, .rst, .sck_o(sd_clk_o), .mosi_o(sd_cmd_o), .cs_n_o(cs_n), .miso_i(sd_dat_i[0]),
      .ready_o(c_ready), .fail_o(c_fail),
      .start_i(c_start), .we_i(c_we), .lba_i(c_lba), .done_o(c_done), .err_o(c_err),
      .rd_data_o(c_rd), .rd_valid_o(c_rdv), .wr_idx_o(widx), .wr_data_i(c_wd));
    assign sd_cmd_oe_o = 1'b1;
    assign sd_dat_o    = {cs_n, 3'b111};
    assign sd_dat_oe_o = 4'b1000;
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_spi = ^{sd_cmd_i, sd_dat_i[3:1], c_count};
    /* verilator lint_on UNUSEDSIGNAL */
  end endgenerate

  // ------------------------------------------------------- the partitions --
  logic [31:0] p_start [4];
  logic [31:0] p_size [4];              // blocks
  logic [7:0]  p_type [4];
  logic [3:0]  p_ok;
  logic [1:0]  sig;                     // 0x55, 0xAA seen at 510, 511

  // ------------------------------------------------------------ the server --
  typedef enum logic [3:0] {
    M_INIT, M_MBR, M_MBRWAIT, M_MOUNT, M_IDLE, M_BLK, M_RD, M_ZERO, M_WR, M_WSKIP, M_NEXT, M_END
  } mstate_t;
  mstate_t     ms;
  logic [9:0]  bidx;                    // the byte / word within the block
  logic [1:0]  mslot;                   // the slot being mounted, in the order 3, 0, 1, 2
  logic [2:0]  mcnt;                    // slots still to mount
  logic [7:0]  tick;                    // a pulse's or a pause's length
  logic [1:0]  slot;
  logic        is_wr;
  logic [31:0] lba;
  logic [5:0]  blk, last;
  logic [1:0]  retry;
  logic        half;
  logic        zero;                    // this block failed: zeros instead
  logic [7:0]  lo;
  logic [2:0]  pace;

  // the block of the transfer in its partition, and on the card
  logic [32:0] rel;
  logic        in_range;
  assign rel      = {1'b0, lba} + 33'(blk);
  assign in_range = p_ok[slot] && rel < {1'b0, p_size[slot]};
  // the blocks of this transfer: to the end of the request or of the
  // partition (one at a time in SPI mode)
  logic [32:0] avail;
  logic [5:0]  left, run_now, run;
  assign avail   = {1'b0, p_size[slot]} - rel;
  assign left    = last - blk + 6'd1;
  assign run_now = !NATIVE ? 6'd1 : (avail < 33'(left) ? avail[5:0] : left);

  // the lowest slot asking
  logic [3:0] req;
  logic [1:0] pick;
  assign req = sd_rd_i | sd_wr_i;
  always_comb begin
    pick = 2'd0;
    for (int k = 3; k >= 0; k--) if (req[k]) pick = 2'(k);
  end

  // a write's bytes: the slot's word at the address, a cycle each way
  logic [15:0] din_q;
  always_ff @(posedge clk) din_q <= sd_buff_din_i[slot];
  assign c_wd = c_widx[0] ? din_q[15:8] : din_q[7:0];

  // the partition table as block 0 goes by: entry e at 446 + 16e, its type
  // at +4, first block at +8 and block count at +12, little-endian
  logic [5:0] pt_off;
  assign pt_off = 6'(bidx - 10'd446);
  always_ff @(posedge clk) begin
    if (rst) begin
      sig <= '0;
      for (int k = 0; k < 4; k++) begin p_start[k] <= '0; p_size[k] <= '0; p_type[k] <= '0; end
    end else if (ms == M_MBRWAIT && c_rdv) begin
      if (bidx >= 10'd446 && bidx < 10'd510) begin
        if (pt_off[3:0] == 4'd4) p_type[pt_off[5:4]] <= c_rd;
        // (entry and byte by comparison, each a write of fixed bits: the
        // open flow's mapper takes no other write of part of an element)
        for (int k = 0; k < 4; k++)
          for (int b = 0; b < 4; b++)
            if (pt_off[5:4] == 2'(k) && pt_off[1:0] == 2'(b)) begin
              if (pt_off[3:2] == 2'd2) p_start[k][8*b +: 8] <= c_rd;
              if (pt_off[3:2] == 2'd3) p_size[k][8*b +: 8]  <= c_rd;
            end
      end
      if (bidx == 10'd510) sig[0] <= c_rd == 8'h55;
      if (bidx == 10'd511) sig[1] <= c_rd == 8'hAA;
    end
  end

  always_ff @(posedge clk) begin
    c_start <= 1'b0; sd_buff_wr_o <= 1'b0;
    if (rst) begin
      ms <= M_INIT; ready_o <= 1'b0; card_o <= 1'b0; p_ok <= '0; error_o <= 1'b0;
      img_mounted_o <= '0; img_size_o <= '0; sd_ack_o <= '0;
      sd_buff_addr_o <= '0; sd_buff_dout_o <= '0;
      bidx <= '0; mslot <= 2'd3; mcnt <= '0; tick <= '0; slot <= '0; is_wr <= 1'b0; lba <= '0;
      blk <= '0; last <= '0; retry <= '0; half <= 1'b0; lo <= '0; pace <= '0; zero <= 1'b0;
      run <= 6'd1; c_count <= 6'd1;
      c_we <= 1'b0; c_lba <= '0;
    end else begin
      case (ms)
        M_INIT: begin
          if (c_fail) begin ms <= M_IDLE; ready_o <= 1'b1; end
          else if (c_ready) begin card_o <= 1'b1; ms <= M_MBR; retry <= '0; end
        end

        // block 0
        M_MBR: begin
          c_start <= 1'b1; c_we <= 1'b0; c_lba <= '0; c_count <= 6'd1; bidx <= '0;
          ms <= M_MBRWAIT;
        end
        M_MBRWAIT: begin
          if (c_rdv) bidx <= bidx + 10'd1;
          if (c_done) begin
            if (c_err && retry != 2'd2) begin retry <= retry + 2'd1; ms <= M_MBR; end
            else begin
              for (int k = 0; k < 4; k++)
                p_ok[k] <= !c_err && (&sig) && p_type[k] != 8'd0 &&
                           (k == 3 ? p_size[k] >= 32'd16 : p_size[k] != 32'd0);
              ms <= M_MOUNT; mslot <= 2'd3; mcnt <= 3'd4; tick <= '0;
            end
          end
        end

        // one slot at a time: the size, the pulse, a pause
        M_MOUNT: begin
          tick <= tick + 8'd1;
          img_size_o <= mslot == 2'd3 ? 64'd8192 : {23'd0, p_size[mslot], 9'd0};
          if (mcnt == 3'd0) begin
            ms <= M_IDLE; ready_o <= 1'b1;
          end else if (!p_ok[mslot]) begin
            mslot <= mslot + 2'd1; mcnt <= mcnt - 3'd1; tick <= '0;
          end else begin
            img_mounted_o[mslot] <= tick >= 8'd8 && tick < 8'd128;
            if (&tick) begin mslot <= mslot + 2'd1; mcnt <= mcnt - 3'd1; end
          end
        end

        M_IDLE: begin
          if (req != '0) begin
            slot  <= pick;
            is_wr <= sd_wr_i[pick];
            lba   <= sd_lba_i[pick];
            last  <= sd_blk_cnt_i[pick];
            blk   <= '0;
            sd_ack_o[pick] <= 1'b1;
            sd_buff_addr_o <= '0;
            ms <= M_BLK; retry <= '0; tick <= '0;
          end
        end

        // the next block of the transfer (a few cycles in: the slot's first
        // word has to be on sd_buff_din before a write starts)
        M_BLK: begin
          tick <= tick + 8'd1;
          sd_buff_addr_o <= {blk[4:0], 8'd0};
          bidx <= '0; half <= 1'b0; pace <= '0;
          if (tick == 8'd7) begin
            tick <= '0;
            run <= 6'd1;
            if (in_range && card_o && !zero) begin
              c_start <= 1'b1; c_we <= is_wr; c_lba <= p_start[slot] + rel[31:0];
              c_count <= run_now; run <= run_now;
              ms <= is_wr ? M_WR : M_RD;
            end else begin
              ms <= is_wr ? M_WSKIP : M_ZERO;
            end
          end
        end

        // a read: the card's bytes in pairs; the address moves on two
        // cycles after the word's strobe
        M_RD: begin
          if (c_rdv) begin
            half <= !half;
            if (!half) lo <= c_rd;
            else begin sd_buff_dout_o <= {c_rd, lo}; sd_buff_wr_o <= 1'b1; pace <= 3'd1; end
          end
          if (pace != 3'd0) pace <= pace + 3'd1;
          if (pace == 3'd3) begin sd_buff_addr_o <= sd_buff_addr_o + 13'd1; pace <= '0; end
          if (c_done) begin
            if (!c_err) begin blk <= blk + run - 6'd1; ms <= M_NEXT; end
            else if (retry != 2'd2) begin retry <= retry + 2'd1; ms <= M_BLK; end
            else begin error_o <= 1'b1; zero <= 1'b1; ms <= M_BLK; end   // (zeros, block by block)
          end
        end

        // 256 zero words
        M_ZERO: begin
          pace <= pace + 3'd1;
          if (pace == 3'd0) begin sd_buff_dout_o <= '0; sd_buff_wr_o <= 1'b1; end
          if (pace == 3'd3) begin
            sd_buff_addr_o <= sd_buff_addr_o + 13'd1;
            bidx <= bidx + 10'd1;
            if (bidx == 10'd255) ms <= M_NEXT;
          end
        end

        // a write: the card takes the bytes as it goes (c_widx)
        M_WR: begin
          sd_buff_addr_o <= {blk[4:0], 8'd0} + c_widx[13:1];
          if (c_done) begin
            if (!c_err) begin blk <= blk + run - 6'd1; ms <= M_NEXT; end
            else if (retry != 2'd2) begin retry <= retry + 2'd1; ms <= M_BLK; end
            else begin error_o <= 1'b1; blk <= blk + run - 6'd1; ms <= M_NEXT; end
          end
        end
        M_WSKIP: ms <= M_NEXT;

        M_NEXT: begin
          retry <= '0; zero <= 1'b0;
          if (blk == last) begin ms <= M_END; tick <= '0; end
          else begin blk <= blk + 6'd1; ms <= M_BLK; end
        end

        // the ack down, and a pause before the next request is looked at
        M_END: begin
          sd_ack_o <= '0;
          tick <= tick + 8'd1;
          if (tick == 8'd15) ms <= M_IDLE;
        end

        default: ms <= M_IDLE;
      endcase
    end
  end

  assign img_readonly_o = 1'b0;
  assign slots_o        = p_ok;
  assign busy_o         = ms != M_IDLE && ready_o;

endmodule
