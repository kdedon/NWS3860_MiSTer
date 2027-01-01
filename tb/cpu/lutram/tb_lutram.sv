// Reads soon after a write: FGR, register file, color table and write buffer
// against plain arrays, with a random clock enable. Counts each case, and fails
// if one never came. +spaced: the enable never comes on two clocks running,
// and with +ce_lutram_garbage an MLAB word is random while it is being written.
`default_nettype none
module tb_lutram;
  parameter int DEPTH = 4;
  localparam int NG = 9, NC = 6;
  string gname [NG] = '{"FGR single", "FGR double, both halves", "FGR one half, pair read", "register file port a",
    "register file port b", "color table", "write buffer", "write buffer, last slot", "write buffer, first after last"};
  string cname [NC] = '{"next clock", "one clock stopped", "200 or more stopped", "two writes running", "cancelled write shown", "after a cancelled write"};

  logic clk = 1'b0;
  always #5 clk = !clk;
  logic en = 1'b0, rst_n = 1'b0;

  logic [2:0] we_e, we_o;
  logic [3:0] wa [3];
  logic [31:0] de [2], dd [2], dc;
  logic [3:0] rs, rt;
  logic [31:0] rs_e, rs_o, rt_e, rt_o;
  r3010_fgr u_fgr (.clk, .en, .we_e, .we_o, .waddr_a(wa[0]), .waddr_b(wa[1]), .waddr_c(wa[2]),
    .wdata_ae(de[0]), .wdata_ao(dd[0]), .wdata_be(de[1]), .wdata_bo(dd[1]), .wdata_c(dc),
    .raddr_s(rs), .raddr_t(rt), .rs_e, .rs_o, .rt_e, .rt_o);
  logic [31:0] me [16], mo [16];

  logic we; logic [4:0] w, ra, rb; logic [31:0] d, qa, qb, mr [32];
  r3000_regfile u_rf (.clk, .en, .we, .waddr(w), .wdata(d), .raddr_a(ra), .rdata_a(qa), .raddr_b(rb), .rdata_b(qb));

  logic cwe; logic [4:0] cw, cr, cd, cq, mc [32];
  ce_lutram #(.AW(5), .W(5), .R(1), .B(1)) u_col (.clk, .en, .we(cwe), .waddr(cw), .wdata(cd), .raddr(cr), .q(cq));

  logic push, full, empty, wr_req, wr_ack; logic [31:2] pa, wr_addr; logic [3:0] pb, wr_be; logic [31:0] pd, wr_data;
  /* verilator lint_off PINCONNECTEMPTY */
  r3000_wbuf #(.DEPTH(DEPTH)) u_wb (.clk, .en, .rst_n, .depth(4'd0), .push, .push_addr(pa), .push_be(pb),
    .push_data(pd), .full, .empty, .m_addr('0), .m_mask('0), .m_hit(), .r_addr('0), .r_mask('0), .r_hit(),
    .wr_req, .wr_addr, .wr_be, .wr_data, .wr_ack, .wr_berr(1'b0), .berr());
  /* verilator lint_on PINCONNECTEMPTY */
  logic [65:0] fifo [$];
  int slot = 0;
  logic [65:0] mq [8];
  logic [7:0]  written = '0;

  longint hit [NG][NC], miss [NG][NC], other = 0, reads = 0, rst_land = 0;
  int low = 0, stop = 0, seed, n, bad = 0;
  // the last write of each group, on the enabled clock before this one
  logic lv [NG], lsame [NG], cv [NG];
  int   la [NG], ca [NG];
  logic spaced;

  // a read of entry a by group g; x: it differs; t: a write to ta is shown but not enabled
  task automatic rd(input int g, input int a, input logic x, input logic t, input int ta);
    int c [$];
    c.delete();
    if (lv[g] && la[g] == a) begin
      if (low == 0) c.push_back(0);
      if (low == 1) c.push_back(1);
      if (low >= 200) c.push_back(2);
      if (lsame[g]) c.push_back(3);
      if (t && ta == a) c.push_back(4);
    end
    if (cv[g] && ca[g] == a) c.push_back(5);
    if (x && c.size() == 0) other++;
    foreach (c[i]) begin hit[g][c[i]]++; if (x) miss[g][c[i]]++; end
    reads++;
  endtask
  // an enabled clock: write (v) to a, or a shown and not written
  task automatic wr(input int g, input logic v, input int a);
    cv[g] = !v && lv[g] && la[g] == a; ca[g] = a;
    lsame[g] = v && lv[g] && la[g] == a;
    lv[g] = v; la[g] = a;
  endtask

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("n=%d", n)) n = 400000;
    void'($urandom(seed));
    spaced = $test$plusargs("spaced") != 0;
    foreach (lv[g]) begin lv[g] = 1'b0; lsame[g] = 1'b0; cv[g] = 1'b0; la[g] = 0; ca[g] = 0; end
    foreach (hit[g, c]) begin hit[g][c] = 0; miss[g][c] = 0; end
    for (int i = 0; i < n; i++) begin
      @(negedge clk);
      if (stop > 0) stop--;
      else if (i > 100) case ($urandom_range(60))
        0: stop = $urandom_range(200, 400);
        1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15: stop = 1;
        default: ;
      endcase
      en = stop == 0 && !(spaced && low == 0 && i > 0);
      rst_n = i > 2 && (i < 100 || $urandom_range(300) != 0);
      // few entries, so that the same one comes again soon
      foreach (wa[p]) wa[p] = 4'($urandom_range(2) * 5);
      rs = 4'($urandom_range(2) * 5); rt = 4'($urandom_range(2) * 5);
      we_e = 3'($urandom); we_o = 3'($urandom);
      for (int p = 1; p < 3; p++) for (int k = 0; k < p; k++) if (wa[p] == wa[k]) begin we_e[p] &= !we_e[k]; we_o[p] &= !we_o[k]; end
      {de[0], de[1], dd[0], dd[1], dc, d, pd} = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
      w = 5'($urandom_range(1, 3) * 9); ra = 5'($urandom_range(1, 3) * 9); rb = 5'($urandom_range(1, 3) * 9); we = 1'($urandom);
      cw = 5'($urandom_range(2) * 11); cr = 5'($urandom_range(2) * 11); cd = 5'($urandom); cwe = 1'($urandom);
      if (i < 100) begin       // fill
        en = 1'b1; we_e = 3'b001; we_o = 3'b001; wa[0] = 4'(i); we = 1'b1; w = 5'(i); cwe = 1'b1; cw = 5'(i);
        if (spaced) en = !i[0];
        if (spaced) begin wa[0] = 4'(i / 2); w = 5'(i / 2); cw = 5'(i / 2); end
      end
      pa = 30'($urandom); pb = 4'($urandom);
      #1 push = !full && 1'($urandom); wr_ack = wr_req && $urandom_range(2) != 0;
      #3;
      if (en && i >= 100) begin
        automatic logic xse = rs_e !== me[rs], xso = rs_o !== mo[rs], xte = rt_e !== me[rt], xto = rt_o !== mo[rt];
        rd(0, int'(rs), xse, !we_e[2], int'(wa[2])); rd(0, int'(rt), xte, !we_e[2], int'(wa[2]));
        rd(1, int'(rs), xse || xso, !we_e[0] && !we_o[0], int'(wa[0])); rd(1, int'(rt), xte || xto, !we_e[0] && !we_o[0], int'(wa[0]));
        rd(2, int'(rs), xse || xso, !we_e[1] && !we_o[1], int'(wa[1])); rd(2, int'(rt), xte || xto, !we_e[1] && !we_o[1], int'(wa[1]));
        // the register file passes a write on the same clock itself
        rd(3, int'(ra), qa !== (we && w == ra ? d : mr[ra]), !we, int'(w)); rd(4, int'(rb), qb !== (we && w == rb ? d : mr[rb]), !we, int'(w));
        rd(5, int'(cr), cq !== mc[cr], !cwe, int'(cw));
        if (wr_req !== (fifo.size() != 0) || empty !== (fifo.size() == 0) || full !== (fifo.size() == DEPTH)) other++;
        if (wr_req && {wr_addr, wr_be, wr_data} !== fifo[0]) other++;
        // the word read for the next clock, unless it is the one pushed now
        if (written[u_wb.rp_d] && !(push && u_wb.wp == u_wb.rp_d)) begin
          automatic logic x = u_wb.q_rd !== mq[u_wb.rp_d];
          automatic int s = int'(u_wb.rp_d);
          rd(6, s, x, 1'b0, 0);
          if (s == DEPTH - 1) rd(7, s, x, 1'b0, 0);
          if (s == 0) rd(8, s, x, 1'b0, 0);
        end
        if (!rst_n && (lv[0] || lv[3] || lv[5] || lv[6])) rst_land++;
      end
      @(posedge clk);
      if (en) begin
        automatic int ps = (slot + fifo.size()) % DEPTH;
        // single: port C, one register; double: port A; half: port B
        wr(0, we_e[2], int'(wa[2])); wr(1, we_e[0] && we_o[0], int'(wa[0])); wr(2, we_e[1] != we_o[1], int'(wa[1]));
        wr(3, we, int'(w)); wr(4, we, int'(w)); wr(5, cwe, int'(cw));
        for (int g = 6; g < 9; g++) wr(g, push, ps);
        for (int p = 0; p < 3; p++) begin
          if (we_e[p]) me[wa[p]] <= p == 2 ? dc : de[p[0]];
          if (we_o[p]) mo[wa[p]] <= p == 2 ? dc : dd[p[0]];
        end
        if (we) mr[w] <= d;
        if (cwe) mc[cw] <= cd;
        if (push) begin mq[ps] <= {pa, pb, pd}; written[ps] <= 1'b1; end
        if (!rst_n) begin fifo.delete(); slot = 0; end
        else begin
          if (wr_ack) begin void'(fifo.pop_front()); slot = (slot + 1) % DEPTH; end
          if (push) fifo.push_back({pa, pb, pd});
        end
        low = 0;
      end else low++;
    end
    if (other != 0) bad++;
    foreach (hit[g, c]) begin
      // the write buffer does not write a slot twice running, and shows the next one
      automatic logic none = (g >= 6 && c >= 3) || (spaced && c == 0);
      if (miss[g][c] != 0 || (hit[g][c] == 0 && !none)) bad++;
      if (!none || hit[g][c] != 0) $display("%-32s %-26s %8d reads %8d wrong", gname[g], cname[c], hit[g][c], miss[g][c]);
    end
    $display("%-32s %-26s %8d times", "reset", "while a write lands", rst_land);
    if (rst_land == 0) bad++;
    $display("%s ce_lutram users, write buffer %0d deep, seed %0d: %0d reads, %0d wrong elsewhere", bad == 0 ? "PASS" : "FAIL",
             DEPTH, seed, reads, other);
    $finish;
  end
endmodule
