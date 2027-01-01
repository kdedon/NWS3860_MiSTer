// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/r3000_biu.sv, differs from 181dfb2 (MANIFEST).
// Bus interface: one transaction at a time. Requesters in priority order:
//   w  write buffer drain
//   m  memory stage: uncached load or D-cache refill
//   r  decode stage: I-cache refill
//   f  fetch stage: uncached fetch
// Reads start only when nothing is entering the write buffer. A refill (a
// cached read) goes ahead of the queued writes unless one of them lies in
// its block (wb_mhit, wb_rhit): then it waits until the buffer is empty, as
// a DECstation's R2020/R3220 board logic delays a read whose address
// matches a buffered write. Uncached reads and fetches wait until the
// buffer is empty, so I/O reads follow every earlier write; so does every
// read with wb_order. Otherwise the drain has the bus. A faulting fetch (f_fault, user mode to
// kernel space) completes at once with f_berr and f_flt, without a bus
// cycle. The memory-stage result is held until that
// stage advances; the fetch and refill results are held, tagged with their
// address, until fetch advances; the fetch stage compares the tag.
//
// A refill reads the aligned block of IREFILL / DREFILL words around the
// miss in one burst and writes each word into its cache as it is acked
// (cw_*). The requester restarts after the whole block, with the word it
// asked for. A bus error ends the burst: the words before it stay in the
// cache and the access reports the error. Uncached reads and writes are
// one word. refill1, held while the CPU runs, makes every refill one word.
//
//  clk      |  1  |  2  |  3  | ... |  n  | n+1 |
//  bus_req  | ___/~~~~~~~~~~~~~~~~~~~~~~~~\_____|
//  bus_ack  | _____________/~~~\_/~~~\_/~~~\___ |   last on the final word
//  cw_we    | _____________/~~~\_/~~~\_/~~~\___ |
//  *_have   | _____________________________/~~~ |
`default_nettype none

module r3000_biu #(
  parameter int IREFILL = 1,        // words per refill: 1, 2, 4 or 8
  parameter int DREFILL = 1
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic        rst_n,
  input  logic        refill1,      // refills are one word
  input  logic        f_adv,
  input  logic        m_adv,
  input  logic        f_req,
  input  logic [31:2] f_addr,
  input  logic        f_fault,
  input  logic        f_have,       // f_got and f_tag match the fetch address
  output logic        f_got,
  output logic [31:2] f_tag,
  output logic [31:0] f_data,
  output logic        f_berr,
  output logic        f_flt,        // f_got is a faulting fetch
  input  logic        r_req,
  input  logic [31:2] r_addr,
  output logic        r_have,
  output logic [31:0] r_data,
  output logic        r_berr,
  input  logic        m_req,
  input  logic        m_cached,
  input  logic [31:2] m_addr,
  input  logic [3:0]  m_be,
  output logic        m_have,
  output logic [31:0] m_data,
  output logic        m_berr,
  input  logic        wb_order,     // every read waits for the buffer to drain
  input  logic        wb_push,
  output logic [31:2] wb_mmask,     // refill block masks for the buffer's compares
  output logic [31:2] wb_rmask,
  input  logic        wb_mhit,      // a queued write lies in the m / r refill block
  input  logic        wb_rhit,
  input  logic        wr_req,
  input  logic [31:2] wr_addr,
  input  logic [3:0]  wr_be,
  input  logic [31:0] wr_data,
  output logic        wr_ack,
  output logic        refilling,    // a refill burst is on the bus
  output logic        cw_i,         // refill word for the I-side cache
  output logic        cw_d,         // refill word for the D-side cache
  output logic [31:2] cw_addr,
  output logic [31:0] cw_data,
  output logic        bus_req,
  output logic        bus_we,
  output logic [31:2] bus_paddr,
  output logic [3:0]  bus_be,
  output logic [31:0] bus_wdata,
  output logic [5:0]  bus_burst,
  output logic        bus_ifetch,
  output logic        bus_cached,
  input  logic        bus_ack,
  input  logic        bus_last,
  input  logic [31:0] bus_rdata,
  input  logic        bus_berr
);

  typedef enum logic [1:0] {SRC_M, SRC_R, SRC_F, SRC_W} src_e;

  logic        start_w, rd_ok, start_m, start_r, start_f, done, fill, beat_ok, f_fill, f_fake;
  logic        m_pend, r_pend, f_pend, m_pass, r_pass;
  logic        r_got;
  logic [31:2] r_tag, want, beat, s_addr;
  logic [31:0] got_q, word;
  src_e        src;

  assign r_have  = r_got && r_tag == r_addr;
  assign m_pend  = m_req && !m_have;
  assign r_pend  = r_req && !r_have;
  assign f_pend  = f_req && !f_have;
  assign m_pass  = !wr_req || (m_cached && !wb_order && !wb_mhit);
  assign r_pass  = !wr_req || (!wb_order && !wb_rhit);
  assign rd_ok   = !bus_req && !wb_push;
  assign start_m = rd_ok && m_pend && m_pass;
  assign start_r = rd_ok && !m_pend && r_pend && r_pass;
  assign start_f = rd_ok && !m_pend && !r_pend && f_pend && !wr_req;
  assign start_w = !bus_req && wr_req && !start_m && !start_r && !start_f;
  assign done    = bus_req && bus_ack && (bus_last || bus_berr);
  assign wr_ack  = done && src == SRC_W;
  assign f_fill  = done && src == SRC_F;
  assign f_fake  = f_fault && !f_have && !f_fill;

  // Justification: (reg-a) refill burst on the bus, steers the cache writes.
  // beat: address of the word the next ack carries. want: the word asked for.
  always_ff @(posedge clk) if (en) begin
    if (!rst_n) fill <= 1'b0;
    else if (start_w || start_m || start_r || start_f) fill <= (start_m && m_cached) || start_r;
  end

  assign refilling = bus_req && fill;
  assign beat_ok   = bus_req && bus_ack && !bus_berr;
  assign cw_i      = beat_ok && fill && src == SRC_R;
  assign cw_d      = beat_ok && fill && src == SRC_M;
  assign cw_addr   = beat;
  assign cw_data   = bus_rdata;
  assign word      = beat == want ? bus_rdata : got_q;

  always_ff @(posedge clk) if (en) begin
    if (start_w || start_m || start_r || start_f) beat <= s_addr;
    else if (bus_req && bus_ack)                  beat <= beat + 30'd1;
  end

  always_ff @(posedge clk) if (en) begin
    if (beat_ok && beat == want) got_q <= bus_rdata;
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n)                            bus_req <= 1'b0;
    else if (done)                         bus_req <= 1'b0;
    else if (start_w || start_m || start_r || start_f) bus_req <= 1'b1;
  end

  localparam logic [29:0] DMASK = ~(30'(DREFILL) - 30'd1);
  localparam logic [29:0] IMASK = ~(30'(IREFILL) - 30'd1);
  logic [29:0] dmask, imask;
  logic [5:0]  dwords, iwords;
  assign dmask  = refill1 ? '1 : DMASK;
  assign imask  = refill1 ? '1 : IMASK;
  assign dwords = refill1 ? 6'd1 : 6'(DREFILL);
  assign wb_mmask = dmask;
  assign wb_rmask = imask;
  assign iwords = refill1 ? 6'd1 : 6'(IREFILL);

  // first word of the transaction: the block base for a refill
  always_comb begin
    if (start_w)                  s_addr = wr_addr;
    else if (start_m && m_cached) s_addr = m_addr & dmask;
    else if (start_m)             s_addr = m_addr;
    else if (start_r)             s_addr = r_addr & imask;
    else                          s_addr = f_addr;
  end

  always_ff @(posedge clk) if (en) begin
    if (start_w || start_m || start_r || start_f) begin
      bus_paddr  <= s_addr;
      bus_we     <= start_w;
      bus_burst  <= (start_m && m_cached) ? dwords : start_r ? iwords : 6'd1;
      bus_be     <= start_w ? wr_be : (start_m && !m_cached) ? m_be : 4'b1111;
      bus_wdata  <= start_w ? wr_data : 32'd0;
      bus_ifetch <= !start_w && !start_m;
      bus_cached <= start_m ? m_cached : start_r;
      src        <= start_w ? SRC_W : start_m ? SRC_M : start_r ? SRC_R : SRC_F;
      want       <= start_w ? wr_addr : start_m ? m_addr : start_r ? r_addr : f_addr;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || f_adv)      f_got <= 1'b0;
    else if (f_fill || f_fake) f_got <= 1'b1;
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || f_adv)           r_got <= 1'b0;
    else if (done && src == SRC_R) r_got <= 1'b1;
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || m_adv)           m_have <= 1'b0;
    else if (done && src == SRC_M) m_have <= 1'b1;
  end

  always_ff @(posedge clk) if (en) begin
    if (f_fill) begin
      f_tag  <= want;
      f_data <= word;
      f_berr <= bus_berr;
      f_flt  <= 1'b0;
    end else if (f_fake) begin
      f_tag  <= f_addr;
      f_data <= 32'd0;
      f_berr <= 1'b1;
      f_flt  <= 1'b1;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (done && src == SRC_R) begin
      r_tag  <= want;
      r_data <= word;
      r_berr <= bus_berr;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (done && src == SRC_M) begin
      m_data <= word;
      m_berr <= bus_berr;
    end
  end

endmodule
