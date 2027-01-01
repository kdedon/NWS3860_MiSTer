// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/fit/ddr_arb.sv.
// Two masters on the framework's DDR3 port (DDRAM_*, Avalon: a command
// is held until BUSY is low; reads return in order on DOUT_READY).
//
// m0 has priority. A master's command (or write beat) is taken into a
// two-entry output stage: the port is driven from the stage's registers,
// and a master sees BUSY only while the stage's second entry is full, the
// other master has the port, or (for a read) the read queue is full; so
// DDRAM_BUSY reaches neither the masters nor the port's command lines
// through logic. Commands reach the port in the order taken. A master
// keeps the port through the beats of its write burst. Each read taken is
// queued with its master and beat count (QD deep) and its beats go to that
// master; both masters see ddr_dout. One clock (DDRAM_CLK = clk).
`default_nettype none

module ddr_arb #(
  parameter int QD = 4
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        m0_rd,
  input  logic        m0_we,
  input  logic [28:0] m0_addr,
  input  logic [7:0]  m0_burst,
  input  logic [63:0] m0_din,
  input  logic [7:0]  m0_be,
  output logic        m0_busy,
  output logic        m0_dout_ready,

  input  logic        m1_rd,
  input  logic        m1_we,
  input  logic [28:0] m1_addr,
  input  logic [7:0]  m1_burst,
  input  logic [63:0] m1_din,
  input  logic [7:0]  m1_be,
  output logic        m1_busy,
  output logic        m1_dout_ready,

  input  logic        ddr_busy,
  input  logic        ddr_dout_ready,
  output logic        ddr_rd,
  output logic        ddr_we,
  output logic [28:0] ddr_addr,
  output logic [7:0]  ddr_burstcnt,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be
);

  localparam int QW = $clog2(QD);
  localparam int CW = 1 + 1 + 29 + 8 + 64 + 8;   // rd, we, addr, burst, din, be

  // Justification: (reg-a) the port held by a master through its write
  // burst, the burst's length and the beats taken; the read queue.
  // (reg-d) the output stage: the command on the port and the one behind it.
  logic          lock, owner;
  logic [7:0]    wburst, wcnt;
  logic          q_m [QD];
  logic [7:0]    q_n [QD];
  logic [QW-1:0] q_rp, q_wp;
  logic [QW:0]   q_cnt;
  logic [1:0]    o_rw;
  logic [CW-3:0] o_pay;
  logic [CW-1:0] k_cmd;
  logic          k_v;

  logic          sel, s_rd, s_we, q_full, take, o_free;
  logic [7:0]    s_burst;
  logic [CW-1:0] s_cmd;

  assign sel     = lock ? owner : (m0_rd || m0_we) ? 1'b0 : (m1_rd || m1_we) ? 1'b1 : 1'b0;
  assign s_rd    = sel ? m1_rd : m0_rd;
  assign s_we    = sel ? m1_we : m0_we;
  assign s_burst = sel ? m1_burst : m0_burst;
  assign s_cmd   = sel ? {m1_rd, m1_we, m1_addr, m1_burst, m1_din, m1_be}
                       : {m0_rd, m0_we, m0_addr, m0_burst, m0_din, m0_be};
  assign q_full  = q_cnt == (QW + 1)'(QD);
  assign take    = ((s_rd && !q_full) || s_we) && !k_v;

  // m0 wins any clock the port is not locked to m1, so its busy leaves out
  // m1's request (it differs from sel only while m0 asks for nothing)
  assign m0_busy = (lock && owner) || k_v || (m0_rd && q_full);
  assign m1_busy = !sel || k_v || (m1_rd && q_full);

  // ------------------------------------------------------------ output stage
  assign {ddr_rd, ddr_we, ddr_addr, ddr_burstcnt, ddr_din, ddr_be} = {o_rw, o_pay};
  assign o_free = !(ddr_rd || ddr_we) || !ddr_busy;

  // the command's rd and we; the payload loads whenever the port is free,
  // and the entry behind it whenever that is empty, so that only the
  // valid bits depend on the masters' requests
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      o_rw <= 2'b00;
      k_v  <= 1'b0;
    end else if (o_free) begin
      o_rw <= k_v ? k_cmd[CW-1 -: 2] : take ? s_cmd[CW-1 -: 2] : 2'b00;
      k_v  <= 1'b0;
    end else if (take) k_v <= 1'b1;
  end

  always_ff @(posedge clk) if (o_free) o_pay <= k_v ? k_cmd[CW-3:0] : s_cmd[CW-3:0];
  always_ff @(posedge clk) if (!k_v) k_cmd <= s_cmd;

  // ------------------------------------------------------------ write bursts
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      lock  <= 1'b0;
      owner <= 1'b0;
    end else if (take && s_we) begin
      if (!lock) begin
        owner  <= sel;
        wburst <= s_burst;
        wcnt   <= 8'd1;
        lock   <= s_burst[7:1] != 7'd0;
      end else begin
        wcnt <= wcnt + 8'd1;
        lock <= wcnt + 8'd1 != wburst;
      end
    end
  end

  // ------------------------------------------------------------ read queue
  // A read taken is counted at once (q_cnt, for q_full) and written into
  // the queue a clock later from registers (t_*); its first beat comes back
  // well after it reaches the port.
  // Justification: (reg-b) the read taken, its master and beats, off the
  // path from the requests into the queue.
  logic       t_push, t_m;
  logic [7:0] t_n;
  logic       q_take, q_pop;
  assign q_take = take && s_rd;
  assign q_pop  = ddr_dout_ready && q_n[q_rp] == 8'd1;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      t_push <= 1'b0;
      q_rp   <= '0;
      q_wp   <= '0;
      q_cnt  <= '0;
    end else begin
      t_push <= q_take;
      if (t_push) q_wp <= q_wp + QW'(1);
      if (q_pop)  q_rp <= q_rp + QW'(1);
      q_cnt <= q_cnt + (QW + 1)'(q_take) - (QW + 1)'(q_pop);
    end
  end

  always_ff @(posedge clk) begin
    t_m <= sel;
    t_n <= s_burst;
  end

  always_ff @(posedge clk) begin
    if (t_push) begin
      q_m[q_wp] <= t_m;
      q_n[q_wp] <= t_n;
    end
    if (ddr_dout_ready && !q_pop) q_n[q_rp] <= q_n[q_rp] - 8'd1;
  end

  assign m0_dout_ready = ddr_dout_ready && !q_m[q_rp];
  assign m1_dout_ready = ddr_dout_ready && q_m[q_rp];

endmodule

`default_nettype wire
