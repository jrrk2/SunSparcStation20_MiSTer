// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_litedram_boot: the start-up shim of the open flow's DDR3 port, as the
// machine's memory controller uses it (single and four-beat reads and
// writes, byte enables, commands held until taken) on a 60 MHz clock, with
// a model of LiteDRAM's Wishbone control port (its registers, acknowledged
// after a varying delay) on an unrelated 100 MHz clock and a model of the
// DDR3 bridge (waitrequest at random, read data after a varying latency).
//
// The ROM is litedram_boot_test.mem (doubleword i: C0DE0000|i, ~i). Checked:
// the ROM at the PROM area, the RAM with byte enables, each 32-bit register
// in its half of a doubleword, the block's own register, the DDR3 window
// shut (nothing reaches the bridge) and open (everything does), the rest
// reading 0; commands that change while the shim holds waitrequest (an
// arbiter in front switches masters then: the one finally taken must be the
// one answered); then the hand-over, after which the port is a wire.

module tb_litedram_boot;
  import tb_pkg::*;
  import ss20_ddr_pkg::ddr_word;

  logic clk, wb_clk, rst, wb_rst;
  initial begin clk = 0; wb_clk = 0; end
  always #8.333 clk    = ~clk;
  always #5     wb_clk = ~wb_clk;

  logic        s_wait, s_rd, s_wr, s_rdv, m_wait, m_rd, m_wr, m_rdv;
  logic [7:0]  s_bc, s_be, m_bc, m_be;
  logic [28:0] s_addr, m_addr;
  logic [63:0] s_wd, s_q, m_wd, m_q;
  logic        req, pass_i, pass_o;
  logic [29:0] wb_adr;
  logic [31:0] wb_dat_w, wb_dat_r;
  logic [3:0]  wb_sel;
  logic        wb_cyc, wb_stb, wb_we, wb_ack;

  litedram_boot #(.ROM_FILE("rtl/vc707/tb/litedram_boot_test.mem")) dut (
    .clk, .rst,
    .s_waitrequest(s_wait), .s_burstcount(s_bc), .s_address(s_addr), .s_read(s_rd), .s_write(s_wr),
    .s_writedata(s_wd), .s_byteenable(s_be), .s_readdata(s_q), .s_readdatavalid(s_rdv),
    .m_waitrequest(m_wait), .m_burstcount(m_bc), .m_address(m_addr), .m_read(m_rd), .m_write(m_wr),
    .m_writedata(m_wd), .m_byteenable(m_be), .m_readdata(m_q), .m_readdatavalid(m_rdv),
    .req_o(req), .pass_i, .pass_o,
    .wb_clk, .wb_rst, .wb_adr, .wb_dat_w, .wb_sel, .wb_cyc, .wb_stb, .wb_we,
    .wb_dat_r, .wb_ack, .wb_err(1'b0));

  // ---------------------------------------------- the Wishbone registers --
  logic [31:0] csr [4096];
  int          wb_delay, n_wb;
  always @(posedge wb_clk) begin
    wb_ack <= 1'b0;
    if (wb_cyc && wb_stb && !wb_ack) begin
      if (wb_delay == 0) begin
        check(wb_adr < 30'd4096, "a register within the window");
        if (wb_we) begin
          for (int b = 0; b < 4; b++) if (wb_sel[b]) csr[wb_adr[11:0]][8*b +: 8] <= wb_dat_w[8*b +: 8];
        end else wb_dat_r <= csr[wb_adr[11:0]];
        wb_ack <= 1'b1;
        n_wb <= n_wb + 1;
        wb_delay <= int'($urandom_range(0, 4));
      end else wb_delay <= wb_delay - 1;
    end
  end

  // ------------------------------------------------- the DDR3 bridge --
  logic [63:0] ddr [logic [28:0]];
  logic [63:0] rq [$];
  int          rq_due [$];
  int          cyc, n_ddr;
  logic [28:0] wa;
  int          wleft;
  /* verilator lint_off BLKSEQ */   // (the model's memory and burst state: updated at once)
  always @(posedge clk) begin
    cyc <= cyc + 1;
    m_wait <= $urandom_range(0, 3) == 0;
    m_rdv  <= 1'b0;
    if (!rst) begin
      if (m_rd && !m_wait) begin
        for (int i = 0; i < int'(m_bc); i++) begin
          rq.push_back(ddr.exists(m_addr + 29'(i)) ? ddr[m_addr + 29'(i)] : 64'h0);
          rq_due.push_back(cyc + 5 + i);
        end
        n_ddr <= n_ddr + 1;
      end
      if (m_wr && !m_wait) begin
        logic [28:0] a;
        a = wleft == 0 ? m_addr : wa;
        if (!ddr.exists(a)) ddr[a] = '0;
        for (int b = 0; b < 8; b++) if (m_be[b]) ddr[a][8*b +: 8] = m_wd[8*b +: 8];
        if (wleft == 0) begin wleft = int'(m_bc) - 1; wa = m_addr + 29'd1; end
        else begin wleft = wleft - 1; wa = wa + 29'd1; end
        n_ddr <= n_ddr + 1;
      end
      if (rq_due.size() != 0 && rq_due[0] <= cyc) begin
        m_q <= rq.pop_front(); void'(rq_due.pop_front()); m_rdv <= 1'b1;
      end
    end
  end
  /* verilator lint_on BLKSEQ */

  // -------------------------------------------------- the machine's side --
  logic [63:0] exp_q [$];
  int          n_got;
  always @(posedge clk) begin
    if (s_rdv && !rst) begin
      if (exp_q.size() == 0) check(1'b0, "read data nobody asked for");
      else begin
        logic [63:0] e;
        e = exp_q.pop_front();
        if (s_q !== e) check(1'b0, $sformatf("beat %0d: got %016x, expected %016x", n_got, s_q, e));
      end
      n_got <= n_got + 1;
    end
  end

  task automatic beat(input logic r, input logic w, input logic [28:0] a, input logic [7:0] n,
                      input logic [63:0] d, input logic [7:0] e);
    #1 s_rd = r; s_wr = w; s_addr = a; s_bc = n; s_wd = d; s_be = e;
    forever begin @(negedge clk); if (!s_wait) break; end
    @(posedge clk);
    #1 s_rd = 1'b0; s_wr = 1'b0;
  endtask

  // core byte address p: n doublewords read, expected values given
  task automatic rd(input logic [28:0] p, input int n, input logic [63:0] e [$]);
    for (int i = 0; i < n; i++) exp_q.push_back(e[i]);
    beat(1'b1, 1'b0, ddr_word(p), 8'(n), '0, '0);
  endtask
  task automatic wr(input logic [28:0] p, input logic [63:0] d, input logic [7:0] e);
    beat(1'b0, 1'b1, ddr_word(p), 8'd1, d, e);
  endtask
  // a fickle master: while waitrequest is high, a different read (of one of
  // a list) every cycle; the one taken gets its expected data queued then
  task automatic fickle(input logic [28:0] p [$], input logic [63:0] e [$]);
    int k;
    k = 0;
    forever begin
      #1 s_rd = 1'b1; s_wr = 1'b0; s_addr = ddr_word(p[k]); s_bc = 8'd1;
      @(negedge clk);
      if (!s_wait) begin exp_q.push_back(e[k]); break; end
      k = (k + 1) % p.size();
      @(posedge clk);
    end
    @(posedge clk);
    #1 s_rd = 1'b0;
  endtask

  task automatic drain;
    int guard;
    guard = 0;
    while (exp_q.size() != 0 && guard < 20000) begin @(posedge clk); guard++; end
    check(exp_q.size() == 0, "every read answered");
  endtask

  // the model of what the shim's RAM holds
  logic [63:0] ram [8192];
  localparam logic [28:0] PROM = 29'h1D00_0000, CSRW = 29'h00F0_0000, CTL = 29'h00F1_0000;

  initial begin
    rst = 1'b1; wb_rst = 1'b1; pass_i = 1'b0;
    s_rd = 1'b0; s_wr = 1'b0; s_addr = '0; s_bc = 8'd1; s_wd = '0; s_be = '0;
    cyc = 0; n_ddr = 0; n_wb = 0; n_got = 0; wb_delay = 0; wleft = 0;
    for (int i = 0; i < 4096; i++) csr[i] = $urandom;
    for (int i = 0; i < 8192; i++) ram[i] = 'x;
    repeat (4) @(posedge clk);
    #1 rst = 1'b0;
    repeat (3) @(posedge wb_clk);
    #1 wb_rst = 1'b0;
    @(posedge clk);                         // (commands go out just after a clk edge, as a master's do)

    // the ROM at the PROM area: single and four-beat reads
    begin
      logic [63:0] e [$];
      for (int i = 0; i < 64; i++) begin
        e = {}; e.push_back({32'hC0DE0000 | 32'(i), ~32'(i)});
        rd(PROM + 29'(8 * i), 1, e);
      end
      for (int i = 0; i < 64; i += 4) begin
        e = {};
        for (int k = 0; k < 4; k++) e.push_back({32'hC0DE0000 | 32'(i + k), ~32'(i + k)});
        rd(PROM + 29'(8 * i), 4, e);
      end
      drain();
    end

    // the RAM: random words and byte enables, read back single and in fours
    for (int i = 0; i < 3000; i++) begin
      int w;
      logic [63:0] d;
      logic [7:0]  be;
      w = int'($urandom_range(0, 255));
      d = {$urandom, $urandom};
      be = i < 256 ? 8'hFF : 8'($urandom);
      if (i < 256) w = i;
      for (int b = 0; b < 8; b++) if (be[b]) ram[w][8*b +: 8] = d[8*b +: 8];
      wr(29'(8 * w), d, be);
    end
    begin
      logic [63:0] e [$];
      for (int w = 0; w < 256; w++) begin e = {}; e.push_back(ram[w]); rd(29'(8 * w), 1, e); end
      for (int w = 0; w < 256; w += 4) begin
        e = {}; for (int k = 0; k < 4; k++) e.push_back(ram[w + k]);
        rd(29'(8 * w), 4, e);
      end
      drain();
    end

    // the registers: 32-bit stores into either half, a byte store, reads
    // single and in fours, each register in its half of the doubleword
    for (int i = 0; i < 400; i++) begin
      int r;
      logic [31:0] v;
      r = int'($urandom_range(0, 511));
      v = $urandom;
      if (r[0] == 0) begin wr(CSRW + 29'(4 * r), {v, 32'hDEAD_BEEF}, 8'hF0); csr_expect(r, v, 4'hF); end
      else           begin wr(CSRW + 29'(4 * (r - 1)), {32'hDEAD_BEEF, v}, 8'h0F); csr_expect(r, v, 4'hF); end
    end
    wr(CSRW + 29'h10, 64'h0000_00A5_0000_0000, 8'h10);   // byte 3 of register 4 (its bits 7:0)
    shadow[4][7:0] = 8'hA5;
    begin
      logic [63:0] e [$];
      repeat (20) @(posedge wb_clk);
      for (int r = 0; r < 512; r += 2) begin
        e = {}; e.push_back({cur(r), cur(r + 1)});
        rd(CSRW + 29'(4 * r), 1, e);
      end
      for (int r = 0; r < 64; r += 8) begin
        e = {};
        for (int k = 0; k < 4; k++) e.push_back({cur(r + 2 * k), cur(r + 2 * k + 1)});
        rd(CSRW + 29'(4 * r), 4, e);
      end
      drain();
    end

    // the window shut: DDR3 addresses read 0 and reach nothing; so does
    // the rest of the map
    begin
      logic [63:0] e [$];
      int n0;
      n0 = n_ddr;
      wr(29'h0100_0000, 64'h1111_2222_3333_4444, 8'hFF);
      wr(29'h0200_0040, 64'h5555_6666_7777_8888, 8'hFF);
      e = {}; e.push_back(64'h0); rd(29'h0100_0000, 1, e);
      e = {64'h0, 64'h0, 64'h0, 64'h0}; rd(29'h0200_0040, 4, e);
      e = {}; e.push_back(64'h0); rd(29'h0001_0000, 1, e);         // past the RAM
      e = {}; e.push_back(64'h0); rd(29'h1D10_0000, 1, e);         // the VRAM's place
      e = {}; e.push_back(64'h0); rd(PROM + 29'h10000, 1, e);      // past the ROM
      e = {}; e.push_back(64'h0); rd(CTL, 1, e);                  // the block's register
      drain();
      check(n_ddr == n0, "nothing reaches the DDR3 with the window shut");
      check(!req, "no hand-over asked for yet");
    end

    // the window open: everything goes through to the DDR3
    wr(CTL, 64'h0000_0001_0000_0000, 8'hF0);
    begin
      logic [63:0] e [$];
      logic [63:0] m [16];
      e = {}; e.push_back(64'h0000_0001_0000_0000); rd(CTL, 1, e);
      drain();
      for (int i = 0; i < 16; i++) begin
        m[i] = {$urandom, $urandom};
        wr(29'h0100_0000 + 29'(8 * i), m[i], 8'hFF);
      end
      for (int i = 0; i < 16; i++) begin e = {}; e.push_back(m[i]); rd(29'h0100_0000 + 29'(8 * i), 1, e); end
      for (int i = 0; i < 16; i += 4) begin
        e = {}; for (int k = 0; k < 4; k++) e.push_back(m[i + k]);
        rd(29'h0100_0000 + 29'(8 * i), 4, e);
      end
      drain();
      // interleaved with the shim's own memories, the order kept
      for (int i = 0; i < 200; i++) begin
        int k;
        k = int'($urandom_range(0, 2));
        if (k == 0) begin e = {}; e.push_back(m[i % 16]); rd(29'h0100_0000 + 29'(8 * (i % 16)), 1, e); end
        else if (k == 1) begin e = {}; e.push_back(ram[i % 256]); rd(29'(8 * (i % 256)), 1, e); end
        else begin e = {}; e.push_back({32'hC0DE0000 | 32'(i % 64), ~32'(i % 64)}); rd(PROM + 29'(8 * (i % 64)), 1, e); end
      end
      drain();
      check(ddr.exists(ddr_word(29'h0100_0000)) && ddr[ddr_word(29'h0100_0000)] == m[0], "the DDR3 has the window's writes");
    end

    // commands switched under waitrequest: a long read (registers: the
    // Wishbone is slow) is in progress, then the next command changes every
    // cycle among the ROM, the RAM, a register, nothing and the DDR3
    for (int i = 0; i < 300; i++) begin
      logic [28:0] p [$];
      logic [63:0] e [$];
      int w, r;
      w = int'($urandom_range(0, 63)); r = 2 * int'($urandom_range(0, 255));
      e = {}; e.push_back({cur(r), cur(r + 1)}); rd(CSRW + 29'(4 * r), 1, e);
      p = {PROM + 29'(8 * w), 29'(8 * (w % 256)), CSRW + 29'(4 * r), 29'h0001_0000, 29'h0100_0000 + 29'(8 * (w % 16))};
      e = {};
      e.push_back({32'hC0DE0000 | 32'(w), ~32'(w)});
      e.push_back(ram[w % 256]);
      e.push_back({cur(r), cur(r + 1)});
      e.push_back(64'h0);
      e.push_back(ddr.exists(ddr_word(p[4])) ? ddr[ddr_word(p[4])] : 64'h0);
      if ($urandom_range(0, 1) == 0) begin p.reverse(); e.reverse(); end
      fickle(p, e);
    end
    drain();

    // the hand-over
    wr(CTL, 64'h0000_0003_0000_0000, 8'hF0);
    repeat (4) @(posedge clk);
    check(req, "the hand-over asked for");
    check(!pass_o, "not handed over n0 the top says so");
    #1 pass_i = 1'b1;
    repeat (4) @(posedge clk);
    check(pass_o, "handed over");
    begin
      logic [63:0] e [$];
      int n0;
      n0 = n_ddr;
      // the PROM area and the bottom of memory are the DDR3's now
      wr(PROM, 64'h0123_4567_89AB_CDEF, 8'hFF);
      wr(29'h0, 64'hFEDC_BA98_7654_3210, 8'hFF);
      e = {}; e.push_back(64'h0123_4567_89AB_CDEF); rd(PROM, 1, e);
      e = {}; e.push_back(64'hFEDC_BA98_7654_3210); rd(29'h0, 1, e);
      drain();
      check(n_ddr == n0 + 4, "after the hand-over everything goes to the DDR3");
    end
    #1 pass_i = 1'b0;
    repeat (4) @(posedge clk);
    check(pass_o, "the hand-over is for good");
    check(n_got > 1600 && n_wb > 1400, "the run moved data");
    tb_done("tb_litedram_boot");
  end

  // the registers as written through the shim
  logic [31:0] shadow [512];
  logic [511:0] written;
  initial written = '0;
  function automatic logic [31:0] cur(input int r);
    return written[r] ? shadow[r] : csr[r];
  endfunction
  task automatic csr_expect(input int r, input logic [31:0] v, input logic [3:0] sel);
    shadow[r] = v; written[r] = 1'b1;
  endtask
  // (a byte store into a register not yet written: what it holds besides)
  initial begin
    @(negedge rst);
    shadow[4] = csr[4]; written[4] = 1'b1;
  end

endmodule
