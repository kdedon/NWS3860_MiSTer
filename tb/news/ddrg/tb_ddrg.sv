// A framework RESET while the DDRAM port is busy: the scan-out, the raster
// engine, the network, the NWB-512 copy and the disks behind the arbiters
// as in n38_top, the framework's terminator, and a port that checks.
// Each round: traffic, RESET, then every client must go on with the right
// data.
//   +lost=1   the port also loses reads under way at some RESETs, which
//             the guard does not cover
//   +n= rounds, +seed=
`default_nettype none

// a client with random bursts, which checks what it reads
module mst #(parameter [28:0] BASE = 0, parameter MAX = 16, SPAN = 256, REST = 60, WO = 0) (
  input  logic clk, on, busy, rdy, input logic [63:0] q,
  output logic rd, we, output logic [28:0] a, output logic [7:0] bc, output logic [63:0] d,
  output int n, bad);
  logic [63:0] sh [int];
  int t = 5, k = 0; logic wt = 0; logic [34:0] gen = 0;
  initial begin rd = 0; we = 0; a = BASE; bc = 1; n = 0; bad = 0; end
  assign d = {a + 29'(k), gen};
  always @(posedge clk) begin
    int len;
    if (wt) begin
      if (rdy) begin
        logic [28:0] x; x = a + 29'(k);
        if (q !== (sh.exists(int'(x)) ? sh[int'(x)] : {x, 35'h5_5AA5_0FF0})) begin
          bad++; if (bad < 5) $display("FAIL %m read %h: %h at %0t", x, q, $time);
        end
        k <= k + 1;
        if (k == int'(bc) - 1) begin wt <= 0; k <= 0; n++; t <= $urandom_range(0, REST); end
      end
    end else if (rd) begin
      if (!busy) begin rd <= 0; wt <= 1; k <= 0; end
    end else if (we) begin
      if (!busy) begin
        sh[int'(a) + k] = d; k <= k + 1;
        if (k == int'(bc) - 1) begin we <= 0; k <= 0; n++; t <= $urandom_range(0, REST); end
      end
    end else if (t != 0) t <= t - 1;
    else if (on) begin
      len = $urandom_range(0, 2) == 0 ? 1 : $urandom_range(1, MAX);
      a <= BASE + 29'($urandom_range(0, SPAN - len)); bc <= 8'(len); gen <= {$urandom, 3'd2}; k <= 0;
      if (WO != 0 || $urandom_range(0, 1) != 0) we <= 1; else rd <= 1;
    end
  end
endmodule

module tb_ddrg;
  localparam [28:0] FB = 29'h0610_0000, RAS = 29'h0612_0000, NET = 29'h0608_0000, MF = 29'h0618_0000, DSK = 29'h061A_0000;
  logic clk = 0, clk_pix = 0, RESET = 1, por_n = 0, go = 1;
  always #5 clk = ~clk;
  always #2 clk_pix = ~clk_pix;
  bit lost = 0;
  int errors = 0;
  logic [63:0] q;

  // ------------------------------------------- the NWB-225A: scan-out first
  logic s_rd, s_busy, s_rdy; logic [28:0] s_a; logic [7:0] s_bc;
  news_fbscan #(.BASE(FB), .BASE2(FB), .H_ACT(256), .H_FP(4), .H_SYNC(8), .H_TOT(300), .V_ACT(16), .V_FP(1), .V_SYNC(1), .V_TOT(20)) scan (
    .clk, .rst_n(por_n), .on(1'b1), .park(1'b0), .parked(), .under(), .vsync(), .alt(1'b0),
    .ddr_rd(s_rd), .ddr_addr(s_a), .ddr_burst(s_bc), .ddr_busy(s_busy), .ddr_dout_ready(s_rdy), .ddr_dout(q),
    .clk_pix, .pix(), .hs(), .vs(), .de(), .alt_pix());
  int n_v = 0; int sq [$];
  always @(posedge clk) begin
    if (s_rd && !s_busy) for (int i = 0; i < int'(s_bc); i++) sq.push_back(int'(s_a) + i);
    if (s_rdy) begin
      int x; x = sq.pop_front(); n_v++;
      if (q[63:35] !== 29'(x)) begin errors++; if (errors < 5) $display("FAIL picture %h: %h at %0t", x, q, $time); end
    end
  end
  logic r_rd, r_we, r_busy, r_rdy; logic [28:0] r_a; logic [7:0] r_bc; logic [63:0] r_d; int n_r, x_r;
  mst #(.BASE(RAS), .MAX(8), .REST(80)) ras (.clk, .on(por_n && go), .busy(r_busy), .rdy(r_rdy), .q, .rd(r_rd), .we(r_we), .a(r_a), .bc(r_bc), .d(r_d), .n(n_r), .bad(x_r));
  logic fd_rd, fd_we, fd_busy, fd_rdy; logic [28:0] fd_a; logic [7:0] fd_bc, fd_be; logic [63:0] fd_d;
  ddr_arb u_arb (.clk, .rst_n(por_n),
    .m0_rd(s_rd), .m0_we(1'b0), .m0_addr(s_a), .m0_burst(s_bc), .m0_din(64'd0), .m0_be(8'hFF), .m0_busy(s_busy), .m0_dout_ready(s_rdy),
    .m1_rd(r_rd), .m1_we(r_we), .m1_addr(r_a), .m1_burst(r_bc), .m1_din(r_d), .m1_be(8'hFF), .m1_busy(r_busy), .m1_dout_ready(r_rdy),
    .ddr_busy(fd_busy), .ddr_dout_ready(fd_rdy), .ddr_rd(fd_rd), .ddr_we(fd_we), .ddr_addr(fd_a), .ddr_burstcnt(fd_bc), .ddr_din(fd_d), .ddr_be(fd_be));

  // --------------------------- network and NWB-512 copy, then the disks
  logic n_rd, n_we, n_busy, n_rdy; logic [28:0] n_a; logic [7:0] n_bc; logic [63:0] n_d; int n_n, x_n;
  mst #(.BASE(NET), .MAX(32), .REST(200)) net (.clk, .on(por_n && go), .busy(n_busy), .rdy(n_rdy), .q, .rd(n_rd), .we(n_we), .a(n_a), .bc(n_bc), .d(n_d), .n(n_n), .bad(x_n));
  logic m_rd, m_we, m_busy, m_rdy; logic [28:0] m_a; logic [7:0] m_bc; logic [63:0] m_d; int n_m, x_m;
  mst #(.BASE(MF), .MAX(32), .REST(150), .WO(1)) mf (.clk, .on(por_n && go), .busy(m_busy), .rdy(m_rdy), .q, .rd(m_rd), .we(m_we), .a(m_a), .bc(m_bc), .d(m_d), .n(n_m), .bad(x_m));
  logic k_rd, k_we, k_busy, k_rdy; logic [28:0] k_a; logic [7:0] k_bc; logic [63:0] k_d; int n_k, x_k;
  mst #(.BASE(DSK), .MAX(64), .REST(300)) dsk (.clk, .on(por_n && go), .busy(k_busy), .rdy(k_rdy), .q, .rd(k_rd), .we(k_we), .a(k_a), .bc(k_bc), .d(k_d), .n(n_k), .bad(x_k));
  logic t_rd, t_we, t_busy, t_rdy; logic [28:0] t_a; logic [7:0] t_bc; logic [63:0] t_d;
  news_ddr_share u_share_n (.clk, .rst_n(por_n),
    .a_rd(n_rd), .a_we(n_we), .a_addr(n_a), .a_burst(n_bc), .a_din(n_d), .a_busy(n_busy), .a_dout_ready(n_rdy),
    .b_rd(1'b0), .b_we(m_we), .b_addr(m_a), .b_burst(m_bc), .b_din(m_d), .b_busy(m_busy), .b_dout_ready(m_rdy),
    .busy(t_busy), .dout_ready(t_rdy), .rd(t_rd), .we(t_we), .addr(t_a), .burst(t_bc), .din(t_d));
  logic w_rd, w_we, w_busy, w_rdy; logic [28:0] w_a; logic [7:0] w_bc; logic [63:0] w_d;
  news_ddr_share #(.OUTREG(1'b1)) u_share (.clk, .rst_n(por_n),
    .a_rd(t_rd), .a_we(t_we), .a_addr(t_a), .a_burst(t_bc), .a_din(t_d), .a_busy(t_busy), .a_dout_ready(t_rdy),
    .b_rd(k_rd), .b_we(k_we), .b_addr(k_a), .b_burst(k_bc), .b_din(k_d), .b_busy(k_busy), .b_dout_ready(k_rdy),
    .busy(w_busy), .dout_ready(w_rdy), .rd(w_rd), .we(w_we), .addr(w_a), .burst(w_bc), .din(w_d));

  // ------------------------------------------------------------ the top
  logic u_rd, u_we, u_busy, u_rdy; logic [28:0] u_a; logic [7:0] u_bc, u_be; logic [63:0] u_d;
  ddr_arb u_ddr (.clk, .rst_n(por_n),
    .m0_rd(fd_rd), .m0_we(fd_we), .m0_addr(fd_a), .m0_burst(fd_bc), .m0_din(fd_d), .m0_be(fd_be), .m0_busy(fd_busy), .m0_dout_ready(fd_rdy),
    .m1_rd(w_rd), .m1_we(w_we), .m1_addr(w_a), .m1_burst(w_bc), .m1_din(w_d), .m1_be(8'hFF), .m1_busy(w_busy), .m1_dout_ready(w_rdy),
    .ddr_busy(u_busy), .ddr_dout_ready(u_rdy), .ddr_rd(u_rd), .ddr_we(u_we), .ddr_addr(u_a), .ddr_burstcnt(u_bc), .ddr_din(u_d), .ddr_be(u_be));

  // each side sees RESET at its own clock, up to one apart
  logic p_rd, p_we, p_busy, p_rdy; logic [28:0] p_a; logic [7:0] p_bc, p_be;
  bit j0 = 0, j1 = 0; logic RESET_d = 1;
  always @(posedge clk) RESET_d <= RESET;
  wire r_term = j0 ? RESET_d : RESET, r_core = j1 ? RESET_d : RESET;
`ifdef GUARD
  news_ddr_guard guard (.clk, .rst(!por_n), .reset_in(r_core), .u_busy, .u_burstcnt(u_bc), .u_addr(u_a), .u_dout_ready(u_rdy), .u_rd, .u_be, .u_we,
    .ddr_busy(p_busy), .ddr_burstcnt(p_bc), .ddr_addr(p_a), .ddr_dout_ready(p_rdy), .ddr_rd(p_rd), .ddr_be(p_be), .ddr_we(p_we));
`else
  assign u_busy = p_busy, u_rdy = p_rdy, p_bc = u_bc, p_a = u_a, p_rd = u_rd, p_be = u_be, p_we = u_we;
  wire unused_core = r_core;
`endif

  // -------------------------------------------- the framework's end of it
  logic r0 = 1, r1 = 1;
  always @(posedge clk) begin r0 <= r_term; r1 <= r0; end
  logic f_busy, f_rd, f_we, f_rdy = 0; logic [7:0] f_bc, f_be; logic [28:0] f_a; logic [63:0] f_d, f_q = 0;
  f2sdram_safe_terminator #(64, 8) term (.clk, .rst_req_sync(r1),
    .waitrequest_master(f_busy), .burstcount_master(f_bc), .address_master(f_a), .readdata_master(f_q), .readdatavalid_master(f_rdy), .read_master(f_rd),
    .writedata_master(f_d), .byteenable_master(f_be), .write_master(f_we),
    .waitrequest_slave(p_busy), .burstcount_slave(p_bc), .address_slave(p_a), .readdata_slave(q), .readdatavalid_slave(p_rdy), .read_slave(p_rd),
    .writedata_slave(u_d), .byteenable_slave(p_be), .write_slave(p_we));

  // ------------------------------------------------------------ the port
  logic [63:0] mem [int];
  int rq_a [$], rq_n [$], lat = 0, owe = 0, wa = 0, slow = 0, n_lost = 0, n_void = 0, n_bad = 0;
  bit lose = 0;
  function automatic logic [63:0] get(int x); return mem.exists(x) ? mem[x] : {29'(x), 35'h5_5AA5_0FF0}; endfunction
  initial f_busy = 0;
  always @(posedge clk) begin
    f_busy <= slow != 0 ? 1'b1 : $urandom_range(0, 3) == 0;
    slow <= slow != 0 ? slow - 1 : $urandom_range(0, 200) == 0 ? $urandom_range(1, 40) : 0;
    f_rdy <= 0;
    if (f_we && !f_busy) begin
      logic [63:0] w; int x;
      x = owe != 0 ? wa : int'(f_a);
      w = get(x);
      for (int i = 0; i < 8; i++) if (f_be[i]) w[8*i +: 8] = f_d[8*i +: 8];
      if (f_be != 0) mem[x] = w; else n_void++;
      if (f_be != 0 && f_d[63:35] !== 29'(x)) begin n_bad++; if (n_bad < 5) $display("FAIL write at %h has %h, %0t", x, f_d, $time); end
      wa = x + 1; owe = (owe != 0 ? owe : int'(f_bc)) - 1;
    end
    if (f_rd && !f_busy) begin
      if (owe != 0) begin n_bad++; if (n_bad < 5) $display("FAIL read in an open write burst, %0t", $time); end
      rq_a.push_back(int'(f_a)); rq_n.push_back(int'(f_bc));
      if (rq_a.size() == 1) lat = $urandom_range(0, 40) == 0 ? $urandom_range(0, 1500) : $urandom_range(6, 40);
    end
    if (lose && rq_a.size() != 0) begin rq_a.delete(); rq_n.delete(); n_lost++; end
    if (rq_a.size() != 0) begin
      if (lat != 0) lat--;
      else if ($urandom_range(0, 7) != 0) begin
        f_rdy <= 1; f_q <= get(rq_a[0]); rq_a[0]++; rq_n[0]--;
        if (rq_n[0] == 0) begin void'(rq_a.pop_front()); void'(rq_n.pop_front()); lat = $urandom_range(6, 40); end
      end
    end
  end

  // ------------------------------------------------------------ the rounds
  int N = 200, seed = 1;
  bit stuck = 0;
  task clocks(int k); repeat (k) @(negedge clk); endtask
  initial begin
    void'($value$plusargs("n=%d", N)); void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
    void'($value$plusargs("lost=%d", lost));
    clocks(300); por_n = 1; clocks(500);
    RESET = 0; clocks(6000);            // the first RESET, which the terminator lets pass
    for (int r = 0; r < N && !stuck; r++) begin
      int b [5], t;
      clocks($urandom_range(0, 7) == 0 ? 20000 : $urandom_range(3000, 6000)); clocks($urandom_range(0, 50));
      j0 = bit'($urandom_range(0, 1)); j1 = bit'($urandom_range(0, 1));
      RESET = 1; lose = lost && $urandom_range(0, 1) != 0;
      clocks(6);
      if (lose) begin clocks($urandom_range(1, 30)); lose = 0; end
      clocks($urandom_range(0, 3) == 0 ? $urandom_range(4, 60) : $urandom_range(60, 9000));
      RESET = 0;
      b = '{n_v, n_r, n_n, n_m, n_k}; t = 0;
      do begin clocks(500); t++; end while (t < 100 && (n_v == b[0] || n_r == b[1] || n_n == b[2] || n_m == b[3] || n_k == b[4]));
      if (n_v == b[0] || n_r == b[1] || n_n == b[2] || n_m == b[3] || n_k == b[4]) begin
        stuck = 1; errors++;
        $display("FAIL round %0d: a client stands still: picture %0d raster %0d net %0d copy %0d disk %0d", r, n_v - b[0], n_r - b[1], n_n - b[2], n_m - b[3], n_k - b[4]);
      end
      if (errors + x_r + x_n + x_k + n_bad > 8) stuck = 1;
    end
    go = 0; clocks(5000);              // the last writes reach the port
    foreach (ras.sh[x]) if (!stuck && !ras.we && get(x) !== ras.sh[x]) begin errors++; $display("FAIL lost write %h", x); end
    foreach (dsk.sh[x]) if (!stuck && !dsk.we && get(x) !== dsk.sh[x]) begin errors++; $display("FAIL lost write %h", x); end
    foreach (net.sh[x]) if (!stuck && !net.we && get(x) !== net.sh[x]) begin errors++; $display("FAIL lost write %h", x); end
    foreach (mf.sh[x])  if (!stuck && !mf.we  && get(x) !== mf.sh[x])  begin errors++; $display("FAIL lost write %h", x); end
    $display("%0d picture words, transfers %0d raster %0d net %0d copy %0d disk; lost by the port %0d, empty beats %0d", n_v, n_r, n_n, n_m, n_k, n_lost, n_void);
    if (n_v == 0 || n_r == 0 || n_n == 0 || n_m == 0 || n_k == 0) begin errors++; $display("FAIL nothing moved"); end
    if (errors + x_r + x_n + x_k + n_bad == 0) $display("PASS ddrg"); else $display("FAILED");
    $finish;
  end
endmodule
`default_nettype wire
