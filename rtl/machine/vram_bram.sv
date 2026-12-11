// SPDX-License-Identifier: GPL-2.0-or-later
//
// vram_bram: the TCX's frame buffer in block RAM, for boards without the
// MiSTer SDRAM module (ss20_machine's VRAM_BRAM = 1; the VC707). It takes
// the place of vram_sdram + sdram64 and has the same two Avalon-MM slave
// ports, so the TCX does not know the difference:
//
// - s_*: tcx_scan's scan-out, read bursts from a word address; the beats
//   come back one a cycle from the cycle after the command. One burst at a
//   time: waitrequest is high while one runs.
// - v_*: the TCX's VRAM master, one doubleword at a time: a read, answered
//   the next cycle, or a write with byte enables, done as it is taken.
//   Never held off.
//
// The two ports are the two ports of the RAM, so neither waits for the
// other. 1 MB: 2**17 doublewords, eight byte lanes of ram_tdp8 (the form
// both Quartus and Vivado infer as block RAM). Addresses are the masters'
// DDR word addresses (ss20_ddr_pkg::ddr_word of VRAM_BASE + offset): bits
// 16:0 are the doubleword within the VRAM, as in vram_sdram.

module vram_bram (
  input  logic        clk,
  input  logic        rst,
  // the scan-out master
  input  logic [28:0] s_address,
  input  logic [7:0]  s_burstcount,
  input  logic        s_read,
  output logic        s_waitrequest,
  output logic [63:0] s_readdata,
  output logic        s_readdatavalid,
  // the VRAM master (burst count 1)
  input  logic [28:0] v_address,
  input  logic        v_read,
  input  logic        v_write,
  input  logic [63:0] v_writedata,
  input  logic [7:0]  v_byteenable,
  output logic        v_waitrequest,
  output logic [63:0] v_readdata,
  output logic        v_readdatavalid
);

  // the scan-out's burst
  logic        s_busy;
  logic [16:0] s_ptr;
  logic [7:0]  s_left;                    // beats still to ask for, this one included
  logic        s_take;
  assign s_take        = s_read && !s_busy && !rst;
  assign s_waitrequest = !s_take;

  always_ff @(posedge clk) begin
    if (rst) begin
      s_busy <= 1'b0; s_ptr <= '0; s_left <= '0; s_readdatavalid <= 1'b0;
    end else begin
      s_readdatavalid <= s_busy;          // the RAM answers the cycle after the address
      if (s_take) begin
        s_busy <= s_burstcount != 8'd0;
        s_ptr  <= s_address[16:0];
        s_left <= s_burstcount;
      end else if (s_busy) begin
        s_ptr  <= s_ptr + 17'd1;
        s_left <= s_left - 8'd1;
        if (s_left == 8'd1) s_busy <= 1'b0;
      end
    end
  end

  // the VRAM master: every command is taken at once
  logic v_we;
  assign v_waitrequest = rst;
  assign v_we          = v_write && !rst;
  always_ff @(posedge clk) v_readdatavalid <= v_read && !v_write && !rst;

  genvar i;
  generate
    for (i = 0; i < 8; i++) begin : g_lane
      /* verilator lint_off PINCONNECTEMPTY */
      ram_tdp8 #(.AW(17)) u (
        .clk,
        .a_addr(s_ptr), .a_we(1'b0), .a_wdata(8'd0), .a_rdata(s_readdata[8*i +: 8]),
        .b_addr(v_address[16:0]), .b_we(v_we & v_byteenable[i]), .b_wdata(v_writedata[8*i +: 8]),
        .b_rdata(v_readdata[8*i +: 8]));
      /* verilator lint_on PINCONNECTEMPTY */
    end
  endgenerate

  /* verilator lint_off UNUSEDSIGNAL */
  wire unused_addr = ^{s_address[28:17], v_address[28:17]};
  /* verilator lint_on UNUSEDSIGNAL */

endmodule
