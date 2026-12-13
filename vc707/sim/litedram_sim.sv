// SPDX-License-Identifier: GPL-2.0-or-later
//
// litedram_sim: a stand-in for the open flow's LiteDRAM core (rtl/vc707/
// litedram/litedram_core.v) in the top level's simulation (vc707/sim/run.sh
// --litedram), with the generated core's ports. There is no PHY to level:
// the control port is a file of 32-bit registers that keep what is written,
// and the native user port is a memory of 512-bit blocks with the core's
// timing as the user sees it: a command taken when it pleases, a write's
// data asked for (wdata_ready) once, a while after its command, read data
// a while after, in the commands' order. The user clock is half the input.

module litedram_core (
  input  wire          clk,
  output wire   [13:0] ddram_a,
  output wire    [2:0] ddram_ba,
  output wire          ddram_cas_n,
  output wire          ddram_cke,
  output wire          ddram_clk_n,
  output wire          ddram_clk_p,
  output wire          ddram_cs_n,
  output wire    [7:0] ddram_dm,
  inout  wire   [63:0] ddram_dq,
  inout  wire    [7:0] ddram_dqs_n,
  inout  wire    [7:0] ddram_dqs_p,
  output wire          ddram_odt,
  output wire          ddram_ras_n,
  output wire          ddram_reset_n,
  output wire          ddram_we_n,
  output wire          init_done,
  output wire          init_error,
  output wire          pll_locked,
  input  wire          rst,
  output logic         user_clk,
  input  wire   [23:0] user_port_native_0_cmd_addr,
  output logic         user_port_native_0_cmd_ready,
  input  wire          user_port_native_0_cmd_valid,
  input  wire          user_port_native_0_cmd_we,
  output logic [511:0] user_port_native_0_rdata_data,
  input  wire          user_port_native_0_rdata_ready,
  output logic         user_port_native_0_rdata_valid,
  input  wire  [511:0] user_port_native_0_wdata_data,
  output logic         user_port_native_0_wdata_ready,
  input  wire          user_port_native_0_wdata_valid,
  input  wire   [63:0] user_port_native_0_wdata_we,
  output logic         user_rst,
  output logic         wb_ctrl_ack,
  input  wire   [29:0] wb_ctrl_adr,
  input  wire    [1:0] wb_ctrl_bte,
  input  wire    [2:0] wb_ctrl_cti,
  input  wire          wb_ctrl_cyc,
  output logic  [31:0] wb_ctrl_dat_r,
  input  wire   [31:0] wb_ctrl_dat_w,
  output wire          wb_ctrl_err,
  input  wire    [3:0] wb_ctrl_sel,
  input  wire          wb_ctrl_stb,
  input  wire          wb_ctrl_we
);
  assign {ddram_a, ddram_ba, ddram_cas_n, ddram_cke, ddram_clk_n, ddram_clk_p, ddram_cs_n, ddram_dm,
          ddram_odt, ddram_ras_n, ddram_reset_n, ddram_we_n} = '0;
  assign pll_locked  = 1'b1;
  assign wb_ctrl_err = 1'b0;

  initial user_clk = 1'b0;
  always @(posedge clk) user_clk <= !user_clk;

  int up = 0;
  always @(posedge user_clk) begin
    up <= up + 1;
    user_rst <= up < 64;
  end

  // the control registers (word addresses; 0 is ddrctrl_init_done, 1 init_error)
  logic [31:0] csr [4096];
  initial for (int i = 0; i < 4096; i++) csr[i] = '0;
  assign init_done  = csr[0][0];
  assign init_error = csr[1][0];
  int n_csr = 0;
  always @(posedge user_clk) begin
    wb_ctrl_ack <= 1'b0;
    if (wb_ctrl_cyc && wb_ctrl_stb && !wb_ctrl_ack) begin
      if (wb_ctrl_we) begin
        for (int b = 0; b < 4; b++)
          if (wb_ctrl_sel[b]) csr[wb_ctrl_adr[11:0]][8*b +: 8] <= wb_ctrl_dat_w[8*b +: 8];
      end else wb_ctrl_dat_r <= csr[wb_ctrl_adr[11:0]];
      wb_ctrl_ack <= 1'b1;
      n_csr <= n_csr + 1;
    end
  end

  // the memory and the commands still to be carried out
  logic [511:0] mem [logic [23:0]];
  typedef struct { logic we; logic [23:0] addr; int due; } op_t;
  op_t ops [$];
  int  cyc = 0;
  /* verilator lint_off BLKSEQ */
  always @(posedge user_clk) begin
    cyc <= cyc + 1;
    user_port_native_0_cmd_ready   <= !user_rst && (cyc % 7 != 3);
    user_port_native_0_wdata_ready <= 1'b0;
    user_port_native_0_rdata_valid <= 1'b0;
    if (user_rst) ops.delete();
    else begin
      if (user_port_native_0_cmd_valid && user_port_native_0_cmd_ready) begin
        op_t o;
        o.we = user_port_native_0_cmd_we; o.addr = user_port_native_0_cmd_addr; o.due = cyc + 6;
        ops.push_back(o);
      end
      if (user_port_native_0_wdata_ready) begin
        op_t o;
        logic [511:0] b;
        o = ops.pop_front();
        if (!user_port_native_0_wdata_valid) $display("litedram_sim: write data not there when taken");
        b = mem.exists(o.addr) ? mem[o.addr] : '0;
        for (int i = 0; i < 64; i++)
          if (user_port_native_0_wdata_we[i]) b[8*i +: 8] = user_port_native_0_wdata_data[8*i +: 8];
        mem[o.addr] = b;
      end else if (ops.size() != 0 && ops[0].due <= cyc) begin
        if (ops[0].we) user_port_native_0_wdata_ready <= 1'b1;
        else begin
          op_t o;
          o = ops.pop_front();
          user_port_native_0_rdata_data  <= mem.exists(o.addr) ? mem[o.addr] : '0;
          user_port_native_0_rdata_valid <= 1'b1;
        end
      end
    end
  end
  /* verilator lint_on BLKSEQ */
endmodule
