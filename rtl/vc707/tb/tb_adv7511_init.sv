// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_adv7511_init: the HDMI transmitter's set-up on an I2C bus with a
// listener that decodes it (START, STOP, bytes, and an acknowledge for the
// two addresses on the bus: the switch at 0x74, the ADV7511 at 0x39).
// The writes must be well-formed I2C (SDA steady while SCL is high except
// for START and STOP), the first must open the switch's channel 5, the
// rest must be register writes to the ADV7511 that include the power-up
// and the input format, a pass must end with done and no nack, and the
// pass must come again. A second master on an empty bus must report nack.

module tb_adv7511_init;
  import tb_pkg::*;

  logic clk, rst;
  initial clk = 0;
  always #125 clk = ~clk;                  // 4 MHz: ten clocks a quarter bit

  logic scl_t, sda_t, done, nack;
  logic slave_sda;                         // 0: the listener pulls SDA low
  wire  scl = scl_t;
  wire  sda = sda_t & slave_sda;

  adv7511_init #(.CLK_HZ(4_000_000), .REPEAT_MS(1)) dut (
    .clk, .rst, .scl_t_o(scl_t), .sda_t_o(sda_t), .sda_i(sda), .done_o(done), .nack_o(nack));

  // an empty bus: nobody acknowledges
  logic e_scl, e_sda, e_done, e_nack;
  adv7511_init #(.CLK_HZ(4_000_000), .REPEAT_MS(1)) dut_empty (
    .clk, .rst, .scl_t_o(e_scl), .sda_t_o(e_sda), .sda_i(e_sda), .done_o(e_done), .nack_o(e_nack));

  // ----------------------------------------------------------- the listener --
  logic       in_frame;
  int         bitcnt, nbytes, frames;
  logic [7:0] sh;
  logic [7:0] fr [3];
  logic       mine;                        // this frame's address is on the bus
  logic [7:0] regs [256];                  // the ADV7511's registers as written
  logic       reg_set [256];
  logic [7:0] mux;
  int         passes;                      // writes of the switch

  initial begin
    in_frame = 1'b0; bitcnt = 0; nbytes = 0; frames = 0; slave_sda = 1'b1; mine = 1'b0; passes = 0;
    mux = '0;
    for (int i = 0; i < 256; i++) begin regs[i] = '0; reg_set[i] = 1'b0; end
  end

  // the lines move with clk only: one process watching both
  logic scl_d, sda_d;
  /* verilator lint_off BLKSEQ */
  always @(posedge clk) begin
    scl_d <= scl; sda_d <= sda;
    if (!rst) begin
      if (scl && scl_d && sda_d && !sda) begin                 // START
        check(!in_frame, "a START inside a frame");
        in_frame = 1'b1; bitcnt = 0; nbytes = 0; mine = 1'b0;
      end else if (scl && scl_d && !sda_d && sda && in_frame) begin   // STOP
        check(bitcnt == 1, "a STOP on a byte boundary");   // (its own SCL rise counted one)
        in_frame = 1'b0; frames++;
        if (fr[0] == {7'h74, 1'b0}) begin
          check(nbytes == 2, "the switch takes one byte");
          mux = fr[1]; passes++;
        end else begin
          check(fr[0] == {7'h39, 1'b0}, $sformatf("a write to the ADV7511 (address byte %02x)", fr[0]));
          check(nbytes == 3, "a register and a value");
          check(mux == 8'h20, "the switch on channel 5 first");
          regs[fr[1]] = fr[2]; reg_set[fr[1]] = 1'b1;
        end
      end else if (scl && scl_d && sda != sda_d) begin
        check(1'b0, "SDA moves while SCL is high");
      end
      if (scl && !scl_d && in_frame) begin                     // a bit
        if (bitcnt < 8) begin sh = {sh[6:0], sda}; bitcnt++; end
        else begin
          if (nbytes < 3) fr[nbytes] = sh;
          if (nbytes == 0) mine = sh == {7'h74, 1'b0} || sh == {7'h39, 1'b0};
          nbytes++; bitcnt = 0;
        end
      end
      // the acknowledge: SDA low through the ninth clock
      if (!scl && scl_d)
        slave_sda = !(in_frame && bitcnt == 8 &&
                      (nbytes == 0 ? (sh == {7'h74, 1'b0} || sh == {7'h39, 1'b0}) : mine));
    end
  end
  /* verilator lint_on BLKSEQ */

  initial begin
    rst = 1'b1;
    repeat (10) @(posedge clk);
    #1 rst = 1'b0;
    begin
      int guard;
      guard = 0;
      while (!done && guard < 2_000_000) begin @(posedge clk); guard++; end
    end
    check(done, "a pass ends");
    check(!nack, "every byte acknowledged");
    check(frames == 17, $sformatf("%0d writes in a pass", frames));
    check(reg_set[8'h41] && regs[8'h41] == 8'h10, "powered up");
    check(reg_set[8'hD6] && regs[8'hD6][7:6] == 2'b11, "hot plug detect overridden");
    check(reg_set[8'h15] && regs[8'h15] == 8'h00, "input: RGB 4:4:4, separate syncs");
    check(reg_set[8'h16] && regs[8'h16][7] == 1'b0 && regs[8'h16][0] == 1'b0, "output: RGB 4:4:4");
    check(reg_set[8'hAF] && regs[8'hAF][1] == 1'b0, "DVI");
    check(reg_set[8'h98] && reg_set[8'h9A] && reg_set[8'h9C] && reg_set[8'h9D] && reg_set[8'hA2] &&
          reg_set[8'hA3] && reg_set[8'hE0] && reg_set[8'hF9], "the fixed registers written");
    check(regs[8'h98] == 8'h03 && regs[8'h9A][7:5] == 3'b111 && regs[8'h9C] == 8'h30 &&
          regs[8'h9D][1:0] == 2'b01 && regs[8'hA2] == 8'hA4 && regs[8'hA3] == 8'hA4 &&
          regs[8'hE0] == 8'hD0 && regs[8'hF9] == 8'h00, "with the values the guide gives");
    begin
      int guard;
      guard = 0;
      while (passes < 3 && guard < 4_000_000) begin @(posedge clk); guard++; end
    end
    check(passes == 3, "the pass is repeated");
    check(e_done && e_nack, "an empty bus: done, nack");
    tb_done("tb_adv7511_init");
  end

endmodule
