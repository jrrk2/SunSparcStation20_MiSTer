// SPDX-License-Identifier: GPL-2.0-or-later
//
// tb_vc707_eth: the hardware stand-in for Main against the real client of
// the mailbox: rtl/mister/eth_hps.sv and vc707_eth share a memory through
// rtl/mister/ddram_arb.sv (random waits, a read latency), as they share
// the DDR3 on the board. The bench plays the LANCE on eth_hps's ports and
// the MAC on vc707_eth's streams:
//  - frames the LANCE sends (short, odd, full size, several in a row) come
//    out of the transmit stream byte for byte, once each;
//  - with the link down they are taken from the ring and not sent;
//  - frames from the MAC reach the LANCE if they are for it: its address,
//    broadcast, a multicast group whose LADRF bit is set (the index
//    vc707_eth computes must be the LANCE's), not another station's and
//    not a group whose bit is clear;
//  - a burst longer than the LANCE takes at once is all delivered, in order;
//  - after eth_hps starts again (a new GEN) both directions still work.

module tb_vc707_eth;
  import tb_pkg::*;

  logic clk;
  initial clk = 0;
  always #8.333 clk = ~clk;

  logic rst, hps_rst, link;

  // ----------------------------------------------------------- eth_hps --
  logic        tx_push, tx_stp, tx_enp, tx_fifordy, tx_busy;
  logic [1:0]  tx_be;
  logic [15:0] tx_d, rx_d;
  logic [11:0] tx_len, rx_len;
  logic        rx_pop, rx_deof, rx_fifordy, rx_crcok, rx_eof, rx_prom;
  logic [47:0] rx_padr;
  logic [63:0] rx_ladrf;

  logic        h_wait, h_rd, h_wr, h_rdv, e_wait, e_rd, e_wr, e_rdv;
  logic [28:0] h_addr, e_addr;
  logic [63:0] h_wd, h_q, e_wd, e_q;
  logic [7:0]  h_be, h_bc, e_be, e_bc;

  eth_hps #(.CLK_HZ(5_000_000), .SIMU(1'b1)) u_hps (
    .clk, .rst(hps_rst), .ena(1'b1),
    .tx_push, .tx_stp, .tx_be, .tx_d, .tx_enp, .tx_len, .tx_crcgen(1'b1), .tx_clr(1'b0),
    .tx_fifordy, .tx_busy,
    .rx_pop, .rx_clr(1'b0), .rx_d, .rx_deof, .rx_fifordy, .rx_len, .rx_crcok, .rx_eof,
    .rx_lpbk(1'b0), .rx_prom, .rx_padr, .rx_ladrf,
    .avl_waitrequest(h_wait), .avl_address(h_addr), .avl_read(h_rd), .avl_write(h_wr),
    .avl_writedata(h_wd), .avl_byteenable(h_be), .avl_burstcount(h_bc), .avl_readdata(h_q),
    .avl_readdatavalid(h_rdv));

  // ---------------------------------------------------------- vc707_eth --
  logic       t_valid, t_last, r_valid, r_last, r_ready, tx_frame, rx_frame;
  logic [7:0] t_data, r_data;

  vc707_eth dut (
    .clk, .rst, .link_i(link),
    .tx_valid_o(t_valid), .tx_data_o(t_data), .tx_last_o(t_last), .tx_room_i(1'b1),
    .rx_valid_i(r_valid), .rx_data_i(r_data), .rx_last_i(r_last), .rx_ready_o(r_ready),
    .tx_frame_o(tx_frame), .rx_frame_o(rx_frame),
    .avl_waitrequest(e_wait), .avl_address(e_addr), .avl_read(e_rd), .avl_write(e_wr),
    .avl_writedata(e_wd), .avl_byteenable(e_be), .avl_burstcount(e_bc), .avl_readdata(e_q),
    .avl_readdatavalid(e_rdv));

  // ------------------------------------------------- the shared memory --
  logic        s_wait, s_rd, s_wr, s_rdv;
  logic [28:0] s_addr;
  logic [63:0] s_wd, s_q;
  logic [7:0]  s_be, s_bc;

  ddram_arb u_arb (
    .clk, .reset(rst),
    .m0_waitrequest(h_wait), .m0_burstcount(h_bc), .m0_address(h_addr), .m0_read(h_rd), .m0_write(h_wr),
    .m0_writedata(h_wd), .m0_byteenable(h_be), .m0_readdata(h_q), .m0_readdatavalid(h_rdv),
    .m1_waitrequest(e_wait), .m1_burstcount(e_bc), .m1_address(e_addr), .m1_read(e_rd), .m1_write(e_wr),
    .m1_writedata(e_wd), .m1_byteenable(e_be), .m1_readdata(e_q), .m1_readdatavalid(e_rdv),
    .s_waitrequest(s_wait), .s_burstcount(s_bc), .s_address(s_addr), .s_read(s_rd), .s_write(s_wr),
    .s_writedata(s_wd), .s_byteenable(s_be), .s_readdata(s_q), .s_readdatavalid(s_rdv));

  localparam int BASE = 32'h1FF0_0000 / 8;
  /* verilator lint_off BLKSEQ */
  logic [63:0] mb [8192];
  int          rq_idx [$];
  int          rq_due [$];
  int          cyc, n_bad;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    s_rdv <= 1'b0;
    if (rq_due.size() != 0 && rq_due[0] <= cyc) begin
      s_rdv <= 1'b1; s_q <= mb[rq_idx.pop_front()]; void'(rq_due.pop_front());
    end
    if ((s_rd || s_wr) && !s_wait) begin
      int idx;
      idx = int'(s_addr) - BASE;
      if (idx < 0 || idx >= 8192 || s_bc != 8'd1) n_bad++;
      else if (s_wr) begin
        for (int b = 0; b < 8; b++) if (s_be[b]) mb[idx][8*b +: 8] = s_wd[8*b +: 8];
      end else begin
        rq_idx.push_back(idx); rq_due.push_back(cyc + 3 + int'($urandom_range(0, 5)));
      end
    end
    s_wait <= $urandom_range(0, 3) == 0;
  end

  // ------------------------------------------------------------ the MAC --
  // what vc707_eth sends, frame by frame
  logic [7:0] txf [64][2048];
  int         txf_len [64];
  int         tx_n, tx_pos;
  always @(posedge clk) begin
    if (rst) begin tx_n = 0; tx_pos = 0; end
    else if (t_valid) begin
      if (tx_pos < 2048) txf[tx_n % 64][tx_pos] = t_data;
      tx_pos++;
      if (t_last) begin txf_len[tx_n % 64] = tx_pos; tx_n++; tx_pos = 0; end
    end
  end
  // what the MAC has received: bytes shown before they are taken, as
  // pkt_fifo shows them (registered: the byte after the one taken)
  logic [8:0] macm [65536];
  int         mac_w, mac_r;
  wire  [31:0] mac_rn = mac_r + ((r_valid && r_ready) ? 1 : 0);
  always @(posedge clk) begin
    if (rst) begin mac_r <= 0; r_valid <= 1'b0; end
    else begin
      mac_r   <= mac_rn;
      r_valid <= mac_rn != mac_w;
      r_data  <= macm[mac_rn[15:0]][7:0];
      r_last  <= macm[mac_rn[15:0]][8];
    end
  end

  // ---------------------------------------------------------- the LANCE --
  logic [7:0] rxf [64][2048];
  int         rxf_len [64];
  int         rx_n, rx_w;
  always @(posedge clk) begin
    if (rst) begin rx_n = 0; rx_w = 0; end
    else if (rx_pop && rx_fifordy) begin
      rxf[rx_n % 64][2 * rx_w] = rx_d[15:8];
      rxf[rx_n % 64][2 * rx_w + 1] = rx_d[7:0];
      rx_w++;
      if (rx_deof) begin rxf_len[rx_n % 64] = int'(rx_len); rx_n++; rx_w = 0; end
    end
    rx_pop <= $urandom_range(0, 2) != 0;
  end
  /* verilator lint_on BLKSEQ */

  typedef logic [7:0] frame_t [2048];

  function automatic void make(input logic [47:0] dst, input int len, input int seed, output frame_t f);
    for (int i = 0; i < 2048; i++) f[i] = 8'(seed * 31 + i * 7 + (i >> 5));
    for (int i = 0; i < 6; i++) f[i] = dst[8*i +: 8];        // dst[7:0] the first byte on the wire
  endfunction

  // the LANCE's index of a group address, worked out the long way
  function automatic logic [5:0] ladrf_index(input logic [47:0] dst);
    logic [31:0] c;
    c = '1;
    for (int i = 0; i < 48; i++) c = (c >> 1) ^ ((c[0] ^ dst[i]) ? 32'hEDB8_8320 : 32'h0);
    return c[31:26];
  endfunction

  task automatic lance_send(input frame_t f, input int len);
    int guard;
    guard = 0;
    while (tx_busy && guard < 200000) begin @(posedge clk); guard++; end
    #1 tx_len = 12'(len); tx_enp = 1'b1;
    for (int i = 0; i < len; i += 2) begin
      tx_push = 1'b1; tx_stp = i == 0; tx_d = {f[i], f[i+1]}; tx_be = {1'b1, i + 1 < len};
      @(posedge clk); #1;
    end
    tx_push = 1'b0; tx_stp = 1'b0;
    repeat (3) @(posedge clk);
    guard = 0;
    while (tx_busy && guard < 200000) begin @(posedge clk); guard++; end
    check(!tx_busy, "the LANCE's frame left");
    #1 tx_enp = 1'b0; tx_len = '0;
  endtask

  task automatic expect_tx(input int n, input frame_t f, input int len, input string what);
    int guard, bad;
    guard = 0;
    while (tx_n <= n && guard < 200000) begin @(posedge clk); guard++; end
    check(tx_n > n, {what, ": sent"});
    if (tx_n > n) begin
      bad = 0;
      for (int i = 0; i < len; i++) if (txf[n % 64][i] !== f[i]) bad++;
      check(txf_len[n % 64] == len && bad == 0,
            $sformatf("%s: %0d bytes (expected %0d), %0d differ", what, txf_len[n % 64], len, bad));
    end
  endtask

  // a frame of len bytes, FCS included, from the MAC
  task automatic mac_recv(input frame_t f, input int len);
    for (int i = 0; i < len; i++) macm[(mac_w + i) % 65536] = {i == len - 1, f[i]};
    @(posedge clk); #1 mac_w = mac_w + len;
  endtask

  task automatic expect_rx(input int n, input frame_t f, input int len, input string what);
    int guard, bad;
    guard = 0;
    while (rx_n <= n && guard < 2_000_000) begin @(posedge clk); guard++; end
    check(rx_n > n, {what, ": received"});
    if (rx_n > n) begin
      bad = 0;
      for (int i = 0; i < len; i++) if (rxf[n % 64][i] !== f[i]) bad++;
      check(rxf_len[n % 64] == len && bad == 0,
            $sformatf("%s: %0d bytes (expected %0d), %0d differ", what, rxf_len[n % 64], len, bad));
    end
  endtask

  localparam logic [47:0] PADR  = 48'h5634_1220_0008;        // 08:00:20:12:34:56
  localparam logic [47:0] OTHER = 48'h0605_0403_0200;
  localparam logic [47:0] GROUP = 48'h0100_005E_0001;        // 01:00:5e:00:00:01
  localparam logic [47:0] GRP2  = 48'h1234_005E_0001;

  frame_t f, g;

  initial begin
    rst = 1'b1; hps_rst = 1'b1; link = 1'b1; cyc = 0; n_bad = 0; mac_w = 0;
    tx_push = 1'b0; tx_stp = 1'b0; tx_enp = 1'b0; tx_be = '0; tx_d = '0; tx_len = '0;
    rx_prom = 1'b0; rx_padr = PADR; rx_ladrf = '0;
    s_rdv = 1'b0; s_wait = 1'b1;
    for (int i = 0; i < 8192; i++) mb[i] = {$urandom, $urandom};   // whatever the DDR held
    repeat (10) @(posedge clk);
    #1 rst = 1'b0;
    repeat (2000) @(posedge clk);            // vc707_eth looks before there is a mailbox
    #1 hps_rst = 1'b0;
    repeat (2000) @(posedge clk);

    // ---- from the machine
    make(48'hFFFF_FFFF_FFFF, 60, 1, f);   lance_send(f, 60);   expect_tx(0, f, 60, "a 60-byte frame");
    make(OTHER, 61, 2, f);                lance_send(f, 61);   expect_tx(1, f, 61, "an odd length");
    make(OTHER, 1514, 3, f);              lance_send(f, 1514); expect_tx(2, f, 1514, "a full-size frame");
    for (int k = 0; k < 12; k++) begin    // more than the ring holds, one behind the other
      make(OTHER, 64 + 9 * k, 10 + k, f); lance_send(f, 64 + 9 * k);
    end
    for (int k = 0; k < 12; k++) begin
      make(OTHER, 64 + 9 * k, 10 + k, f); expect_tx(3 + k, f, 64 + 9 * k, $sformatf("frame %0d of a run", k));
    end
    // the link down: taken, not sent
    link = 1'b0;
    make(OTHER, 100, 40, f); lance_send(f, 100);
    repeat (3000) @(posedge clk);
    check(tx_n == 15, "nothing sent with the link down");
    link = 1'b1;
    make(OTHER, 101, 41, f); lance_send(f, 101); expect_tx(15, f, 101, "the link up again");

    // ---- to the machine
    make(PADR, 64, 50, f);               mac_recv(f, 64);   expect_rx(0, f, 64, "a frame to the station");
    make(48'hFFFF_FFFF_FFFF, 1518, 51, f); mac_recv(f, 1518); expect_rx(1, f, 1518, "a full-size broadcast");
    make(OTHER, 80, 52, f);              mac_recv(f, 80);   // another station's: not for the LANCE
    make(GROUP, 90, 53, f);              mac_recv(f, 90);   // a group not asked for
    rx_ladrf = 64'd1 << ladrf_index(GRP2);
    make(PADR, 65, 54, g);               mac_recv(g, 65);   expect_rx(2, g, 65, "after two frames not ours");
    make(GRP2, 91, 55, f);
    if (ladrf_index(GROUP) == ladrf_index(GRP2)) check(1'b0, "the bench's two groups share an index");
    mac_recv(f, 91);                     expect_rx(3, f, 91, "a group in the LADRF");
    // a burst: twenty frames at once (the RX ring holds sixteen)
    for (int k = 0; k < 20; k++) begin make(PADR, 70 + 3 * k, 60 + k, f); mac_recv(f, 70 + 3 * k); end
    for (int k = 0; k < 20; k++) begin
      make(PADR, 70 + 3 * k, 60 + k, f); expect_rx(4 + k, f, 70 + 3 * k, $sformatf("frame %0d of a burst", k));
    end

    // ---- eth_hps starts again: a new generation, the counts from zero
    #1 hps_rst = 1'b1;
    repeat (20) @(posedge clk);
    #1 hps_rst = 1'b0;
    repeat (3000) @(posedge clk);
    make(OTHER, 77, 90, f); lance_send(f, 77); expect_tx(16, f, 77, "sent after a restart");
    make(PADR, 88, 91, f);  mac_recv(f, 88);   expect_rx(24, f, 88, "received after a restart");
    repeat (3000) @(posedge clk);
    check(tx_n == 17 && rx_n == 25, $sformatf("no frame twice: %0d sent, %0d received", tx_n, rx_n));
    check(n_bad == 0, "every access inside the mailbox");
    tb_done("tb_vc707_eth");
  end

endmodule
