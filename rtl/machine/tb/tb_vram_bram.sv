// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_vram_bram: the block-RAM frame buffer's two Avalon ports against a
// model. The VRAM master writes with random byte enables and reads back;
// the scan-out reads bursts (the TCX's are a multiple of four beats, and it
// presents the next command while one runs) at the same time, and its
// beats must be the model's words in order, one a cycle. Scan bursts read
// only words the VRAM master is not writing in this phase, so the model is
// exact.

module tb_vram_bram;
  import tb_pkg::*;

  logic        clk, rst;
  logic [28:0] s_address, v_address;
  logic [7:0]  s_burstcount, v_byteenable;
  logic        s_read, s_waitrequest, s_readdatavalid;
  logic        v_read, v_write, v_waitrequest, v_readdatavalid;
  logic [63:0] s_readdata, v_writedata, v_readdata;
  initial clk = 0;
  always #5 clk = ~clk;

  vram_bram dut (.*);

  localparam int NW = 4096;                // the words the bench uses (of 2**17)
  logic [63:0] model [NW];

  // ------------------------------------------------------ the VRAM master --
  task automatic v_wr(input int a, input logic [63:0] d, input logic [7:0] be);
    #1 v_address = 29'h1D10_0000 >> 3 | 29'(a); v_write = 1'b1; v_writedata = d; v_byteenable = be;
    for (int b = 0; b < 8; b++) if (be[b]) model[a][8*b +: 8] = d[8*b +: 8];
    @(negedge clk); check(!v_waitrequest, "a write is taken at once");
    @(posedge clk); #1 v_write = 1'b0;
  endtask

  task automatic v_rd(input int a);
    logic [63:0] e;
    e = model[a];
    #1 v_address = 29'(a); v_read = 1'b1;
    @(negedge clk); check(!v_waitrequest, "a read is taken at once");
    @(posedge clk); #1 v_read = 1'b0;
    @(negedge clk);
    check(v_readdatavalid, "read data the cycle after");
    if (v_readdata !== e) check(1'b0, $sformatf("word %0d: got %016x, expected %016x", a, v_readdata, e));
    @(posedge clk);
  endtask

  // --------------------------------------------------------- the scan-out --
  logic [63:0] s_exp [$];
  int          s_got, s_gaps;
  logic        s_was;
  always @(posedge clk) begin
    if (rst) begin s_got <= 0; s_gaps <= 0; s_was <= 1'b0; end
    else begin
      s_was <= s_readdatavalid;
      if (s_readdatavalid) begin
        if (s_exp.size() == 0) check(1'b0, "a scan beat nobody asked for");
        else begin
          logic [63:0] e;
          e = s_exp.pop_front();
          if (s_readdata !== e) check(1'b0, $sformatf("scan beat %0d: got %016x, expected %016x", s_got, s_readdata, e));
        end
        s_got <= s_got + 1;
      end
    end
  end

  task automatic scan(input int a, input int n);
    for (int i = 0; i < n; i++) s_exp.push_back(model[a + i]);
    #1 s_address = 29'(a); s_burstcount = 8'(n); s_read = 1'b1;
    forever begin @(negedge clk); if (!s_waitrequest) break; end
    @(posedge clk); #1 s_read = 1'b0;
  endtask

  initial begin
    rst = 1'b1;
    s_address = '0; s_burstcount = '0; s_read = 1'b0;
    v_address = '0; v_read = 1'b0; v_write = 1'b0; v_writedata = '0; v_byteenable = '0;
    repeat (4) @(posedge clk);
    #1 rst = 1'b0;

    // every word written whole, then partial writes, then all read back
    for (int a = 0; a < NW; a++) v_wr(a, {$urandom, $urandom}, 8'hFF);
    for (int i = 0; i < 4000; i++) v_wr(int'($urandom_range(0, NW - 1)), {$urandom, $urandom}, 8'($urandom));
    for (int a = 0; a < NW; a++) v_rd(a);

    // scan bursts, commands back to back, while the VRAM master reads
    fork
      begin
        for (int i = 0; i < 200; i++) scan(int'($urandom_range(0, NW / 4 - 17)) * 4, 4 * int'($urandom_range(1, 16)));
      end
      begin
        for (int i = 0; i < 3000; i++) v_rd(int'($urandom_range(0, NW - 1)));
      end
    join
    repeat (300) @(posedge clk);
    check(s_exp.size() == 0, "every scan beat came");

    // the scan-out reads the upper half while the VRAM master writes the lower
    fork
      begin
        for (int i = 0; i < 200; i++) scan(NW / 2 + int'($urandom_range(0, NW / 8 - 17)) * 4, 4 * int'($urandom_range(1, 16)));
      end
      begin
        for (int i = 0; i < 3000; i++) begin
          int a;
          a = int'($urandom_range(0, NW / 2 - 1));
          if ($urandom_range(0, 1) == 0) v_wr(a, {$urandom, $urandom}, 8'($urandom));
          else v_rd(a);
        end
      end
    join
    repeat (300) @(posedge clk);
    check(s_exp.size() == 0, "every scan beat came");
    check(s_got > 3000, "the scan-out moved data");
    tb_done("tb_vram_bram");
  end

endmodule
