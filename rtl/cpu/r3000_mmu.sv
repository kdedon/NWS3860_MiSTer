// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/r3000_mmu.sv, differs from 181dfb2 (MANIFEST).
// Address translation: 64-entry fully associative TLB behind two micro-TLBs.
//
//   fetch VPN --> I-uTLB (4) --+                        +--> uTLB fill / miss latch
//                              +--> TLB search ---------+
//   data VPN  --> D-uTLB (8) --+    8 banks x 8 rows    +--> TLBP / TLBR result
//
// Entry i lives in bank i[2:0], row i[5:3]. A search reads one row per cycle
// and compares its 8 entries; all 8 rows are always scanned so more than one
// match is seen (SR.TS) and the lowest index wins. A lookup takes 9 cycles,
// TLBR 2. Requests are served TLBP/TLBR first, then data, then fetch.
//
// The uTLBs hold entries found under the current ASID and are cleared, and a
// running search dropped, whenever the TLB or EntryHi is written. A failed
// lookup is remembered with its VPN until the requester moves on, so the
// requester sees a miss and takes the exception. A uTLB entry found by more
// than one TLB entry reports it on every hit, so SR.TS is set by the access
// that commits, not by a lookup made ahead of it.
`default_nettype none

module r3000_mmu (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic        rst_n,
  input  logic [5:0]  asid,
  // fetch: two candidate addresses, looked up in parallel; f_sel picks
  // the one fetched, for the search and the miss latch
  input  logic [1:0]       f_req,
  input  logic [1:0][19:0] f_vpn,
  input  logic             f_sel,
  input  logic             f_look,    // a fetch miss may start a search
  input  logic [19:0]      f_tag_pfn, // compared with each candidate's PFN
  output logic [1:0]       f_hit,
  output logic [1:0][19:0] f_pfn,
  output logic [1:0]       f_pfn_eq,
  output logic [1:0]       f_n,
  output logic [1:0]       f_v,
  output logic [1:0]       f_multi,
  output logic [1:0]       f_miss,
  input  logic        d_req,
  input  logic [19:0] d_vpn,
  output logic        d_hit,
  output logic [19:0] d_pfn,
  output logic        d_n,
  output logic        d_d,
  output logic        d_v,
  output logic        d_multi,
  output logic        d_miss,
  input  logic        clr_f,          // fetch moved on
  input  logic        clr_d,          // memory stage moved on
  input  logic        op_probe,       // TLBP in M
  input  logic        op_read,        // TLBR in M
  input  logic [19:0] probe_vpn,
  input  logic [5:0]  rd_idx,
  output logic        op_done,
  output logic        probe_miss,
  output logic [5:0]  probe_idx,
  output logic [31:0] rd_hi,
  output logic [31:0] rd_lo,
  input  logic        we,
  input  logic [5:0]  widx,
  input  logic [31:6] whi,
  input  logic [31:8] wlo,
  input  logic        flush,
  output logic        probe_multi
);

  // entry: VPN[49:30] ASID[29:24] PFN[23:4] N D V G
  localparam int EW = 50;

  typedef enum logic [1:0] {SRC_F, SRC_D, SRC_P, SRC_R} src_e;

  // ---------------------------------------------------------------- micro-TLBs

  typedef struct packed {
    logic        valid;
    logic [19:0] vpn;
    logic [19:0] pfn;
    logic        n, d, v;
    logic        multi;
  } utlb_t;

  utlb_t       iu [4];
  utlb_t       du [8];
  logic [1:0]  iu_ptr;
  logic [2:0]  du_ptr;
  logic [1:0]  iu_hit, iu_peq;
  logic        du_hit;
  utlb_t       iu_e [2];
  utlb_t       du_e;
  logic [3:0]  iu_tag_eq;

  // the PFN compare runs beside the VPN compare, not after it
  always_comb begin
    for (int i = 0; i < 4; i++) iu_tag_eq[i] = iu[i].pfn == f_tag_pfn;
    for (int c = 0; c < 2; c++) begin
      iu_hit[c] = 1'b0;
      iu_peq[c] = 1'b0;
      iu_e[c]   = '0;
      for (int i = 0; i < 4; i++)
        if (iu[i].valid && iu[i].vpn == f_vpn[c]) begin
          iu_hit[c] = 1'b1;
          iu_peq[c] = iu_tag_eq[i];
          iu_e[c]   = iu[i];
        end
    end
  end

  always_comb begin
    du_hit = 1'b0;
    du_e   = '0;
    for (int i = 0; i < 8; i++)
      if (du[i].valid && du[i].vpn == d_vpn) begin
        du_hit = 1'b1;
        du_e   = du[i];
      end
  end

  logic        imiss_v, dmiss_v;
  logic [19:0] imiss_vpn, dmiss_vpn;
  logic [1:0]  f_missed;
  logic        d_missed;

  always_comb begin
    for (int c = 0; c < 2; c++) begin
      f_missed[c] = imiss_v && imiss_vpn == f_vpn[c];
      f_hit[c]    = f_req[c] && iu_hit[c];
      f_pfn[c]    = iu_e[c].pfn;
      f_pfn_eq[c] = iu_peq[c];
      f_n[c]      = iu_e[c].n;
      f_v[c]      = iu_e[c].v;
      f_multi[c]  = iu_e[c].multi;
      f_miss[c]   = f_req[c] && !iu_hit[c] && f_missed[c];
    end
  end

  assign d_missed = dmiss_v && dmiss_vpn == d_vpn;
  assign d_hit  = d_req && du_hit;
  assign d_pfn  = du_e.pfn;
  assign d_n    = du_e.n;
  assign d_d    = du_e.d;
  assign d_v    = du_e.v;
  assign d_multi = du_e.multi;
  assign d_miss = d_req && !du_hit && d_missed;

  // ---------------------------------------------------------------- search

  logic        busy, op_have;
  src_e        src;
  logic [19:0] key;
  logic [2:0]  row;           // row whose data is in rdat this cycle
  logic        found, multi;
  logic [5:0]  fidx;
  logic [EW-1:0] fent;

  logic        op_req, d_need, f_need, start;
  src_e        start_src;
  logic [2:0]  rrow;
  logic [EW-1:0] rdat [8];

  assign op_req = (op_probe || op_read) && !op_have;
  assign d_need = d_req && !du_hit && !d_missed;
  assign f_need = f_look && f_req[f_sel] && !iu_hit[f_sel] && !f_missed[f_sel];
  assign start  = !busy && !flush && (op_req || d_need || f_need);

  always_comb begin
    if (op_req)      start_src = op_read ? SRC_R : SRC_P;
    else if (d_need) start_src = SRC_D;
    else             start_src = SRC_F;
  end

  always_comb begin
    if (start) rrow = (start_src == SRC_R) ? rd_idx[5:3] : 3'd0;
    else       rrow = row + 3'd1;
  end

  // One RAM per bank.
  logic [EW-1:0] wdat;
  assign wdat = {whi[31:6], wlo[31:8]};

  genvar gb;
  generate
  for (gb = 0; gb < 8; gb++) begin : g_bank
    // a row read in a cycle that writes the TLB is discarded (flush)
    ce_ram #(.AW(3), .W(EW)) u_ram (
      .clk, .en, .we(we && widx[2:0] == 3'(gb)), .waddr(widx[5:3]), .wdata(wdat),
      .raddr(rrow), .q(rdat[gb])
    );
  end
  endgenerate

  // compare the row read last cycle
  logic [7:0]    m;
  logic [2:0]    mb;
  logic          m_any, m_two;
  always_comb begin
    for (int b = 0; b < 8; b++)
      m[b] = rdat[b][49:30] == key && (rdat[b][0] || rdat[b][29:24] == asid);
    mb    = 3'd0;
    m_any = 1'b0;
    m_two = 1'b0;
    for (int b = 7; b >= 0; b--)
      if (m[b]) begin
        m_two = m_two || m_any;
        m_any = 1'b1;
        mb    = b[2:0];
      end
  end

  logic          done, fin_found, fin_multi;
  logic [5:0]    fin_idx;
  logic [EW-1:0] fin_ent;

  assign done      = busy && !flush && (src == SRC_R || row == 3'd7);
  assign fin_found = found || m_any;
  assign fin_multi = multi || m_two || (found && m_any);
  assign fin_idx   = found ? fidx : {row, mb};
  assign fin_ent   = found ? fent : rdat[mb];

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || flush) busy <= 1'b0;
    else if (start)      busy <= 1'b1;
    else if (done)       busy <= 1'b0;
  end

  always_ff @(posedge clk) if (en) begin
    if (start) begin
      src   <= start_src;
      key   <= start_src == SRC_D ? d_vpn : start_src == SRC_F ? f_vpn[f_sel] : probe_vpn;
      row   <= rrow;
      found <= 1'b0;
      multi <= 1'b0;
    end else if (busy) begin
      row <= rrow;
      if (!found && m_any) begin
        found <= 1'b1;
        fidx  <= {row, mb};
        fent  <= rdat[mb];
      end
      multi <= fin_multi;
    end
  end

  // ---------------------------------------------------------------- results

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || clr_d) op_have <= 1'b0;
    else if (done && (src == SRC_P || src == SRC_R)) op_have <= 1'b1;
  end

  always_ff @(posedge clk) if (en) begin
    if (done && src == SRC_P) begin
      probe_miss  <= !fin_found;
      probe_multi <= fin_multi;
      probe_idx  <= fin_found ? fin_idx : 6'd0;
    end
    if (done && src == SRC_R) begin
      rd_hi <= {rdat[rd_idx[2:0]][49:24], 6'd0};
      rd_lo <= {rdat[rd_idx[2:0]][23:0], 8'd0};
    end
  end

  assign op_done = op_have;

  utlb_t fill;
  always_comb begin
    fill.valid = 1'b1;
    fill.vpn   = key;
    fill.pfn   = fin_ent[23:4];
    fill.n     = fin_ent[3];
    fill.d     = fin_ent[2];
    fill.v     = fin_ent[1];
    fill.multi = fin_multi;
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || flush) begin
      for (int i = 0; i < 4; i++) iu[i].valid <= 1'b0;
      iu_ptr <= 2'd0;
    end else if (done && src == SRC_F && fin_found) begin
      iu[iu_ptr] <= fill;
      iu_ptr     <= iu_ptr + 2'd1;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || flush) begin
      for (int i = 0; i < 8; i++) du[i].valid <= 1'b0;
      du_ptr <= 3'd0;
    end else if (done && src == SRC_D && fin_found) begin
      du[du_ptr] <= fill;
      du_ptr     <= du_ptr + 3'd1;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || flush || clr_f) imiss_v <= 1'b0;
    else if (done && src == SRC_F && !fin_found) begin
      imiss_v   <= 1'b1;
      imiss_vpn <= key;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || flush || clr_d) dmiss_v <= 1'b0;
    else if (done && src == SRC_D && !fin_found) begin
      dmiss_v   <= 1'b1;
      dmiss_vpn <= key;
    end
  end

  logic unused;
  assign unused = ^{iu_e[0].valid, iu_e[0].vpn, iu_e[0].d, iu_e[1].valid, iu_e[1].vpn, iu_e[1].d,
                    du_e.valid, du_e.vpn, fin_ent[49:24], fin_ent[0]};

endmodule
