// SPDX-License-Identifier: GPL-2.0-or-later
//
// litedram_boot: the DDR3 port of the machine while a LiteDRAM core is not
// yet initialised, so that the machine's own CPU can initialise it. It sits
// on the Avalon port between ddram_arb and mig_avl_bridge (the open flow's
// board top, SS20_LITEDRAM), in the machine's clock.
//
// Until the hand-over it answers the port itself. In core byte addresses
// (ss20_ddr_pkg: what memctl puts on the port for a physical address):
//
//   the PROM area (0x1D00_0000 up)   a ROM: the start-up program (ROM_FILE),
//                                    which the CPU fetches in boot mode
//   0x0000_0000 .. 64 KB             a RAM: its data and its stack
//   0x00F0_0000 .. 64 KB             LiteDRAM's control registers, 32 bits
//                                    each, through its Wishbone port (in its
//                                    own clock): the program's CSR_BASE
//   0x00F1_0000                      this block's register (32 bits): bit 0
//                                    opens the DDR3 window, bit 1 asks for
//                                    the hand-over
//   0x0100_0000 up to the PROM area  the DDR3 itself, through to the bridge,
//                                    once the window is open (the memory
//                                    test that ends the initialisation)
//   anything else                    reads 0, writes are dropped (the
//                                    machine's memory clear, the PROM
//                                    download, the Ethernet's mailbox)
//
// One transaction at a time, single or burst, reads answered in order; a
// command is decided on in the cycle it is taken (see below). A
// doubleword is big-endian (byte 0 in bits 63:56): a register at an address
// with bit 2 clear is in bits 63:32 of its doubleword, with bit 2 set in
// bits 31:0, and its byte lanes are the byte enables in the same order.
//
// When the program asks for the hand-over (req_o), the board top holds the
// machine in reset and raises pass_i; at the next moment the port is idle
// this block becomes a wire (pass_o) for good: a CPU_RESET does not undo
// the initialisation. The top then sends the PROM again, which now goes
// into the DDR3, and the machine starts as on the MIG build.

module litedram_boot #(
  parameter     ROM_FILE = "ddrinit.mem",     // 64-bit words for $readmemh
  parameter int ROM_AW   = 13,                // 2**ROM_AW doublewords: 64 KB
  parameter int RAM_AW   = 13
)(
  input  logic         clk,
  input  logic         rst,                   // power-up only

  // the machine's side (ddram_arb's slave port)
  output logic         s_waitrequest,
  input  logic [7:0]   s_burstcount,
  input  logic [28:0]  s_address,
  input  logic         s_read,
  input  logic         s_write,
  input  logic [63:0]  s_writedata,
  input  logic [7:0]   s_byteenable,
  output logic [63:0]  s_readdata,
  output logic         s_readdatavalid,

  // the DDR3's side (mig_avl_bridge)
  input  logic         m_waitrequest,
  output logic [7:0]   m_burstcount,
  output logic [28:0]  m_address,
  output logic         m_read,
  output logic         m_write,
  output logic [63:0]  m_writedata,
  output logic [7:0]   m_byteenable,
  input  logic [63:0]  m_readdata,
  input  logic         m_readdatavalid,

  output logic         req_o,                 // the program asks for the hand-over
  input  logic         pass_i,                // the top: hand over (machine in reset)
  output logic         pass_o,                // handed over: the port goes through

  // LiteDRAM's control port (Wishbone, 32 bits, word addresses)
  input  logic         wb_clk,
  input  logic         wb_rst,
  output logic [29:0]  wb_adr,
  output logic [31:0]  wb_dat_w,
  output logic [3:0]   wb_sel,
  output logic         wb_cyc,
  output logic         wb_stb,
  output logic         wb_we,
  input  logic [31:0]  wb_dat_r,
  input  logic         wb_ack,
  input  logic         wb_err
);

  // ---------------------------------------------------------- decoding --
  typedef enum logic [2:0] {R_ZERO, R_ROM, R_RAM, R_CSR, R_CTL, R_DDR} region_t;

  logic open_q;                               // the DDR3 window

  // the region of an Avalon word address, and its doubleword index (p[28:3])
  /* verilator lint_off UNUSEDSIGNAL */   // (pw[12:0]: within a region)
  function automatic region_t region_of(input logic [28:0] a, input logic open);
    logic [25:0] pw;
    pw = {~a[25:17], a[16:0]};
    if (a[28:26] != 3'b001)                     return R_ZERO;   // below the window
    if (pw[25:16] == 10'h3A0)                   return pw[15:ROM_AW] == '0 ? R_ROM : R_ZERO;
    if (pw[25:RAM_AW] == '0)                    return R_RAM;
    if (pw[25:13] == 13'h0F0)                   return R_CSR;
    if (pw[25:13] == 13'h0F1)                   return R_CTL;
    if (pw[25:21] != 5'd0 && pw[25:21] < 5'h1D) return open ? R_DDR : R_ZERO;
    return R_ZERO;
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  // ------------------------------------------------------- the memories --
  logic [63:0]       rom [2**ROM_AW];
  initial $readmemh(ROM_FILE, rom);
  logic [ROM_AW-1:0] rom_a;
  logic [63:0]       rom_q;
  always_ff @(posedge clk) rom_q <= rom[rom_a];

  // (written here rather than with rtl/lib/ram_sdp_be, whose template is
  // Quartus's: at this depth Vivado spends most of an hour elaborating it;
  // this is the byte-write template of Xilinx's synthesis guide)
  logic [RAM_AW-1:0] ram_ra, ram_wa;
  logic              ram_we;
  logic [63:0]       ram_q;
  logic [63:0]       ram [2**RAM_AW];
  always_ff @(posedge clk) begin
    for (int b = 0; b < 8; b++)
      if (ram_we && s_byteenable[b]) ram[ram_wa][8*b +: 8] <= s_writedata[8*b +: 8];
    ram_q <= ram[ram_ra];
  end

  // ---------------------------------------- the Wishbone, across clocks --
  // A request is its fields held still and a toggle; the other side runs
  // the cycle, keeps the data and toggles back.
  logic        wq_t, wa_t;                    // request (clk), answer (wb_clk)
  logic [13:0] wq_adr;                        // word within the 64 KB
  logic        wq_we;
  logic [31:0] wq_dat, wa_dat;
  logic [3:0]  wq_sel;
  (* ASYNC_REG = "TRUE" *) logic [1:0] wa_s;  // the answer's toggle in clk
  (* ASYNC_REG = "TRUE" *) logic [1:0] wq_s;  // the request's in wb_clk
  logic        wb_seen;
  logic        wb_done;                       // (clk) the request has been answered
  always_ff @(posedge clk) wa_s <= rst ? 2'b00 : {wa_s[0], wa_t};
  assign wb_done = wa_s[1] == wq_t;

  always_ff @(posedge wb_clk) begin
    wq_s <= {wq_s[0], wq_t};
    if (wb_rst) begin
      wb_cyc <= 1'b0; wb_stb <= 1'b0; wa_t <= 1'b0; wb_seen <= 1'b0;
    end else if (wb_cyc) begin
      if (wb_ack || wb_err) begin
        wb_cyc <= 1'b0; wb_stb <= 1'b0;
        wa_dat <= wb_err ? 32'hFFFF_FFFF : wb_dat_r;
        wa_t   <= wb_seen;
      end
    end else if (wq_s[1] != wb_seen) begin
      wb_seen <= wq_s[1];
      wb_cyc <= 1'b1; wb_stb <= 1'b1;
    end
  end
  assign wb_adr   = {16'd0, wq_adr};
  assign wb_we    = wq_we;
  assign wb_dat_w = wq_dat;
  assign wb_sel   = wq_sel;

  // ------------------------------------------------- the transactions --
  // A command is decided on in the cycle it is taken: an arbiter in front
  // (ddram_arb) may present another master's command in any cycle in which
  // this one holds waitrequest, so nothing is latched before it is taken.
  // A read is taken at once and its beats follow (the next command waits);
  // a write is taken at once (a register's is posted: its Wishbone cycles
  // run afterwards, and the next command waits for them); a DDR3-window
  // command goes to the bridge in the same cycle. Only the later beats of a
  // write burst, during which the arbiter holds its grant, are taken in
  // states of their own.
  typedef enum logic [2:0] {S_IDLE, S_FWDR, S_FWDW, S_RSET, S_RBEAT, S_RWAIT, S_WBEAT, S_CSRW} state_t;
  state_t      st;
  region_t     rg;                            // the transaction's region
  logic        pass_q;
  logic [28:0] a_q;                           // the current beat's word address
  logic [7:0]  n_q, cnt;                      // beats in the transaction, beats done
  logic        half;                          // CSR read: 0 the high word, 1 the low
  logic [1:0]  wph;                           // CSR write: 0 high word, 1 low word, 2 done, 3 next beat
  logic [63:0] wd_q;                          // CSR write: the beat taken
  logic [7:0]  be_q;
  logic        wb_busy;                       // a Wishbone request outstanding
  logic        wb_idle;
  logic [31:0] hi_q;                          // CSR read: the high word
  logic        ctl_req;
  logic [63:0] beat_d;
  logic        beat_v;

  assign wb_idle = !wb_busy && wb_done;

  logic [7:0] n_in;
  assign n_in = s_burstcount == 8'd0 ? 8'd1 : s_burstcount;

  // the command presented now
  region_t rg_now;
  assign rg_now = region_of(s_address, open_q);

  // the doubleword index of the current beat, and of the presented command
  /* verilator lint_off UNUSEDSIGNAL */   // (bits 25:13: the region, decoded elsewhere)
  logic [25:0] pw_q, pw_s;
  /* verilator lint_on UNUSEDSIGNAL */
  assign pw_q = {~a_q[25:17], a_q[16:0]};
  assign pw_s = {~s_address[25:17], s_address[16:0]};

  assign pass_o = pass_q;
  assign req_o  = ctl_req;

  // what IDLE does with the presented command
  logic idle_cmd, take_local, take_csrw, route;
  assign idle_cmd   = !pass_q && st == S_IDLE && !pass_i && (s_read || s_write);
  assign route      = idle_cmd && rg_now == R_DDR;
  assign take_csrw  = idle_cmd && !route && s_write && rg_now == R_CSR && wb_idle;
  assign take_local = idle_cmd && !route && !(s_write && rg_now == R_CSR) && !(s_read && !wb_idle);

  // the port
  always_comb begin
    m_burstcount = s_burstcount; m_address = s_address; m_writedata = s_writedata;
    m_byteenable = s_byteenable; m_read = 1'b0; m_write = 1'b0;
    s_waitrequest = 1'b1; s_readdata = beat_d; s_readdatavalid = beat_v;
    if (pass_q) begin
      m_read = s_read; m_write = s_write;
      s_waitrequest = m_waitrequest; s_readdata = m_readdata; s_readdatavalid = m_readdatavalid;
    end else begin
      if (route) begin
        m_read = s_read; m_write = s_write;
        s_waitrequest = m_waitrequest;
      end
      if (take_local || take_csrw) s_waitrequest = 1'b0;
      if (st == S_FWDR) begin s_readdata = m_readdata; s_readdatavalid = m_readdatavalid; end
      if (st == S_FWDW) begin m_write = s_write; s_waitrequest = m_waitrequest; end
      if (st == S_WBEAT && s_write) s_waitrequest = 1'b0;
      if (st == S_CSRW && wph == 2'd3 && s_write && wb_idle) s_waitrequest = 1'b0;
    end
  end

  assign rom_a  = pw_q[ROM_AW-1:0];
  assign ram_ra = pw_q[RAM_AW-1:0];
  // a RAM write: the first beat as it is taken in IDLE, the rest in S_WBEAT
  assign ram_wa = st == S_IDLE ? pw_s[RAM_AW-1:0] : pw_q[RAM_AW-1:0];
  assign ram_we = (take_local && s_write && rg_now == R_RAM) || (st == S_WBEAT && s_write && rg == R_RAM);

  // the block's register, written by a first beat or a later one
  logic ctl_wr;
  assign ctl_wr = ((take_local && rg_now == R_CTL) || (st == S_WBEAT && rg == R_CTL)) && s_write && s_byteenable[4];

  always_ff @(posedge clk) begin
    beat_v <= 1'b0;
    if (rst) begin
      st <= S_IDLE; pass_q <= 1'b0; open_q <= 1'b0; ctl_req <= 1'b0;
      wq_t <= 1'b0; wb_busy <= 1'b0; half <= 1'b0; wph <= 2'd0; cnt <= '0; n_q <= 8'd1;
      rg <= R_ZERO; a_q <= '0;
    end else if (!pass_q) begin
      if (wb_busy && wb_done) wb_busy <= 1'b0;
      if (ctl_wr) begin open_q <= s_writedata[32]; ctl_req <= s_writedata[33]; end
      case (st)
        S_IDLE: begin
          if (pass_i) pass_q <= 1'b1;         // (idle: nothing is half-done)
          else if (route && !m_waitrequest) begin
            n_q <= n_in; cnt <= 8'd1;
            if (s_read) begin cnt <= '0; st <= S_FWDR; end
            else if (n_in != 8'd1) st <= S_FWDW;
          end else if (take_local || take_csrw) begin
            rg <= rg_now; n_q <= n_in; half <= 1'b0;
            if (s_read) begin
              a_q <= s_address; cnt <= '0; st <= S_RSET;
            end else if (take_csrw) begin
              a_q <= s_address; cnt <= '0; wph <= 2'd0;
              wd_q <= s_writedata; be_q <= s_byteenable; st <= S_CSRW;
            end else begin                    // RAM, the register, or nothing: written now
              a_q <= s_address + 29'd1; cnt <= 8'd1;
              if (n_in != 8'd1) st <= S_WBEAT;
            end
          end
        end

        S_FWDR: if (m_readdatavalid) begin
          cnt <= cnt + 8'd1;
          if (cnt + 8'd1 == n_q) st <= S_IDLE;
        end

        S_FWDW: if (s_write && !m_waitrequest) begin
          cnt <= cnt + 8'd1;
          if (cnt + 8'd1 == n_q) st <= S_IDLE;
        end

        S_RSET: st <= S_RBEAT;                // (the memories read this beat's word now)

        S_RBEAT: begin
          case (rg)
            R_ROM: begin beat_d <= rom_q; beat_v <= 1'b1; end
            R_RAM: begin beat_d <= ram_q; beat_v <= 1'b1; end
            R_CTL: begin beat_d <= {29'd0, pass_q, ctl_req, open_q, 32'd0}; beat_v <= 1'b1; end
            R_CSR: begin
              wq_adr <= {pw_q[12:0], 1'b0}; wq_we <= 1'b0; wq_sel <= 4'hF;
              wq_t <= !wq_t; wb_busy <= 1'b1; half <= 1'b0;
              st <= S_RWAIT;
            end
            default: begin beat_d <= '0; beat_v <= 1'b1; end
          endcase
          if (rg != R_CSR) begin
            cnt <= cnt + 8'd1;
            a_q <= a_q + 29'd1;
            st <= cnt + 8'd1 == n_q ? S_IDLE : S_RSET;
          end
        end

        S_RWAIT: begin                        // a CSR read beat: two words
          if (wb_idle) begin
            if (!half) begin
              hi_q <= wa_dat;
              wq_adr <= {pw_q[12:0], 1'b1}; wq_t <= !wq_t; wb_busy <= 1'b1; half <= 1'b1;
            end else begin
              beat_d <= {hi_q, wa_dat}; beat_v <= 1'b1;
              cnt <= cnt + 8'd1; a_q <= a_q + 29'd1; half <= 1'b0;
              st <= cnt + 8'd1 == n_q ? S_IDLE : S_RBEAT;
            end
          end
        end

        S_WBEAT: if (s_write) begin           // a local write burst's later beats
          cnt <= cnt + 8'd1; a_q <= a_q + 29'd1;
          if (cnt + 8'd1 == n_q) st <= S_IDLE;
        end

        S_CSRW: begin                         // a register write beat, taken already
          case (wph)
            2'd0: if (wb_idle) begin
              if (be_q[7:4] != 4'd0) begin
                wq_adr <= {pw_q[12:0], 1'b0}; wq_we <= 1'b1; wq_sel <= be_q[7:4];
                wq_dat <= wd_q[63:32]; wq_t <= !wq_t; wb_busy <= 1'b1;
              end
              wph <= 2'd1;
            end
            2'd1: if (wb_idle) begin
              if (be_q[3:0] != 4'd0) begin
                wq_adr <= {pw_q[12:0], 1'b1}; wq_we <= 1'b1; wq_sel <= be_q[3:0];
                wq_dat <= wd_q[31:0]; wq_t <= !wq_t; wb_busy <= 1'b1;
              end
              wph <= 2'd2;
            end
            2'd2: begin                       // (the last word may still be going out)
              cnt <= cnt + 8'd1; a_q <= a_q + 29'd1;
              if (cnt + 8'd1 == n_q) st <= S_IDLE;
              else wph <= 2'd3;
            end
            default: if (s_write && wb_idle) begin   // the burst's next beat, taken now
              wd_q <= s_writedata; be_q <= s_byteenable; wph <= 2'd0;
            end
          endcase
        end

        default: st <= S_IDLE;
      endcase
    end
  end

endmodule
