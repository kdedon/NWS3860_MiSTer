// n38_iop_cpu against a small memory. Two programs:
//   +prog=<hex>  iop_test.s, which reports through the register at 22000000
//   +rom=<hex>   the NWS-3800 monitor EPROM, traced (+trace logs every access)
// +hold stops the processor now and then: it must stand still, and go on.
`timescale 1ns/1ps
`default_nettype none

module tb_n38_iop_cpu;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5.0 clk = ~clk;

  logic        req, we, rmw, ack = 1'b0, berr = 1'b0, avec = 1'b0, rst_out, ce, halted;
  logic [31:2] addr;
  wire         fast = $test$plusargs("fast") != 0;
  logic [3:0]  be;
  logic [31:0] wdata, rdata = 32'hDEAD_DEAD, pc;
  logic [2:0]  fc, ipl = 3'd0;

  logic hold = 1'b0;
  n38_iop_cpu u_iop (
    .clk, .rst_n, .fast, .hold, .i_req(req), .i_we(we), .i_addr(addr), .i_be(be), .i_wdata(wdata),
    .i_fc(fc), .i_rmw(rmw), .i_ack(ack), .i_rdata(rdata), .i_berr(berr), .i_avec(avec),
    .i_ipl(ipl), .i_reset_out(rst_out), .o_ce(ce), .o_halted(halted), .o_pc(pc)
  );

  logic [31:0] ram [0:262143], rom [0:16383], iram [0:65535], regs = 32'd0;
  logic [31:0] res = 32'd0, rmws = 32'd0, rsts = 32'd0;
  logic        be_off = 1'b0, rom_mode = 1'b0, romdis = 1'b0, trace = 1'b0, rst_q = 1'b0;
  logic [7:0]  vec = 8'd0;
  logic [2:0]  lvl = 3'd0;
  int          delay = 0, waits = 0, maxwait = 6, errors = 0, irq_in = 0;
  longint      clocks = 0;
  string       file;

  wire [31:0] a = {addr, 2'b00};
  wire [29:0] pa = a[29:0];

  function automatic logic [31:0] merge(logic [31:0] old);
    for (int i = 0; i < 4; i++) merge[8*i +: 8] = be[i] ? wdata[8*i +: 8] : old[8*i +: 8];
  endfunction

  // the request and its payload hold until the answer
  logic req_q = 1'b0, end_q = 1'b0;
  logic [71:0] pay_q;
  wire  [71:0] pay = {a, be, wdata & {32{we}}, we, fc};
  always @(posedge clk) begin
    req_q <= req; end_q <= ack | berr | avec; pay_q <= pay;
    if (rst_n && req_q && !end_q && (!req || pay != pay_q)) begin
      $display("FAIL: request changed before its answer"); errors++;
    end
  end

  task automatic answer;
    ack <= 1'b1;
    if (fc == 3'd7) begin
      ack <= 1'b0;
      if (a[19:16] != 4'hF) begin $display("FAIL: CPU space access %08x", a); errors++; berr <= 1'b1; end
      else if ({addr[3:2], be[0]} != lvl) begin
        $display("FAIL: acknowledge of level %0d, not %0d", {addr[3:2], be[0]}, lvl); errors++; avec <= 1'b1;
      end
      else if (vec == 8'd0) avec <= 1'b1;
      else begin ack <= 1'b1; rdata <= {24'h5A5A5A, vec}; end
      ipl <= 3'd0;
    end else if (rom_mode) rom_bus();
    else if (pa[29:28] == 2'b11 && !be_off) begin ack <= 1'b0; berr <= 1'b1; end
    else if (pa[29:8] == 22'h220000) begin
      case (pa[4:2])
        3'd0: res <= wdata;
        3'd1: if (wdata[31:16] != 0) irq_in <= 3000;
              else begin lvl <= wdata[10:8]; vec <= wdata[7:0]; ipl <= wdata[10:8]; end
        3'd2: be_off <= wdata[0];
        3'd3: rdata <= rmws;
        3'd4: rdata <= rsts;
        default: begin rdata <= regs; if (we) regs <= merge(regs); end
      endcase
      if (we && pa[4:2] == 3'd1 && wdata[31:16] != 0) begin lvl <= wdata[10:8]; vec <= wdata[7:0]; end
    end else begin
      rdata <= ram[pa[19:2]];
      if (we) ram[pa[19:2]] <= merge(ram[pa[19:2]]);
      else if (pa[29:26] == 4'h2) ram[pa[19:2]][31:24] <= 8'h80;
    end
    if (rmw) rmws <= rmws + 1;
  endtask

  // ---- monitor EPROM memory map ------------------------------------------
  int seen [int];
  task automatic rom_bus;
    logic [31:0] d;
    d = 32'd0;
    if (pa[29:24] == 6'h20 || (pa < 30'h0800_0000 && !romdis && !we)) d = rom[pa[15:2]];
    else if (pa[29:24] == 6'h18) begin d = iram[pa[17:2]]; if (we) iram[pa[17:2]] <= merge(d); end
    else if (pa < 30'h0010_0000) begin d = ram[pa[19:2]]; if (we) ram[pa[19:2]] <= merge(d); end
    else if (pa[29:27] == 3'b001 && pa[26:20] == 7'd0) begin
      d = ram[pa[19:2]]; ram[pa[19:2]][31:24] <= !we ? 8'h80 : be[3] ? wdata[31:24] : d[31:24];
    end else if (pa[29:18] == 12'h985) begin // SCC: transmitter ready, text shown
      d = 32'h0400_0400;
      if (we && be[2]) $write("%c", wdata[23:16]);
      if (we && be[0]) $write("%c", wdata[7:0]);
    end else begin
      if (pa[29:2] == 28'h880_0000 && we && be[2]) romdis <= wdata[16];
      if (!seen.exists(int'({pa[29:2], 1'b0, we}))) begin
        seen[int'({pa[29:2], 1'b0, we})] = 1;
        $display("%0d pc %08x first %s %08x be %b %08x", clocks, pc, we ? "write" : "read ", a, be, wdata);
      end
    end
    rdata <= d;
    if (trace) $display("%0d pc %08x %s %08x be %b fc %0d %08x", clocks, pc, we ? "W" : "R", a, be, fc, we ? wdata : d);
  endtask

  always @(posedge clk) begin
    clocks <= clocks + 1;
    ack <= 1'b0; berr <= 1'b0; avec <= 1'b0;
    if (!ack) rdata <= 32'hDEAD_DEAD;       // valid with the ack only
    rst_q <= rst_out;
    if (rst_out && !rst_q) rsts <= rsts + 1;
    if (irq_in > 0) begin irq_in <= irq_in - 1; if (irq_in == 1) ipl <= lvl; end
    if (req && !(ack | berr | avec)) begin
      if (waits >= delay) begin
        answer();
        waits <= 0;
        delay <= maxwait == 0 ? 0 : $urandom_range(maxwait);
      end else waits <= waits + 1;
    end
  end

  // held: from the third clock no ce and the same pc; a bus cycle begins on
  // ce_f, two clocks after the last ce, and its request a clock or two later
  int holds = 0, held_for = 0;
  logic [31:0] pc_held;
  always @(posedge clk) begin
    if (!hold) held_for <= 0;
    else begin
      held_for <= held_for + 1;
      if (held_for == 3) pc_held <= pc;
      if (held_for >= 3 && ce) begin $display("FAIL: ce while held"); errors++; end
      if (held_for >= 6 && req && !req_q) begin $display("FAIL: bus cycle begun while held"); errors++; end
      if (held_for > 3 && pc != pc_held) begin $display("FAIL: pc moves while held"); errors++; end
    end
  end
  initial if ($test$plusargs("hold")) forever begin
    repeat ($urandom_range(500, 8000)) @(posedge clk);
    hold <= 1'b1; holds++;
    repeat ($urandom_range(10, 3000)) @(posedge clk);
    hold <= 1'b0;
  end

  longint maxclk = 3_000_000;
  logic [31:0] pc_last = 32'd0;
  initial begin
    void'($value$plusargs("maxwait=%d", maxwait));
    void'($value$plusargs("maxclk=%d", maxclk));
    trace = $test$plusargs("trace");
    foreach (iram[i]) iram[i] = 32'd0;
    foreach (ram[i]) ram[i] = 32'd0;
    if ($value$plusargs("rom=%s", file)) begin rom_mode = 1'b1; $readmemh(file, rom); end
    else if ($value$plusargs("prog=%s", file)) $readmemh(file, ram);
    else begin $display("FAIL: no program"); $finish; end
    repeat (256) @(posedge clk);
    rst_n <= 1'b1;
    while (clocks < maxclk && res == 32'd0 && !halted) begin
      @(posedge clk);
      if (rom_mode && clocks % 1_000_000 == 0) $display("%0d at pc %08x", clocks, pc);
    end
    if (halted) $display("halted, pc %08x", pc);
    if (rom_mode) $display("DONE: monitor, %0d clocks, pc %08x, %0d errors", clocks, pc, errors);
    else if (res == 32'h600D_0000 && errors == 0 && (holds > 10 || !$test$plusargs("hold")))
      $display("PASS: n38_iop_cpu, maxwait %0d, %0d clocks, %0d holds", maxwait, clocks, holds);
    else $display("FAIL: test %0d (%08x), pc %08x, %0d errors", res, res, pc, errors);
    $finish;
  end
endmodule
`default_nettype wire
