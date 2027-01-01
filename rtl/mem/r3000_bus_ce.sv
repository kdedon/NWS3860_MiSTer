// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/mem/r3000_bus_ce.sv, differs from 181dfb2 (MANIFEST).
// Board memory port (stepped by the machine clock enable ce) to the SDRAM
// port (every clock), one clock domain.
//
//   ce side               |  every clock
//   s_req, payload -------+--------------------------------> m_req, m_bus_*
//   s_ack <---------------+-- pr_* <-- word[8] <------------ m_ack (each word)
//   ce_rcnt --------------+-->
//
// The requester holds s_req and the payload until the last ack; they go to
// the SDRAM port as they are, and m_req follows s_req at once, not at the
// next ce clock. Every word the SDRAM port acks goes into an 8-entry buffer
// with its last flag (bursts are at most 8 words, so it never overruns).
// The word at the head of the buffer, or the word being acked when the
// buffer has none, is presented in pr_*, which loads on every clock except
// the one before a ce clock (ce_next): a word that
// arrives in the middle of a ce period is taken at the next ce clock, and
// pr_* still holds for two clocks before each ce clock. The ce side takes
// the presented word on a ce clock with s_take (ce_rcnt), and pr_* moves
// past it on that same clock.
//
// Registers named ce_* step only with ce, and pr_* change only on clocks
// that ce_next leaves free: paths from either into the board's registers
// have two clocks. Everything else here runs every clock, and paths into
// or out of it have one.
//
// Reset only with the board: a transaction, once requested, runs to its
// last ack (kn01_bus finishes one the CPU drops by being reset).
`default_nettype none

module r3000_bus_ce #(
  parameter int unsigned PA_HI = 26     // top bit of the word address
) (
  input  logic        clk,
  input  logic        ce,
  input  logic        ce_next,     // ce is high on the next clock
  input  logic        rst_n,       // changes only with ce
  input  logic        s_req,       // held until the last ack
  input  logic        s_take,      // s_ack is taken on this ce clock
  input  logic        s_we,
  input  logic [PA_HI:2] s_paddr,
  input  logic [3:0]  s_be,
  input  logic [31:0] s_wdata,
  input  logic [5:0]  s_burst,     // read words, 1..8 (0 counts as 1)
  output logic        s_ack,       // one ce period per word
  output logic        s_last,
  output logic [31:0] s_rdata,

  input  logic        m_ready,
  output logic        m_req,
  output logic        m_we,
  output logic [PA_HI:2] m_paddr,
  output logic [3:0]  m_be,
  output logic [31:0] m_wdata,
  output logic [5:0]  m_burst,
  input  logic        m_ack,
  input  logic        m_last,
  input  logic [31:0] m_rdata
);

  // Justification: (reg-d) ce_rcnt: words taken by the ce side.
  logic [3:0]  ce_rcnt;
  // Justification: (reg-d) words acked by the SDRAM port, not yet taken;
  // m_done: the SDRAM port has acked the last word and s_req is still up;
  // pr_*: the head word, presented to the ce side.
  logic [32:0] word [8];   // {last, data}
  logic [3:0]  wcnt_q, rnext;
  logic        direct;
  logic        m_done, pr_ack, pr_last;
  logic [31:0] pr_rdata;

  assign m_req = s_req && m_ready && !m_done;

  // ------------------------------------------------------------- ce side
  always_ff @(posedge clk) if (ce) begin
    if (!rst_n)      ce_rcnt <= 4'd0;
    else if (pr_ack && s_take) ce_rcnt <= ce_rcnt + 4'd1;
  end

  assign s_ack   = pr_ack;
  assign s_last  = pr_last;
  assign s_rdata = pr_rdata;

  // ---------------------------------------------------------- every clock
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      m_done <= 1'b0;
      wcnt_q <= 4'd0;
    end else begin
      if (!s_req)                         m_done <= 1'b0;
      else if (m_req && m_ack && m_last)  m_done <= 1'b1;
      if (m_req && m_ack) wcnt_q <= wcnt_q + 4'd1;
    end
  end

  // reset, so that it stays flops and its read stays in pr_rdata
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int k = 0; k < 8; k++) word[k] <= '0;
    end else if (m_req && m_ack) begin
      word[wcnt_q[2:0]] <= {m_last, m_rdata};
    end
  end

  // the head word after this clock's take
  assign rnext = ce_rcnt + {3'd0, ce && pr_ack && s_take};

  // a word acked now that is the next one presented goes there directly
  assign direct = wcnt_q == rnext;

  // reset too only on a clock ce_next leaves free: rst_n holds for many
  // clocks, and ce_next is never high on two in a row
  always_ff @(posedge clk) if (!ce_next) begin
    if (!rst_n) pr_ack <= 1'b0;
    else        pr_ack <= !direct || (m_req && m_ack);
  end

  always_ff @(posedge clk) if (!ce_next) {pr_last, pr_rdata} <= direct ? {m_last, m_rdata} : word[rnext[2:0]];

  assign m_we    = s_we;
  assign m_paddr = s_paddr;
  assign m_be    = s_be;
  assign m_wdata = s_wdata;
  assign m_burst = s_burst;

endmodule
`default_nettype wire
