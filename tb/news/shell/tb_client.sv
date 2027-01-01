// One memory client of the bench. The bench calls its tasks; each access is
// timed from the request to its last ack, and the longest gap without an
// ack while requesting is kept. en: the clocks it steps on.
`timescale 1ns/1ps
`default_nettype none

module tb_client #(
  parameter int ID  = 0,
  parameter int GAP = 0             // steps with req low between accesses
) (
  input  wire         clk, en, rst_n,
  output logic        req, we, tas,
  output logic [26:2] addr,
  output logic [3:0]  be,
  output logic [31:0] wdata,
  output logic [3:0]  burst,
  input  wire         ack, last,
  input  wire  [31:0] rdata
);

  initial {req, we, tas, addr, be, wdata, burst} = '0;

  logic [31:0] buf8 [8];            // words of the last read
  int errors = 0;
  int n_acc = 0, n_words = 0;
  int lat_max = 0;
  longint lat_sum = 0;
  longint cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  task automatic clear_stats();
    n_acc = 0; n_words = 0; lat_max = 0; lat_sum = 0;
  endtask

  // one step: the inputs as they stand before the edge, then the edge
  logic        ack_s, last_s;
  logic [31:0] rdata_s;
  task automatic step();
    logic en_s;
    do begin
      @(negedge clk);
      en_s = en; ack_s = ack; last_s = last; rdata_s = rdata;
      @(posedge clk);
    end while (!en_s);
  endtask

  task automatic fail(input string m);
    errors++;
    if (errors < 8) $display("  client %0d @%0t: %s", ID, $time, m);
  endtask

  // call right after a step; returns right after the step that took the last word
  task automatic xfer(input logic w, input logic t, input logic [26:2] a, input logic [3:0] b,
                      input logic [31:0] d, input int n);
    int got, want, lat;
    longint t0;
    want = (w || n == 0) ? 1 : n;
    got  = 0;
    for (int i = 0; i < GAP; i++) step();
    req <= 1'b1; we <= w; tas <= t; addr <= a; be <= b; wdata <= d; burst <= 4'(n);
    t0 = cyc;
    forever begin
      step();
      if (ack_s) begin
        if (got < 8) buf8[got] = rdata_s;
        got++;
        if (last_s != (got == want)) fail($sformatf("last %0d at word %0d of %0d", last_s, got, want));
        if (last_s || got >= want) break;
      end
      if (cyc - t0 > 20000) begin fail("no ack"); $fatal(1, "hung"); end
    end
    req <= 1'b0;
    lat = int'(cyc - t0);
    n_acc++;
    n_words += want;
    lat_sum += longint'(lat);
    if (lat > lat_max) lat_max = lat;
  endtask

  // an access given up after n steps, as a client in reset does
  task automatic abandon(input logic [26:2] a, input int nb, input int n);
    for (int i = 0; i < GAP; i++) step();
    req <= 1'b1; we <= 1'b0; tas <= 1'b0; addr <= a; be <= 4'hF; burst <= 4'(nb);
    for (int i = 0; i < n; i++) step();
    req <= 1'b0;
    step();
  endtask

  // ------------------------------------------------ checked traffic
  logic [31:0] refmem [logic [26:2]];

  function automatic logic [31:0] merge(input logic [31:0] o, input logic [31:0] d, input logic [3:0] m);
    for (int i = 0; i < 4; i++) merge[8*i +: 8] = m[i] ? d[8*i +: 8] : o[8*i +: 8];
  endfunction

  task automatic wr(input logic [26:2] a, input logic [31:0] d, input logic [3:0] m);
    xfer(1'b1, 1'b0, a, m, d, 1);
    if (m == 4'hF)              refmem[a] = d;
    else if (refmem.exists(a)) refmem[a] = merge(refmem[a], d, m);
  endtask

  task automatic rd_check(input logic [26:2] a, input int n);
    xfer(1'b0, 1'b0, a, 4'hF, $urandom, n);
    for (int i = 0; i < n; i++)
      if (refmem.exists(a + 25'(i)) && buf8[i] != refmem[a + 25'(i)])
        fail($sformatf("%07h: read %08h, want %08h", {a + 25'(i), 2'b00}, buf8[i], refmem[a + 25'(i)]));
  endtask

  // fill a block, then n random accesses over it; gap: idle steps, 0 none
  task automatic traffic(input logic [26:2] base, input int size, input int n, input int bmax,
                         input int pct_wr, input int gap);
    logic [26:2] a;
    int b;
    for (int i = 0; i < size; i++) if (!refmem.exists(base + 25'(i))) wr(base + 25'(i), $urandom, 4'hF);
    for (int i = 0; i < n; i++) begin
      a = base + 25'($urandom % size);
      if (int'($urandom % 100) < pct_wr) wr(a, $urandom, ($urandom % 2) != 0 ? 4'hF : 4'($urandom));
      else begin
        b = 1 + int'($urandom % bmax);
        if (int'(a - base) + b > size) a = base;
        rd_check(a, b);
      end
      if (gap > 0) for (int j = int'($urandom % gap); j > 0; j--) step();
    end
  endtask

  // reads only, of memory another client changes
  task automatic traffic_ro(input logic [26:2] base, input int n);
    for (int i = 0; i < n; i++) xfer(1'b0, 1'b0, base + 25'($urandom % 512), 4'hF, 0, 1 + int'($urandom % 8));
  endtask
endmodule
`default_nettype wire
