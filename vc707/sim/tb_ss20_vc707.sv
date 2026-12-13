// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_ss20_vc707: the VC707 top level from its pins (vc707/sim/run.sh): the
// 200 MHz clock in, the PROM image out of its block RAM, an SD card with a
// partition table (the SD-mode model of rtl/vc707/tb/tb_sd_native.sv), and the
// console decoded from the UART pin and printed.
//
// The run ends when the console shows a prompt (OpenBIOS's "0 > ", the Sun
// PROM's "ok ") after everything in +send has been typed, or at +cycles=N
// of the 200 MHz clock. +send=TEXT types TEXT and a return on the console
// at the first prompt (underscores are sent as spaces).
//
// Exit status 0 at a prompt, 1 at the cycle limit.

`timescale 1ns/1ps

module tb_ss20_vc707;

  logic clk200;
  initial clk200 = 0;
  always #2.5 clk200 = ~clk200;

  logic       cpu_reset, uart_rx;
  logic [7:0] dip;
  wire        uart_tx;
  wire        sd_clk;
  tri1        sd_cmd;
  tri1 [3:0]  sd_dat;
  wire [7:0]  led;
  wire [35:0] hdmi_d;
  wire        hdmi_clk, hdmi_de, hdmi_hs, hdmi_vs, hdmi_spdif, iic_rst;
  wire        scl, sda;
  wire [63:0] ddr3_dq;
  wire [7:0]  ddr3_dqs_n, ddr3_dqs_p, ddr3_dm;
  wire [13:0] ddr3_addr;
  wire [2:0]  ddr3_ba;
  wire        ddr3_ras_n, ddr3_cas_n, ddr3_we_n, ddr3_reset_n;
  wire [0:0]  ddr3_ck_p, ddr3_ck_n, ddr3_cke, ddr3_cs_n, ddr3_odt;

`ifdef GATE
  // a mapped netlist (vc707/sim/gate.sh): its parameters were fixed when it was mapped
  ss20_vc707 dut (
`else
  ss20_vc707 #(.ROM_FILE("build/vc707/sim/boot_rom.mem"), .ROM_BYTES(`ROM_BYTES), .SIM(1'b1),
               .DDRINIT_FILE("build/vc707/sim/ddrinit.mem")) dut (
`endif
    .SYSCLK_P(clk200), .SYSCLK_N(!clk200), .CPU_RESET(cpu_reset),
    .ddr3_dq, .ddr3_dqs_n, .ddr3_dqs_p, .ddr3_addr, .ddr3_ba, .ddr3_ras_n, .ddr3_cas_n, .ddr3_we_n,
    .ddr3_reset_n, .ddr3_ck_p, .ddr3_ck_n, .ddr3_cke, .ddr3_cs_n, .ddr3_dm, .ddr3_odt,
    .USB_UART_TXD(uart_tx), .USB_UART_RXD(uart_rx),
    .SD_CLK(sd_clk), .SD_CMD(sd_cmd), .SD_DAT(sd_dat),
    .SGMII_TX_P(), .SGMII_TX_N(), .SGMII_RX_P(1'b0), .SGMII_RX_N(1'b1), .SGMIICLK_Q0_P(1'b0), .SGMIICLK_Q0_N(1'b1),
    .PHY_RESET(),
    .HDMI_D(hdmi_d), .HDMI_CLK(hdmi_clk), .HDMI_DE(hdmi_de), .HDMI_HSYNC(hdmi_hs), .HDMI_VSYNC(hdmi_vs),
    .HDMI_SPDIF(hdmi_spdif), .IIC_SCL_MAIN(scl), .IIC_SDA_MAIN(sda), .IIC_MUX_RESET_B(iic_rst),
    .GPIO_DIP_SW(dip), .GPIO_LED(led));

  // the card: a small disk in partition 1, a blank NVRAM image in partition 4
  localparam int BLOCKS = 4096;
  logic       c_cmd, c_cmd_oe, c_dat_oe;
  logic [3:0] c_dat;
  sd_native_model #(.BLOCKS(BLOCKS)) u_card (
    .sck(sd_clk), .cmd_i(sd_cmd), .cmd_o(c_cmd), .cmd_oe(c_cmd_oe),
    .dat_i(sd_dat), .dat_o(c_dat), .dat_oe(c_dat_oe), .bad_rd_crc_i(1'b0), .refuse_wr_i(1'b0));
  assign sd_cmd = c_cmd_oe ? c_cmd : 1'bz;
  assign sd_dat = c_dat_oe ? c_dat : 4'bzzzz;

  task automatic part(input int k, input int start, input int size);
    u_card.mem[446 + 16 * k + 4] = 8'h83;
    for (int b = 0; b < 4; b++) begin
      u_card.mem[446 + 16 * k + 8 + b]  = 8'(start >> (8 * b));
      u_card.mem[446 + 16 * k + 12 + b] = 8'(size >> (8 * b));
    end
  endtask

  // ------------------------------------------------------------ the console --
  // 115200 baud: 8680.556 ns a bit
  string       send;
  int          prompts, sent_at;
  logic [31:0] last4;
  logic [7:0]  ch;

  initial begin
    prompts = 0; last4 = '0;
    forever begin
      @(negedge uart_tx);
      #13020.833;
      for (int i = 0; i < 8; i++) begin ch[i] = uart_tx; #8680.556; end
      $write("%c", ch);
      $fflush();
      last4 = {last4[23:0], ch};
      if (last4 == "0 > " || last4[23:0] == "ok ") prompts++;
    end
  end

  task automatic type_char(input logic [7:0] c);
    uart_rx = 1'b0; #8680.556;
    for (int i = 0; i < 8; i++) begin uart_rx = c[i]; #8680.556; end
    uart_rx = 1'b1; #17361.111;
  endtask

  longint cycles, limit;
  always @(posedge clk200) cycles <= cycles + 1;

  // +status: where the machine is, every 2M cycles of the 200 MHz clock
  logic status_on;
  longint commits;
  initial status_on = $test$plusargs("status");
`ifdef GATE
  // (a netlist has no hierarchy to look into: the LEDs only)
  always @(posedge clk200)
    if (status_on && cycles % 2_000_000 == 0) $display("[tb] %0d: LEDs %b", cycles, led);
`else
  // the DDR port: reads, and the clk_sys cycles from a read's acceptance to its first word
  longint n_reads, lat_sum, n_writes;
  int     lat;
  logic   waiting;
  initial begin n_reads = 0; lat_sum = 0; n_writes = 0; waiting = 0; lat = 0; end
  always @(posedge dut.clk_sys) begin
    if (dut.ddr_we && !dut.ddr_busy) n_writes <= n_writes + 1;
    if (dut.ddr_rd && !dut.ddr_busy) begin n_reads <= n_reads + 1; waiting <= 1'b1; lat <= 0; end
    else if (waiting) begin
      lat <= lat + 1;
      if (dut.ddr_dout_ready) begin waiting <= 1'b0; lat_sum <= lat_sum + longint'(lat) + 1; end
    end
  end
  initial commits = 0;
  always @(posedge dut.clk_sys) if (dut.machine.dbg_commit[0]) commits <= commits + 1;

`ifdef SS20_LITEDRAM
  // +lbtrace=N: from cycle N, every command and read beat on litedram_boot's
  // machine side (the open flow's DDR3 start-up)
  longint lbtrace;
  initial if (!$value$plusargs("lbtrace=%d", lbtrace)) lbtrace = -1;
  always @(posedge dut.clk_sys) if (lbtrace >= 0 && cycles >= lbtrace) begin
    if (dut.br_rd && !dut.br_wait) $display("[lb] %0d R %07x n%0d", cycles, dut.br_addr, dut.br_bc);
    if (dut.br_wr && !dut.br_wait) $display("[lb] %0d W %07x %016x be %02x", cycles, dut.br_addr, dut.br_wd, dut.br_be);
    if (dut.br_rdv)                $display("[lb] %0d D %016x", cycles, dut.br_q);
  end
`endif
  always @(posedge clk200)
    if (status_on && cycles % 2_000_000 == 0)
      $display("[tb] %0d: LEDs %b loader %0d run %b rom_done %b pc %08x tt %02x, %0d instructions",
               cycles, led, dut.machine.ld_state, dut.machine.run, dut.rom_done,
               dut.machine.dbg_pc[0], dut.machine.dbg_tt[0], commits);
  always @(posedge clk200)
    if (status_on && cycles % 2_000_000 == 0 && n_reads != 0)
      $display("[tb]   DDR: %0d reads, %0d cycles to the first word on average, %0d writes",
               n_reads, lat_sum / n_reads, n_writes);
`endif
  always @(posedge clk200) if (status_on && cycles % 2_000_000 == 1) $fflush();

  initial begin
    cycles = 0; cpu_reset = 1'b0; uart_rx = 1'b1;
    dip = 8'b0000_1110;                      // ttya, autoboot off, 64 MB
    if (!$value$plusargs("cycles=%d", limit)) limit = 64'd4_000_000_000;
    send = "";
    void'($value$plusargs("send=%s", send));
    for (int i = 0; i < BLOCKS * 512; i++) u_card.mem[i] = 8'h00;
    part(0, 64, 2048);
    part(3, 3000, 16);
    u_card.mem[510] = 8'h55; u_card.mem[511] = 8'hAA;
    for (int i = 64 * 512; i < (64 + 2048) * 512; i++) u_card.mem[i] = 8'(i * 5 + (i >> 9));

    fork
      begin
        wait (prompts >= 1);
        if (send.len() != 0) begin
          #2_000_000;
          for (int i = 0; i < send.len(); i++) type_char(send[i] == "_" ? 8'h20 : send[i]);
          type_char(8'h0D);
          wait (prompts >= 2);
        end
        #1_000_000;
        $display("\n[tb] prompt after %0d cycles; LEDs %b; card: %0d blocks read, %0d written, %0d faults",
                 cycles, led, u_card.n_rd, u_card.n_wr, u_card.bad);
        if (u_card.bad != 0) $fatal(1, "the card saw faults");
        $finish;
      end
      begin
        wait (cycles >= limit);
        $display("\n[tb] cycle limit (%0d); LEDs %b; card: %0d blocks read, %0d written", cycles, led,
                 u_card.n_rd, u_card.n_wr);
        $fatal(1, "no prompt");
      end
    join_any
  end

endmodule
