// SPDX-License-Identifier: GPL-2.0-or-later
//
// mig_avl_bridge: the machine's DDR3 port (the Avalon-MM master that
// rtl/mister/ddram_arb.sv drives on a MiSTer) onto the native user
// interface of a Xilinx 7-series MIG, across the clock boundary between
// the machine's clock and the MIG's ui_clk.
//
// The Avalon side is what the MiSTer framework's DDR3 port gives a core:
// 64-bit words, a 29-bit word address, byte enables, bursts (the address
// and count with the first beat), pipelined reads answered in order with
// readdatavalid.
//
// The MIG side is the UI of a 64-bit DDR3 SODIMM in 4:1 mode (the VC707's
// 1 GB module): one command moves 512 bits, the eight 64-bit words of a
// 64-byte block, and app_addr counts 64-bit words with its low three bits
// zero. Word k of a block is app_*_data[64k +: 64]; byte b of a word is
// its bits 8b +: 8 on both sides, so Avalon byte enable b is the inverse
// of mask bit 8k + b.
//
//  - a write beat is one MIG write of its block with every other byte
//    masked;
//  - a read of n words within one block is one MIG read, and the words
//    wanted are picked out of the 512 bits on the way back: a cache line
//    (four words, 32-byte aligned) always lies within a block. A burst
//    that crosses blocks is split at the block boundaries.
//
// Addresses: the machine uses the MiSTer's FPGA window, Avalon words
// 0x0400_0000-0x07FF_FFFF (512 MB, rtl/pkg/ss20_ddr_pkg.sv), which is the
// low half of the module here; words below the window (on a MiSTer the
// Ethernet mailbox in the ARM's memory, unused on this board) fall into
// the high half. Bits 28:27 are ignored.
//
// Clock crossing: commands go through one async_fifo, read blocks come
// back through another. The Avalon side counts the reads it has sent and
// not yet delivered and never has more outstanding than the return FIFO
// holds, so the MIG's read data, which cannot be held off, always has
// room. waitrequest is high until the MIG has calibrated.
//
// Resets: rst (clk) and ui_rst (ui_clk) must both come from the MIG's
// ui_clk_sync_rst, so that both ends of the FIFOs start together. The
// machine's own reset does not reach this block: reads in flight complete,
// as on the MiSTer.

module mig_avl_bridge #(
  parameter int RAW = 4                    // 2**RAW reads may be outstanding
)(
  // the machine's side
  input  logic         clk,
  input  logic         rst,
  output logic         avl_waitrequest,
  input  logic [7:0]   avl_burstcount,
  input  logic [28:0]  avl_address,
  input  logic         avl_read,
  input  logic         avl_write,
  input  logic [63:0]  avl_writedata,
  input  logic [7:0]   avl_byteenable,
  output logic [63:0]  avl_readdata,
  output logic         avl_readdatavalid,
  output logic         ready_o,            // the MIG has calibrated (clk domain)

  // the MIG's user interface
  input  logic         ui_clk,
  input  logic         ui_rst,
  input  logic         init_calib_complete,
  output logic [27:0]  app_addr,
  output logic [2:0]   app_cmd,
  output logic         app_en,
  input  logic         app_rdy,
  output logic [511:0] app_wdf_data,
  output logic [63:0]  app_wdf_mask,
  output logic         app_wdf_wren,
  output logic         app_wdf_end,
  input  logic         app_wdf_rdy,
  input  logic [511:0] app_rd_data,
  input  logic         app_rd_data_valid
);

  // a command: one word written, or one block read
  typedef struct packed {
    logic        rd;
    logic [26:0] addr;                     // the 64-bit word within the module
    logic [7:0]  be;
    logic [63:0] data;
  } cmd_t;

  // ====================================================== the Avalon side ==
  (* ASYNC_REG = "TRUE" *) logic [1:0] calib_s;
  always_ff @(posedge clk) begin
    if (rst) calib_s <= '0;
    else     calib_s <= {calib_s[0], init_calib_complete};
  end
  assign ready_o = calib_s[1];

  // the word of the module an Avalon address means
  /* verilator lint_off UNUSEDSIGNAL */   // (a[28:27])
  function automatic logic [26:0] mapw(input logic [28:0] a);
    return {~a[26], a[25:0]};
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  cmd_t        c_in;
  logic        c_push, c_full;

  // a write burst in progress: the beats after the first
  logic [7:0]  wr_left;
  logic [26:0] wr_next;
  // the rest of a read burst that crosses a block boundary
  logic        rd_more;
  logic [26:0] rd_addr;
  logic [7:0]  rd_left;

  // reads sent and not yet delivered, and what each wants of its block
  logic [RAW:0]   rd_out;
  logic           rd_credit;
  logic [6:0]     meta [2**RAW];           // {first word, words}
  logic [RAW-1:0] meta_w, meta_r;
  assign rd_credit = !rd_out[RAW];

  // this cycle's read piece: from the bus, or the rest of a burst
  logic [26:0] p_addr;
  logic [7:0]  p_left;
  logic [3:0]  p_n;
  logic        p_fits;
  assign p_addr = rd_more ? rd_addr : mapw(avl_address);
  assign p_left = rd_more ? rd_left : avl_burstcount;
  assign p_fits = p_left <= 8'(4'd8 - {1'b0, p_addr[2:0]});
  assign p_n    = p_fits ? p_left[3:0] : 4'd8 - {1'b0, p_addr[2:0]};

  logic w_go, r_go;
  assign w_go = ready_o && !rd_more && avl_write && !c_full;
  assign r_go = ready_o && !c_full && rd_credit && wr_left == 8'd0 &&
                (rd_more || (avl_read && !avl_write));
  assign avl_waitrequest = !(w_go || (r_go && !rd_more));

  always_comb begin
    c_in      = '0;
    c_push    = w_go || r_go;
    c_in.rd   = !w_go;
    c_in.addr = w_go ? (wr_left != 8'd0 ? wr_next : mapw(avl_address)) : p_addr;
    c_in.be   = avl_byteenable;
    c_in.data = avl_writedata;
  end

  logic r_done;                             // the last word of a read goes out
  always_ff @(posedge clk) begin
    if (rst) begin
      wr_left <= '0; wr_next <= '0;
      rd_more <= 1'b0; rd_addr <= '0; rd_left <= '0;
      rd_out <= '0; meta_w <= '0;
    end else begin
      if (w_go) begin
        if (wr_left == 8'd0) begin
          wr_left <= avl_burstcount == 8'd0 ? 8'd0 : avl_burstcount - 8'd1;
          wr_next <= mapw(avl_address) + 27'd1;
        end else begin
          wr_left <= wr_left - 8'd1;
          wr_next <= wr_next + 27'd1;
        end
      end
      if (r_go) begin
        meta[meta_w] <= {p_addr[2:0], p_n};
        meta_w  <= meta_w + 1'b1;
        rd_more <= !p_fits;
        rd_addr <= p_addr + 27'(p_n);
        rd_left <= p_left - 8'(p_n);
      end
      rd_out <= rd_out + (RAW+1)'(r_go) - (RAW+1)'(r_done);
    end
  end

  // the blocks coming back, their words in turn
  logic [511:0] r_blk;
  logic         r_empty;
  logic [3:0]   r_beat;
  logic [2:0]   m_off;
  logic [3:0]   m_n;
  assign {m_off, m_n} = meta[meta_r];
  assign r_done = !r_empty && r_beat + 4'd1 == m_n;
  assign avl_readdatavalid = !r_empty;
  assign avl_readdata      = r_blk[{3'(m_off + r_beat[2:0]), 6'd0} +: 64];

  always_ff @(posedge clk) begin
    if (rst) begin
      r_beat <= '0; meta_r <= '0;
    end else if (!r_empty) begin
      if (r_done) begin r_beat <= '0; meta_r <= meta_r + 1'b1; end
      else r_beat <= r_beat + 4'd1;
    end
  end

  // ========================================================= the MIG side ==
  cmd_t  c_out, q;
  logic  c_empty, c_pop;
  logic  q_v, q_take;
  logic [63:0] q_mask;

  async_fifo #(.DW($bits(cmd_t)), .AW(4)) u_cmd (
    .wclk(clk), .wrst(rst), .wen_i(c_push), .wdata_i(c_in), .wfull_o(c_full),
    .rclk(ui_clk), .rrst(ui_rst), .ren_i(c_pop), .rdata_o(c_out), .rempty_o(c_empty));

  // the command at the MIG's port, in flip-flops
  assign q_take = q_v && app_rdy && (q.rd || app_wdf_rdy);
  assign c_pop  = !c_empty && (!q_v || q_take);

  always_ff @(posedge ui_clk) begin
    if (ui_rst) begin
      q_v <= 1'b0; q <= '0; q_mask <= '1;
    end else begin
      if (c_pop) begin
        q_v    <= 1'b1;
        q      <= c_out;
        q_mask <= ~(64'(c_out.be) << {c_out.addr[2:0], 3'd0});
      end else if (q_take) begin
        q_v <= 1'b0;
      end
    end
  end

  // a write's command and data are taken in the same cycle
  assign app_addr     = {1'b0, q.addr[26:3], 3'b000};
  assign app_cmd      = q.rd ? 3'b001 : 3'b000;
  assign app_en       = q_v && (q.rd || app_wdf_rdy);
  assign app_wdf_wren = q_v && !q.rd && app_rdy;
  assign app_wdf_end  = app_wdf_wren;
  assign app_wdf_data = {8{q.data}};
  assign app_wdf_mask = q_mask;

  /* verilator lint_off PINCONNECTEMPTY */  // (never full: the Avalon side's count)
  async_fifo #(.DW(512), .AW(RAW)) u_rd (
    .wclk(ui_clk), .wrst(ui_rst), .wen_i(app_rd_data_valid), .wdata_i(app_rd_data), .wfull_o(),
    .rclk(clk), .rrst(rst), .ren_i(r_done), .rdata_o(r_blk), .rempty_o(r_empty));
  /* verilator lint_on PINCONNECTEMPTY */

  /* verilator lint_off UNUSEDSIGNAL */
  wire unused_ok = ^{avl_address[28:27], q.be};
  /* verilator lint_on UNUSEDSIGNAL */

endmodule
