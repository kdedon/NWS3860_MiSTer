// The distances between clock enables that NWS3860.sdc relies on, checked at
// the registers that use them, on every clock from power-up.
//   0 R3000 ce to ce              2 or more clocks
//   1 68030 ce to ce              4
//   2 68030 ce to ce_f            2
//   3 68030 ce_f to ce or ce_f    2
//   4 SCC enable                  2
//   5 pr_* steady over the clock before a ce clock
//   6 R3000 side registers change only after a ce clock
//   7 machine reset at least 250 clocks long, from the first lock on
//   8 68030 cache: no entry valid when its reset ends, reset 8 ce or longer;
//     from the first lock on
//   9 SCC registers change only after its enable
//  10 the registers at the write pins of the R3000's MLABs change only after a ce clock
`default_nettype none
`define U u_top
`define C u_top.u_core
`define I u_top.u_core.u_iop
module ce_watch (input wire clk, input wire quiet);
  localparam int N = 11;
  int err [N], mn [N], n [N];             // failures, least distance, times checked
  initial for (int i = 0; i < N; i++) begin err[i] = 0; mn[i] = 999; n[i] = 0; end

  task automatic chk(input int k, input bit ok, input int d);
    n[k]++;
    if (d < mn[k]) mn[k] = d;
    if (!ok) begin
      err[k]++;
      if (!quiet) $display("[%0t] check %0d failed, %0d", $time, k, d);
    end
  endtask

  int since_c = 999, since_i = 999, since_f = 999, since_s = 999, low = 0, rst_ce = 0, nclk = 0;
  logic locked = 1'b0, c_q = 1'b1, s_q = 1'b1, run_q = 1'b0, rst_q = 1'b1;
  logic [33:0] pr_q;
  // a sample of the registers behind the two-clock paths
  wire [139:0] rside = {tb_ce.`U.ce_rst_n, tb_ce.`C.u_cpu_io.ce_run, tb_ce.`U.u_bce.ce_rcnt, tb_ce.`C.bus_req,
                        tb_ce.`C.bus_paddr, tb_ce.`C.bus_wdata, tb_ce.`C.bus_be, tb_ce.`C.tr_pc, tb_ce.`C.tr_cause};
  wire [21:0]  sside = {tb_ce.`C.u_scc.c_rdata, tb_ce.`C.u_scc.c_go, tb_ce.`C.u_scc.c_ch, tb_ce.`C.u_scc.c_reg,
                        tb_ce.`C.u_scc.c_wd};
  `define W(x) tb_ce.`C.u_r3000.x.w_v, tb_ce.`C.u_r3000.x.w_addr, tb_ce.`C.u_r3000.x.w_data
  wire [341:0] wside = 342'({`W(u_cpu.u_rf.u_mem), `W(u_cpu.u_d_col), `W(u_cpu.u_wbuf.u_q), `W(u_fpu.u_fgr.u_a),
                             `W(u_fpu.u_fgr.u_b), `W(u_fpu.u_fgr.u_c)});
  logic [341:0] wside_q;
  logic [139:0] rside_q;
  logic [21:0]  sside_q;
  function automatic bit any_valid();
    any_valid = 1'b0;
    for (int i = 0; i < 16; i++)
      any_valid |= |tb_ce.`I.u_cpu.memsys.icache.valid[i] || |tb_ce.`I.u_cpu.memsys.dcache.valid[i];
  endfunction

  always @(negedge clk) begin             // values are settled here
    nclk <= nclk + 1;
    if (tb_ce.`C.u_r3000.en) begin
      chk(0, since_c >= 2, since_c);
      chk(5, {tb_ce.`U.u_bce.pr_ack, tb_ce.`U.u_bce.pr_last, tb_ce.`U.u_bce.pr_rdata} === pr_q || nclk < 2, 2);
    end
    if (nclk > 2 && rside !== rside_q) chk(6, c_q, 0);
    if (nclk > 2 && wside !== wside_q) chk(10, c_q, 0);
    if (nclk > 2 && sside !== sside_q) chk(9, s_q, 0);
    if (tb_ce.`I.u_cpu.ce) begin
      chk(1, since_i >= 4, since_i);
      chk(3, since_f >= 2, since_f);
      rst_ce <= tb_ce.`I.u_cpu.rst ? rst_ce + 1 : 0;
    end
    if (tb_ce.`I.u_cpu.ce_f) begin
      chk(2, since_i >= 2, since_i);
      chk(3, since_f >= 2, since_f);
    end
    if (tb_ce.`C.u_scc.u_cha.ce) chk(4, since_s >= 2, since_s);
    if (tb_ce.`U.por_n) locked <= 1'b1;
    if (locked && rst_q && !tb_ce.`I.u_cpu.rst) chk(8, !any_valid() && rst_ce >= 8, rst_ce);
    low <= tb_ce.`U.ce_rst_n ? 0 : low + 1;
    if (locked && tb_ce.`U.ce_rst_n && !run_q) chk(7, low >= 250, low);

    since_c <= tb_ce.`C.u_r3000.en ? 1 : since_c + 1;
    since_i <= tb_ce.`I.u_cpu.ce ? 1 : since_i + 1;
    since_f <= tb_ce.`I.u_cpu.ce_f ? 1 : since_f + 1;
    since_s <= tb_ce.`C.u_scc.u_cha.ce ? 1 : since_s + 1;
    c_q <= tb_ce.`C.u_r3000.en;
    s_q <= tb_ce.`C.u_scc.u_cha.ce;
    run_q <= tb_ce.`U.ce_rst_n;
    rst_q <= tb_ce.`I.u_cpu.rst;
    pr_q <= {tb_ce.`U.u_bce.pr_ack, tb_ce.`U.u_bce.pr_last, tb_ce.`U.u_bce.pr_rdata};
    rside_q <= rside; wside_q <= wside; sside_q <= sside;
  end
endmodule
`default_nettype wire
