// SPDX-License-Identifier: GPL-2.0-or-later
//
// xilinx_sim: stand-ins for what vc707/ss20_vc707.sv takes from Xilinx, so
// that the board's top level runs under Verilator (vc707/sim/run.sh): the
// buffers, an MMCM that makes the two clocks this design asks of it, the
// output DDR register, and mig_ddr3 as a memory behind the MIG's native
// user interface. Simulation only; not Xilinx's models and not their
// timing.

/* verilator lint_off DECLFILENAME */
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off PINCONNECTEMPTY */

module IBUFDS (input wire I, input wire IB, output wire O);
  assign O = I;
endmodule

module BUFG (input wire I, output wire O);
  assign O = I;
endmodule

module ODDR #(parameter DDR_CLK_EDGE = "SAME_EDGE") (
  output logic Q, input wire C, input wire CE, input wire D1, input wire D2, input wire R, input wire S);
  always @(posedge C) Q <= D1;
  always @(negedge C) Q <= D2;
endmodule

// CLKOUT0 64.865 MHz, CLKOUT1 60 MHz, whatever the parameters say
module IOBUF (inout wire IO, input wire I, input wire T, output wire O);
  assign IO = T ? 1'bz : I;
  assign O  = IO;
endmodule

module MMCME2_BASE #(
  parameter real CLKIN1_PERIOD = 5.0, parameter int DIVCLK_DIVIDE = 1, parameter real CLKFBOUT_MULT_F = 6.0,
  parameter real CLKOUT0_DIVIDE_F = 18.5, parameter int CLKOUT1_DIVIDE = 20
)(
  input  wire  CLKIN1, input wire CLKFBIN, input wire PWRDWN, input wire RST,
  output logic CLKFBOUT, output logic CLKFBOUTB, output logic CLKOUT0, output logic CLKOUT0B,
  output logic CLKOUT1, output logic CLKOUT1B, output logic CLKOUT2, output logic CLKOUT2B,
  output logic CLKOUT3, output logic CLKOUT3B, output logic CLKOUT4, output logic CLKOUT5,
  output logic CLKOUT6, output logic LOCKED
);
  initial begin
    CLKOUT0 = 0; CLKOUT1 = 0; LOCKED = 0;
    {CLKFBOUTB, CLKOUT0B, CLKOUT1B, CLKOUT2, CLKOUT2B, CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6} = '0;
    #500 LOCKED = 1;
  end
  assign CLKFBOUT = CLKIN1;
  always #7.708 CLKOUT0 = ~CLKOUT0;
  always #8.333 CLKOUT1 = ~CLKOUT1;
endmodule

// The SGMII PHY with nothing on the other end: the GMII clocks run, the
// link stays down, nothing is received.
module liteeth_sgmii_phy (
  input  wire clk_int, input wire rst_int, input wire sgmii_refclk_p, input wire sgmii_refclk_n,
  output wire sgmii_txp, output wire sgmii_txn, input wire sgmii_rxp, input wire sgmii_rxn,
  output logic gmii_tx_clk, input wire [7:0] gmii_txd, input wire gmii_tx_en,
  output logic gmii_rx_clk, output wire [7:0] gmii_rxd, output wire gmii_rx_dv, output wire gmii_rx_er,
  output wire link_up, output wire phy_ready
);
  initial begin gmii_tx_clk = 0; gmii_rx_clk = 0; end
  always #4     gmii_tx_clk = ~gmii_tx_clk;
  always #4.001 gmii_rx_clk = ~gmii_rx_clk;
  assign {sgmii_txp, sgmii_txn} = 2'b10;
  assign gmii_rxd = '0; assign gmii_rx_dv = 1'b0; assign gmii_rx_er = 1'b0;
  assign link_up = 1'b0; assign phy_ready = 1'b1;
endmodule

// The MIG: 64-byte blocks kept in an associative array (a block never
// written reads as zeros), commands taken most cycles, read data LAT
// ui_clk cycles after its command, in order. No DDR3 pins are driven.
module mig_ddr3 #(parameter int LAT = 22) (
  inout  wire [63:0]   ddr3_dq,
  inout  wire [7:0]    ddr3_dqs_n,
  inout  wire [7:0]    ddr3_dqs_p,
  output logic [13:0]  ddr3_addr,
  output logic [2:0]   ddr3_ba,
  output logic         ddr3_ras_n, ddr3_cas_n, ddr3_we_n, ddr3_reset_n,
  output logic [0:0]   ddr3_ck_p, ddr3_ck_n, ddr3_cke, ddr3_cs_n,
  output logic [7:0]   ddr3_dm,
  output logic [0:0]   ddr3_odt,
  input  wire          sys_clk_i,
  input  wire          sys_rst,
  input  wire [27:0]   app_addr,
  input  wire [2:0]    app_cmd,
  input  wire          app_en,
  input  wire [511:0]  app_wdf_data,
  input  wire          app_wdf_end,
  input  wire [63:0]   app_wdf_mask,
  input  wire          app_wdf_wren,
  output logic [511:0] app_rd_data,
  output logic         app_rd_data_end,
  output logic         app_rd_data_valid,
  output logic         app_rdy,
  output logic         app_wdf_rdy,
  input  wire          app_sr_req, app_ref_req, app_zq_req,
  output logic         app_sr_active, app_ref_ack, app_zq_ack,
  output wire          ui_clk,
  output logic         ui_clk_sync_rst,
  output logic         init_calib_complete,
  output logic [11:0]  device_temp
);
  assign ui_clk = sys_clk_i;                 // 200 MHz, as the real one's is
  assign {ddr3_addr, ddr3_ba, ddr3_ras_n, ddr3_cas_n, ddr3_we_n, ddr3_reset_n, ddr3_ck_p, ddr3_ck_n,
          ddr3_cke, ddr3_cs_n, ddr3_dm, ddr3_odt} = '0;
  assign {app_sr_active, app_ref_ack, app_zq_ack, device_temp} = '0;

  logic [511:0] mem [logic [23:0]];
  logic [511:0] pipe_d [LAT];
  logic         pipe_v [LAT];
  int           up, busy;

  /* verilator lint_off BLKSEQ */
  always @(posedge ui_clk) begin
    if (sys_rst) begin
      up <= 0; ui_clk_sync_rst <= 1'b1; init_calib_complete <= 1'b0;
      app_rdy <= 1'b0; app_wdf_rdy <= 1'b0; app_rd_data_valid <= 1'b0; app_rd_data_end <= 1'b0;
      busy <= 0;
      for (int i = 0; i < LAT; i++) pipe_v[i] <= 1'b0;
    end else begin
      up <= up + 1;
      if (up == 50)   ui_clk_sync_rst <= 1'b0;
      if (up == 2000) init_calib_complete <= 1'b1;
      // not ready now and then, as the real one is around a refresh
      busy    <= busy == 199 ? 0 : busy + 1;
      app_rdy <= init_calib_complete && busy < 196;
      app_wdf_rdy <= init_calib_complete && busy != 100;

      for (int i = LAT - 1; i > 0; i--) begin pipe_d[i] <= pipe_d[i-1]; pipe_v[i] <= pipe_v[i-1]; end
      pipe_v[0] <= 1'b0;
      app_rd_data_valid <= pipe_v[LAT-1];
      app_rd_data_end   <= pipe_v[LAT-1];
      app_rd_data       <= pipe_d[LAT-1];

      if (app_en && app_rdy) begin
        if (app_cmd == 3'b001) begin
          pipe_v[0] <= 1'b1;
          pipe_d[0] <= mem.exists(app_addr[26:3]) ? mem[app_addr[26:3]] : '0;
        end else begin
          logic [511:0] b;
          b = mem.exists(app_addr[26:3]) ? mem[app_addr[26:3]] : '0;
          for (int i = 0; i < 64; i++) if (!app_wdf_mask[i]) b[8*i +: 8] = app_wdf_data[8*i +: 8];
          mem[app_addr[26:3]] = b;
          if (!(app_wdf_wren && app_wdf_rdy)) $display("mig_ddr3: a write command without its data");
        end
      end
    end
  end
  /* verilator lint_on BLKSEQ */
endmodule
