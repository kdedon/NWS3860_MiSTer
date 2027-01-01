// The I/O processor as bus cycles called from a bench: rd, wr and iack, of
// any size and alignment, split at longwords as the processor does.
`default_nettype none
module n38_iop_cpu (
  input  wire         clk,
  input  wire         rst_n, fast, hold,
  output logic        i_req, i_we,
  output logic [31:2] i_addr,
  output logic [3:0]  i_be,
  output logic [31:0] i_wdata,
  output logic [2:0]  i_fc,
  output logic        i_rmw,
  input  wire         i_ack,
  input  wire  [31:0] i_rdata,
  input  wire         i_berr,
  input  wire         i_avec,
  input  wire  [2:0]  i_ipl,
  output logic        i_reset_out, o_ce, o_halted,
  output logic [31:0] o_pc
);
  initial begin {i_req, i_we, i_addr, i_be, i_wdata, i_rmw, i_reset_out, o_ce, o_halted, o_pc} = '0; i_fc = 3'd5; end
  logic berr, avec;       // how the last access ended
  int   took;             // and its clocks

  // a cycle begun while held: the processor would not have begun it
  int held_cycles = 0;
  task automatic cyc(input logic we, input logic [31:0] a, input logic [3:0] be, input logic [31:0] d, output logic [31:0] q);
    @(posedge clk);
    if (hold) held_cycles++;
    i_req <= 1; i_we <= we; i_addr <= a[31:2]; i_be <= be; i_wdata <= d; took = 0;
    do begin @(posedge clk); took++; if (took > 20000) begin $display("FAIL no answer at %h", a); $finish; end end
    while (!(i_ack || i_berr || i_avec));
    q = i_rdata; berr = i_berr; avec = i_avec;
    i_req <= 0;
  endtask

  // n bytes, big-endian, right justified
  task automatic xfer(input logic we, input logic [31:0] a, input int n, input logic [31:0] d, output logic [31:0] q);
    logic [3:0] be; logic [31:0] w, r; int k, l; logic [31:0] aa; logic bad;
    q = 0; k = 0; bad = 0;
    while (k < n) begin
      aa = a + k; be = 0; w = $urandom; l = int'(aa[1:0]);
      while (l < 4 && k < n) begin
        be[3 - l] = 1; w[8*(3-l) +: 8] = d[8*(n-1-k) +: 8]; l++; k++;
      end
      cyc(we, aa, be, w, r); bad |= berr;
      for (int i = int'(aa[1:0]); i < l; i++) q = {q[23:0], r[8*(3-i) +: 8]};
    end
    berr = bad;
  endtask
  task automatic rd(input logic [31:0] a, input int n, output logic [31:0] q); xfer(0, a, n, 0, q); endtask
  task automatic wr(input logic [31:0] a, input int n, input logic [31:0] d); logic [31:0] q; xfer(1, a, n, d, q); endtask
  task automatic iack(input logic [2:0] lvl, output logic [31:0] q);
    i_fc <= 7; cyc(0, {12'h0, 4'hF, 12'h0, lvl, 1'b1}, lvl[0] ? 4'b0001 : 4'b0100, 0, q); i_fc <= 5; q &= 32'hFF;
  endtask
endmodule
`default_nettype wire
