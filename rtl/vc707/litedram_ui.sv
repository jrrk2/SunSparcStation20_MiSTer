// SPDX-License-Identifier: GPL-2.0-or-later
//
// litedram_ui: the user interface mig_avl_bridge speaks (a MIG's: app_en
// with app_rdy, app_wdf_wren with app_wdf_rdy, 512 bits a command) on the
// native user port of a LiteDRAM core (three streams, each with valid and
// ready: commands, write data, read data). With it the same bridge serves
// either controller: the Vivado build has the MIG, the open flow (which
// has no place for a vendor's encrypted or generated IP) has LiteDRAM.
//
// The bridge holds a command, with its data if it is a write, until app_rdy
// in a cycle with app_en. Here the command and the write data go to their
// two streams as each is taken, and app_rdy comes in the cycle that the
// last of them goes: a write's data is taken by LiteDRAM when it comes to
// carry the write out, after the command, so the next command waits for
// it and write data never runs ahead of the command it belongs to.
//
// app_wdf_rdy is always high (the data waits here, with its command), and
// app_wdf_wren is not looked at: a write command has its data with it.
// The address is the block's: app_addr counts 64-bit words with its low
// three bits zero, the native port counts 512-bit blocks. A write's mask
// bit is the inverse of the native port's write enable for the byte. Read
// data cannot be held off by the bridge, and is not by this.

module litedram_ui (
  input  logic         clk,                // the core's user_clk
  input  logic         rst,                // its user_rst

  // the bridge's side (a MIG's user interface)
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic [27:0]  app_addr,           // (a block's: bits 26:3)
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic [2:0]   app_cmd,            // 0 write, 1 read
  input  logic         app_en,
  output logic         app_rdy,
  input  logic [511:0] app_wdf_data,
  input  logic [63:0]  app_wdf_mask,
  output logic         app_wdf_rdy,
  output logic [511:0] app_rd_data,
  output logic         app_rd_data_valid,

  // the core's native user port
  output logic [23:0]  cmd_addr,
  output logic         cmd_we,
  output logic         cmd_valid,
  input  logic         cmd_ready,
  output logic [511:0] wdata_data,
  output logic [63:0]  wdata_we,
  output logic         wdata_valid,
  input  logic         wdata_ready,
  input  logic [511:0] rdata_data,
  input  logic         rdata_valid,
  output logic         rdata_ready
);

  logic wr;
  assign wr = app_cmd == 3'b000;

  logic c_done, w_done;                    // this command's parts already taken
  logic c_fin, w_fin;

  assign cmd_valid   = app_en && !c_done;
  assign cmd_we      = wr;
  assign cmd_addr    = app_addr[26:3];
  assign wdata_valid = app_en && wr && !w_done;
  assign wdata_data  = app_wdf_data;
  assign wdata_we    = ~app_wdf_mask;

  assign c_fin = c_done || cmd_ready;
  assign w_fin = !wr || w_done || wdata_ready;

  assign app_rdy     = c_fin && w_fin;
  assign app_wdf_rdy = 1'b1;

  always_ff @(posedge clk) begin
    if (rst || !app_en || app_rdy) begin
      c_done <= 1'b0;
      w_done <= 1'b0;
    end else begin
      if (cmd_ready)         c_done <= 1'b1;
      if (wr && wdata_ready) w_done <= 1'b1;
    end
  end

  assign rdata_ready       = 1'b1;
  assign app_rd_data       = rdata_data;
  assign app_rd_data_valid = rdata_valid;

endmodule
