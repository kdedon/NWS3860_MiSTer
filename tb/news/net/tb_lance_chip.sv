// The LANCE alone against a memory and a line: what the chip does when the
// receive ring is used up, a transmit chain runs out, a frame is too long,
// and STOP comes in the middle of a received frame or on any clock of a
// sent one. PASS or FAIL.
`timescale 1ns/1ps
`default_nettype none
module tb_lance_chip;
  logic clk = 1'b0; always #5 clk = !clk;
  logic reset_n = 1'b0;
  logic sel = 1'b0, we = 1'b0, rap_sel = 1'b0, irq;
  logic [15:0] wd = '0, rd;
  logic dma_req, dma_we, dma_buf, dma_ack = 1'b0;
  logic [23:0] dma_addr, dma_bstart;
  logic [15:0] dma_wdata, dma_rdata = '0;
  logic tx_valid, tx_last, tx_abort, rx_valid = 1'b0, rx_last = 1'b0, rx_ready;
  logic [7:0] tx_data, rx_data = '0;

  kmin_lance #(.POLL_CLKS(4000)) dut (
    .clk, .reset_n, .sel, .we, .rap_sel, .wd, .rd, .irq,
    .dma_req, .dma_we, .dma_buf, .dma_addr, .dma_bstart, .dma_wdata, .dma_ack, .dma_err(1'b0), .dma_rdata,
    .tx_valid, .tx_data, .tx_last, .tx_abort, .tx_ready(1'b1), .rx_valid, .rx_data, .rx_last, .rx_ready);

  int errors = 0, checks = 0;
  task automatic ck(input string what, input longint got, input longint want);
    checks++;
    if (got != want) begin errors++; $display("FAILED %s: %0h, expected %0h", what, got, want); end
  endtask

  // ------------------------------------------------------------ memory
  logic [7:0] mem [65536];
  int n_rd = 0;
  always @(posedge clk) begin
    dma_ack <= 1'b0;
    if (dma_req && !dma_ack) begin
      dma_ack <= 1'b1;
      if (dma_buf) begin
        if (dma_we) mem[dma_addr[15:0]] = dma_wdata[7:0];
        dma_rdata <= {8'd0, mem[dma_addr[15:0]]};
      end else begin
        if (dma_we) {mem[dma_addr[15:0] + 16'd1], mem[dma_addr[15:0]]} = dma_wdata;
        else n_rd++;
        dma_rdata <= {mem[dma_addr[15:0] + 16'd1], mem[dma_addr[15:0]]};
      end
    end
  end
  function automatic logic [15:0] w16(input int a); return {mem[a + 1], mem[a]}; endfunction
  task automatic s16(input int a, input logic [15:0] v); {mem[a + 1], mem[a]} = v; endtask

  // ------------------------------------------------------------ line
  int n_txb = 0, n_txf = 0;
  always @(posedge clk) if (tx_valid) begin n_txb++; if (tx_last) n_txf++; end
  // what a receiver gets: frames that end with tx_last, a cut one dropped
  int n_cut = 0, f_len [$], f_sum [$], c_len = 0, c_sum = 0;
  always @(posedge clk)
    if (tx_abort) begin n_cut += c_len != 0; c_len = 0; c_sum = 0; end
    else if (tx_valid) begin
      c_len++; c_sum = c_sum * 3 + tx_data;
      if (tx_last) begin f_len.push_back(c_len); f_sum.push_back(c_sum); c_len = 0; c_sum = 0; end
    end
  function automatic int sum(input int a, input int len);
    int s = 0;
    for (int i = 0; i < len; i++) s = s * 3 + mem[a + i];
    return s;
  endfunction
  // the engine on a transmit byte when STOP is set: first byte, later byte
  int hit_first = 0, hit_mid = 0;
  always @(posedge clk) if (dut.est == 5'd6 && dut.stop) begin   // E_TXO
    if (dut.tx_open) hit_mid++; else hit_first++;
  end
  task automatic rx_frame(input logic [47:0] dst, input int len, input logic [7:0] tag, input int stop_at);
    for (int i = 0; i < len; i++) begin
      @(negedge clk);
      rx_valid = 1'b1; rx_last = i == len - 1;
      rx_data = i < 6 ? dst[47 - 8 * i -: 8] : i < 12 ? 8'h02 : 8'(tag + i);
      while (!rx_ready) @(negedge clk);
      @(posedge clk);
      if (i == stop_at) begin @(negedge clk); rx_valid = 1'b0; csr(0, 16'h0004); end
    end
    @(negedge clk); rx_valid = 1'b0; rx_last = 1'b0;
  endtask

  // ------------------------------------------------------------ registers
  task automatic csr(input int n, input logic [15:0] v);
    @(negedge clk); sel = 1; we = 1; rap_sel = 1; wd = 16'(n);
    @(negedge clk); rap_sel = 0; wd = v;
    @(negedge clk); sel = 0; we = 0;
  endtask
  task automatic wait_bit(input int b, input string what);
    int t; t = 0;
    while (!rd[b] && t < 50000) begin @(posedge clk); t++; end
    ck({what, ": CSR0 bit came"}, rd[b], 1);
  endtask

  localparam logic [47:0] PADR = 48'h08_00_46_AB_CD_EF;
  localparam int IB = 16'h1000, RR = 16'h2000, TR = 16'h3000, RB = 16'h4000, TB = 16'h8000;
  // rings of 2 receive and 4 transmit descriptors
  task automatic init(input logic [15:0] mode, input logic rings = 1'b1);
    s16(IB, mode);
    for (int i = 0; i < 3; i++) s16(IB + 2 + 2 * i, {PADR[39 - 16 * i -: 8], PADR[47 - 16 * i -: 8]});
    for (int i = 0; i < 4; i++) s16(IB + 10 + 2 * i, 16'h0000);
    s16(IB + 16, 16'(RR)); s16(IB + 18, 16'h2000);
    s16(IB + 20, 16'(TR)); s16(IB + 22, 16'h4000);
    if (rings) for (int i = 0; i < 2; i++) begin s16(RR + 8 * i, 16'(RB + 16'h800 * i)); s16(RR + 8 * i + 2, 0); s16(RR + 8 * i + 4, -16'sd1536); s16(RR + 8 * i + 6, 0); end
    if (rings) for (int i = 0; i < 4; i++) begin s16(TR + 8 * i + 2, 0); s16(TR + 8 * i + 6, 0); end
    csr(1, 16'(IB)); csr(2, 16'h0000);
    n_rd = 0;
    csr(0, 16'h0003);
    wait_bit(8, "IDON");
  endtask
  task automatic rx_own(input int i); s16(RR + 8 * i + 2, 16'h8000); endtask
  task automatic tx_desc(input int i, input int a, input int len, input logic stp, input logic enp, input logic own);
    s16(TR + 8 * i, 16'(a)); s16(TR + 8 * i + 4, 16'(-len)); s16(TR + 8 * i + 6, 0);
    s16(TR + 8 * i + 2, {own, 5'd0, stp, enp, 8'd0});
  endtask
  task automatic idle(input int n); repeat (n) @(posedge clk); endtask

  int n_miss;
  initial begin
    repeat (5) @(posedge clk); reset_n = 1'b1; repeat (5) @(posedge clk);

    // ---------------------------------------- initialisation
    init(16'h0000);
    ck("init: words read before IDON", n_rd, 12);
    ck("init: TXON RXON", {rd[4], rd[5]}, 2'b11);

    // ---------------------------------------- receive ring used up
    n_miss = 0;
    for (int k = 0; k < 3; k++) begin
      rx_frame(PADR, 64, 8'h10, -1); idle(200);
      if (rd[12]) begin n_miss++; csr(0, 16'h1000); end
    end
    ck("no buffer: MISS each frame", n_miss, 3);
    rx_frame(48'h08_00_46_00_00_01, 64, 8'h20, -1); idle(200);
    ck("no buffer, frame for another: MISS", rd[12], 0);
    rx_own(0); rx_frame(PADR, 80, 8'h30, -1); idle(400);
    ck("buffer given: RINT", rd[10], 1);
    ck("buffer given: the frame after it", mem[RB + 20], 8'h30 + 8'd20);
    ck("buffer given: MCNT", w16(RR + 6), 80 + 4);
    csr(0, 16'h0400);

    // ---------------------------------------- transmit chain, next not owned
    for (int i = 0; i < 100; i++) mem[TB + i] = 8'(i);
    n_txb = 0; n_txf = 0;
    tx_desc(0, TB, 100, 1, 0, 1); tx_desc(1, TB, 50, 0, 1, 0);
    csr(0, 16'h0008); idle(3000);
    ck("chain cut: TMD3 BUFF UFLO", w16(TR + 6) & 16'hC000, 16'hC000);
    ck("chain cut: TMD1 OWN ERR", w16(TR + 2) & 16'hC000, 16'h4000);
    ck("chain cut: TXON", rd[4], 0);
    ck("chain cut: TINT", rd[9], 1);
    ck("chain cut: frame not ended", n_txf, 0);
    ck("chain cut: frame dropped", n_cut, 1);
    ck("chain cut: next descriptor left alone", w16(TR + 10), 16'h0100);

    // ---------------------------------------- chain, both owned; 1518 and 1519 bytes
    csr(0, 16'h0004); init(16'h0000); csr(0, 16'h0200);
    for (int i = 0; i < 1600; i++) mem[TB + i] = 8'(i * 7);
    n_txb = 0; n_txf = 0;
    tx_desc(0, TB, 100, 1, 0, 1); tx_desc(1, TB + 100, 50, 0, 1, 1);
    csr(0, 16'h0008); idle(4000);
    ck("chain: bytes", n_txb, 150); ck("chain: frames", n_txf, 1);
    ck("chain: TMD1 of both", {w16(TR + 2) & 16'hC000, w16(TR + 10) & 16'hC000}, 32'h0);
    ck("chain: TXON", rd[4], 1);
    tx_desc(2, TB, 1518, 1, 1, 1); n_txb = 0;
    csr(0, 16'h0008); idle(20000);
    ck("1518 bytes: sent", n_txb, 1518); ck("1518 bytes: BABL", rd[14], 0);
    tx_desc(3, TB, 1519, 1, 1, 1); n_txb = 0;
    csr(0, 16'h0008); idle(20000);
    ck("1519 bytes: sent whole", n_txb, 1519); ck("1519 bytes: BABL", rd[14], 1);
    ck("1519 bytes: ERR INTR", {rd[15], rd[7]}, 2'b11);
    csr(0, 16'h4000); ck("BABL cleared by writing 1", rd[14], 0);

    // ---------------------------------------- STOP during a received frame
    csr(0, 16'h0004); init(16'h0000); csr(0, 16'h0100);
    rx_own(0); rx_own(1); mem[RB + 20] = 8'h00;
    rx_frame(PADR, 200, 8'h50, 40);     // STOP after 40 bytes; the rest still comes
    idle(200);
    init(16'h0000, 1'b0); csr(0, 16'h0100);
    idle(200);
    ck("STOP: nothing stored from before", rd[10], 0);
    ck("STOP: no MISS", rd[12], 0);
    ck("STOP: first descriptor still the host's", w16(RR + 2) & 16'h8000, 16'h8000);
    rx_frame(PADR, 90, 8'h60, -1); idle(400);
    ck("after STOP: RINT", rd[10], 1);
    ck("after STOP: the new frame first", mem[RB + 20], 8'h60 + 8'd20);
    ck("after STOP: its MCNT", w16(RR + 6), 90 + 4);
    ck("after STOP: one descriptor used", w16(RR + 10) & 16'h8000, 16'h8000);

    // ---------------------------------------- STOP on each clock of a sent frame
    for (int i = 0; i < 40; i++) mem[TB + i] = 8'(8'hA0 + i);
    for (int i = 0; i < 64; i++) mem[TB + 16'h100 + i] = 8'(8'h31 * i + 1);
    for (int d = 0; d < 400; d++) begin
      int ok;
      csr(0, 16'h0004); init(16'h0000); csr(0, 16'h0100);
      tx_desc(0, TB, 40, 1, 1, 1);
      f_len.delete(); f_sum.delete();
      @(negedge clk); sel = 1; we = 1; wd = 16'h0008;   // TDMD, RAP already 0
      @(negedge clk); sel = 0; we = 0;
      repeat (d) @(negedge clk);
      sel = 1; we = 1; wd = 16'h0004;                   // STOP, one clock
      @(negedge clk); sel = 0; we = 0;
      idle(50);
      init(16'h0000); csr(0, 16'h0100);
      tx_desc(0, TB + 16'h100, 64, 1, 1, 1);
      csr(0, 16'h0008); idle(1500);
      // the first frame whole or not at all, then the second whole
      ok = f_len.size() >= 1 && f_len[$] == 64 && f_sum[$] == sum(TB + 16'h100, 64) &&
           (f_len.size() == 1 || (f_len.size() == 2 && f_len[0] == 40 && f_sum[0] == sum(TB, 40)));
      ck($sformatf("STOP %0d clocks into a sent frame: what the line got", d), ok, 1);
      if (!ok) break;
    end
    $display("STOP on a transmit byte: %0d first, %0d later", hit_first, hit_mid);
    ck("STOP on a first byte: reached", hit_first != 0, 1);
    ck("STOP on a later byte: reached", hit_mid != 0, 1);

    if (checks == 0) errors++;
    $display("%s tb_lance_chip: %0d checks, %0d errors", errors == 0 ? "PASS" : "FAIL", checks, errors);
    $finish;
  end
  initial begin #20ms; $display("FAIL tb_lance_chip: time"); $finish; end
endmodule
`default_nettype wire
