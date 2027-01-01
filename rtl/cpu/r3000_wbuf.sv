// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/r3000_wbuf.sv, differs from 181dfb2 (MANIFEST).
// Write buffer of up to DEPTH entries (R2020, R3020, R3220). Every store
// is queued here in one cycle unless the buffer is full, and drained in
// order to memory, one write per request. Each queued entry's word address
// is also held in flops and compared with two read addresses under a mask
// (m_hit, r_hit: some entry lies in the masked block), as the R2020's match
// logic does, so a cached read can go ahead of the writes that miss it.
// empty is CpCond0, which wbflush loops on. A bus error on a drained write
// is reported to the board, never to the CPU. depth, held while the buffer
// is in use, limits the entries used to 1..DEPTH (0 or more than DEPTH:
// all).
`default_nettype none

module r3000_wbuf #(
  parameter int DEPTH = 4,
  parameter bit FWD   = 1'b1        // see ce_lutram
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic        rst_n,
  input  logic [3:0]  depth,
  input  logic        push,
  input  logic [31:2] push_addr,
  input  logic [3:0]  push_be,
  input  logic [31:0] push_data,
  output logic        full,
  output logic        empty,
  input  logic [31:2] m_addr,
  input  logic [31:2] m_mask,
  output logic        m_hit,
  input  logic [31:2] r_addr,
  input  logic [31:2] r_mask,
  output logic        r_hit,
  // drain, held from wr_req until wr_ack
  output logic        wr_req,
  output logic [31:2] wr_addr,
  output logic [3:0]  wr_be,
  output logic [31:0] wr_data,
  input  logic        wr_ack,
  input  logic        wr_berr,
  output logic        berr       // one cycle per failed write
);

  localparam int AW = $clog2(DEPTH);
  localparam int W  = 66;   // {addr, be, data}

  // Justification: (reg-a) the queued writes; the head read is registered
  // (ram_q), and a push into the slot read next is forwarded (fwd_*), so
  // the read never depends on read-during-write behaviour.
  logic [W-1:0]  q_rd, ram_q, fwd_w;
  logic          fwd_q;
  logic [AW-1:0] wp, rp, wp_d, rp_d;
  logic [AW:0]   count;
  logic          pop;
  logic [AW:0]   lim;

  assign lim   = (depth == 4'd0 || depth > 4'(DEPTH)) ? DEPTH[AW:0] : depth[AW:0];
  assign full  = count == lim;
  assign empty = count == '0;
  assign pop   = wr_req && wr_ack;

  always_comb begin
    wp_d = wp;
    rp_d = rp;
    if (!rst_n) begin
      wp_d = '0;
      rp_d = '0;
    end else begin
      if (push) wp_d = (wp == AW'(DEPTH - 1)) ? '0 : wp + 1'b1;
      if (pop)  rp_d = (rp == AW'(DEPTH - 1)) ? '0 : rp + 1'b1;
    end
  end

  ce_lutram #(.AW(AW), .W(W), .R(1), .B(1), .FWD(FWD)) u_q (
    .clk, .en, .we(push), .waddr(wp), .wdata({push_addr, push_be, push_data}), .raddr(rp_d), .q(q_rd));

  always_ff @(posedge clk) if (en) ram_q <= q_rd;

  always_ff @(posedge clk) if (en) begin
    fwd_q <= push && wp == rp_d;
    fwd_w <= {push_addr, push_be, push_data};
  end

  always_ff @(posedge clk) if (en) begin
    wp <= wp_d;
    rp <= rp_d;
    if (!rst_n) count <= '0;
    else        count <= count + (AW+1)'(push) - (AW+1)'(pop);
  end

  // Justification: (reg-a) word address and valid of each slot, for the
  // read compares; the queued data stays in u_q.
  logic [31:2]    a [DEPTH];
  logic [DEPTH-1:0] v;

  always_ff @(posedge clk) if (en) begin
    if (push) a[wp] <= push_addr;
  end

  always_ff @(posedge clk) if (en) begin
    for (int i = 0; i < DEPTH; i++) begin
      if (!rst_n)                       v[i] <= 1'b0;
      else if (push && wp == AW'(i))    v[i] <= 1'b1;
      else if (pop && rp == AW'(i))     v[i] <= 1'b0;
    end
  end

  always_comb begin
    m_hit = 1'b0;
    r_hit = 1'b0;
    for (int i = 0; i < DEPTH; i++) begin
      if (v[i] && ((a[i] ^ m_addr) & m_mask) == '0) m_hit = 1'b1;
      if (v[i] && ((a[i] ^ r_addr) & r_mask) == '0) r_hit = 1'b1;
    end
  end

  assign wr_req = !empty;
  assign {wr_addr, wr_be, wr_data} = fwd_q ? fwd_w : ram_q;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) berr <= 1'b0;
    else        berr <= pop && wr_berr;
  end

endmodule
