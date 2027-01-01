// kmin_scc: WR2 and WR9 landing, the WR9 reset hold, async transmit and
// receive on channel A, interrupts, and /DS falling and rising once per
// access. Prints PASS or FAIL.
`timescale 1ns/1ps
`default_nettype none
module tb_scc;
  logic clk = 0; always #5 clk = !clk;

  // PCLK 768 / 15625 of the clock, as the board makes it
  localparam int PCLK_NUM = 768;
  logic [13:0] pfrac = 0;
  logic pclk = 0, pclk_lo = 0;
  always_ff @(posedge clk) begin
    pclk    <= pfrac >= 14'(15625 - PCLK_NUM);
    pclk_lo <= pfrac >= 14'd7500 && pfrac < 14'(7500 + PCLK_NUM);
    pfrac   <= pfrac >= 14'(15625 - PCLK_NUM) ? pfrac - 14'(15625 - PCLK_NUM) : pfrac + 14'(PCLK_NUM);
  end

  logic hw_reset = 1, sel = 0, we = 0, ch = 0, dat = 0, rdy, irq, drdy;
  logic [7:0] wd = 0, rd, dbg;
  logic [1:0] rxd = 2'b11, txd, rts_n, dtr_n;
  kmin_scc u_scc (
    .clk, .hw_reset, .pclk_rise(pclk), .sel, .we, .ch, .dat, .wd, .rdy, .rd, .irq, .dbg_int(dbg),
    .dsel(1'b0), .dwe(1'b0), .ddat(1'b0), .dwd(8'd0), .drdy,
    .rxd, .cts_n(2'b00), .dcd_n(2'b00), .rxc_rise({2{pclk}}), .rxc_fall({2{pclk_lo}}),
    .txd, .rts_n, .dtr_n
  );

  int errs = 0, checks = 0;
  task automatic ck(input string w, input logic [31:0] g, input logic [31:0] e);
    checks++; if (g !== e) begin errs++; $display("  %s: %h, expected %h", w, g, e); end
  endtask

  // the chip's clocks as the channels see them
  wire sce = u_scc.ce;
  wire srise = sce && u_scc.c_pclk;

  // /DS: every access is one fall and one rise on the channels' ce clocks,
  // the rise on the ce clock after the fall
  int accs = 0, falls = 0, rises = 0;
  logic fall_q = 0;
  always_ff @(posedge clk) if (sce) begin
    if (u_scc.u_cha.ds_fall !== u_scc.u_chb.ds_fall || u_scc.u_cha.ds_rise !== u_scc.u_chb.ds_rise) begin
      errs++; $display("  /DS differs between the channels");
    end
    if (u_scc.u_cha.ds_fall) falls++;
    if (u_scc.u_cha.ds_rise) rises++;
    if (u_scc.u_cha.ds_rise !== fall_q) begin errs++; $display("  /DS rise %b after fall %b", u_scc.u_cha.ds_rise, fall_q); end
    if (u_scc.u_cha.ds_fall && u_scc.u_cha.ds_rise) begin errs++; $display("  /DS falls and rises at once"); end
    fall_q <= u_scc.u_cha.ds_fall;
  end
  // an access only with a PCLK rise; one write at most on its way
  always_ff @(posedge clk) if (sce && !hw_reset) begin
    if (u_scc.c_go && !u_scc.c_pclk) begin errs++; $display("  access without a PCLK rise"); end
    if (u_scc.u_cha.wq_v[1] || u_scc.u_chb.wq_v[1]) begin errs++; $display("  two writes on their way"); end
  end

  // TrC: /DS falls at least 7 PCLK after it rose, so eight rises from one
  // access to the next, reads included
  int gap = 99, rr = 0;
  logic last_rd = 0;
  always_ff @(posedge clk) if (sce) begin
    if (u_scc.c_hw) gap <= 99;
    else if (u_scc.c_go) begin
      if (gap + 1 < 8) begin errs++; $display("  access %0d PCLK rises after the last", gap + 1); end
      if (!u_scc.c_we && last_rd) rr++;
      last_rd <= !u_scc.c_we;
      gap <= 0;
    end else if (u_scc.c_pclk && gap < 99) gap <= gap + 1;
  end

  // PCLK rises from each write's service to where it lands
  int since = 0, land_at = -1;
  logic [3:0] land_reg;
  always_ff @(posedge clk) if (sce) begin
    if (u_scc.c_go && u_scc.c_we) since <= 0;
    else if (u_scc.c_pclk) since <= since + 1;
    if (u_scc.ch_land != 2'b00) begin
      land_at  <= since + 1;
      land_reg <= u_scc.ch_land[1] ? u_scc.ch_land_reg[1] : u_scc.ch_land_reg[0];
    end
  end

  task automatic acc(input logic w, input logic c, input logic d, input logic [7:0] v, output logic [7:0] r);
    @(posedge clk); sel <= 1; we <= w; ch <= c; dat <= d; wd <= v;
    do @(posedge clk); while (!rdy);
    r = rd; sel <= 0; accs++;
  endtask
  // register n of channel c through the pointer
  task automatic wreg(input logic c, input logic [3:0] n, input logic [7:0] v);
    logic [7:0] r;
    if (n != 4'd0) acc(1, c, 0, {2'b00, n[3] ? 3'd1 : 3'd0, n[2:0]}, r);
    acc(1, c, 0, v, r);
  endtask
  task automatic rreg(input logic c, input logic [3:0] n, output logic [7:0] r);
    if (n != 4'd0) acc(1, c, 0, {2'b00, n[3] ? 3'd1 : 3'd0, n[2:0]}, r);
    acc(0, c, 0, 8'h00, r);
  endtask
  task automatic rises_wait(input int n);
    repeat (n) do @(posedge clk); while (!pclk);
  endtask

  // async on the BRG: TC 2 is 8 PCLKs a BRG period, x16 128 a bit
  localparam int BIT = 128;
  task automatic send_rx(input logic [7:0] b, input logic stop = 1);
    rxd[1] = 0; rises_wait(BIT);
    for (int i = 0; i < 8; i++) begin rxd[1] = b[i]; rises_wait(BIT); end
    rxd[1] = stop; rises_wait(BIT);
    rxd[1] = 1; rises_wait(BIT);
  endtask
  task automatic get_tx(output logic [7:0] b);
    int t = 0;
    while (txd[1] !== 1'b0 && t < 400000) begin @(posedge clk); t++; end
    if (t >= 400000) begin errs++; $display("  no start bit"); end
    rises_wait(BIT / 2); ck("tx start bit", {31'd0, txd[1]}, 0);
    for (int i = 0; i < 8; i++) begin rises_wait(BIT); b[i] = txd[1]; end
    rises_wait(BIT); ck("tx stop bit", {31'd0, txd[1]}, 1);
  endtask

  logic [7:0] r, b;
  initial begin
    repeat (200) @(posedge clk);
    hw_reset <= 0;
    repeat (50) @(posedge clk);

    // WR2 lands four PCLK rises after its write; RR2 of A reads it then
    wreg(1, 4'd2, 8'h5A);
    ck("WR2 before landing", {24'd0, u_scc.c_vec} == 32'h5A, 0);
    rises_wait(6);
    ck("WR2 landing rise", land_at, 4); ck("WR2 landing reg", {28'd0, land_reg}, 2);
    ck("WR2", {24'd0, u_scc.c_vec}, 8'h5A);
    rreg(1, 4'd2, r); ck("RR2 A", {24'd0, r}, 8'h5A);

    // WR9 channel reset A: lands at the fourth rise, holds four more, and
    // no access is taken meanwhile
    wreg(1, 4'd12, 8'h77);
    wreg(1, 4'd9, 8'h80);
    begin
      int held = 0, n = 0;
      @(posedge clk); sel <= 1; we <= 0; ch <= 1; dat <= 0;
      do begin
        @(posedge clk);
        if (srise) begin
          n++;
          if (u_scc.ch_reset[1]) held++;
          ck("no B reset", {31'd0, u_scc.ch_reset[0]}, 0);
          if (u_scc.ch_reset[1]) ck("no access while reset", {31'd0, u_scc.c_go}, 0);
        end
      end while (!rdy);
      sel <= 0; accs++;
      if (n > 12) begin errs++; $display("  read after the reset at rise %0d", n); end
      ck("WR9 landing rise", land_at, 4); ck("WR9 landing reg", {28'd0, land_reg}, 9);
      ck("A reset rises", held, 5);
      ck("pointer reset after the read", {28'd0, u_scc.c_ptr[1]}, 0);
    end
    // the channel reset keeps WR12, clears WR1, sets WR4 D2
    ck("WR12 kept", {24'd0, u_scc.u_cha.wr[12]}, 8'h77);
    ck("WR4 D2", {31'd0, u_scc.u_cha.wr[4][2]}, 1);

    // hardware reset through WR9 resets both, writes NV and VIS
    wreg(0, 4'd9, 8'hC2);
    rises_wait(10);
    ck("WR9 hardware reset bits", {26'd0, u_scc.c_wr9}, 6'h02);
    ck("WR11 reset", {24'd0, u_scc.u_cha.wr[11]}, 8'h08);
    ck("WR11 B reset", {24'd0, u_scc.u_chb.wr[11]}, 8'h08);

    // channel A async 8N1 x16 on the BRG from PCLK, interrupts on
    wreg(1, 4'd4, 8'h44);
    wreg(1, 4'd11, 8'h50);
    wreg(1, 4'd12, 8'h02);
    wreg(1, 4'd13, 8'h00);
    wreg(1, 4'd14, 8'h02);
    wreg(1, 4'd14, 8'h03);
    wreg(1, 4'd3, 8'hC1);
    wreg(1, 4'd5, 8'hEA);
    wreg(1, 4'd1, 8'h12);
    wreg(1, 4'd9, 8'h08);
    rises_wait(8);
    ck("MIE", {31'd0, u_scc.c_wr9[3]}, 1);
    ck("RTS", {30'd0, rts_n}, 2'b01);
    ck("DTR", {30'd0, dtr_n}, 2'b01);
    rreg(1, 4'd0, r); ck("RR0 idle", {24'd0, r & 8'h05}, 8'h04);

    // transmit two characters, the second written while the first goes
    fork
      begin
        acc(1, 1, 1, 8'h55, r);
        do rreg(1, 4'd0, r); while (!r[2]);
        acc(1, 1, 1, 8'hC3, r);
      end
      begin
        get_tx(b); ck("tx 1", {24'd0, b}, 8'h55);
        get_tx(b); ck("tx 2", {24'd0, b}, 8'hC3);
      end
    join
    // the buffer empty: Tx IP, the request, RR3 A Tx
    rises_wait(BIT * 2);
    ck("Tx irq", {31'd0, irq}, 1);
    rreg(1, 4'd3, r); ck("RR3 A Tx", {24'd0, r}, 8'h10);
    rreg(0, 4'd2, r); ck("RR2 B vector, A Tx", {24'd0, r}, 8'h58);
    wreg(1, 4'd0, 8'h28);   // Reset Tx Int Pending
    rises_wait(8);
    ck("Tx irq cleared", {31'd0, irq}, 0);
    rreg(1, 4'd1, r); ck("RR1 all sent", {31'd0, r[0]}, 1);

    // receive: an interrupt for each character, RR8 pops in order
    send_rx(8'hA3);
    rises_wait(16);
    ck("Rx irq", {31'd0, irq}, 1);
    rreg(1, 4'd3, r); ck("RR3 A Rx", {24'd0, r}, 8'h20);
    rreg(1, 4'd0, r); ck("RR0 Rx avail", {31'd0, r[0]}, 1);
    acc(0, 1, 1, 8'h00, r); ck("rx 1", {24'd0, r}, 8'hA3);
    rises_wait(4);
    ck("Rx irq cleared", {31'd0, irq}, 0);
    send_rx(8'h0F);
    send_rx(8'hF0);
    send_rx(8'h3C);
    rises_wait(16);
    acc(0, 1, 1, 8'h00, r); ck("rx 2", {24'd0, r}, 8'h0F);
    acc(0, 1, 1, 8'h00, r); ck("rx 3", {24'd0, r}, 8'hF0);
    acc(0, 1, 1, 8'h00, r); ck("rx 4", {24'd0, r}, 8'h3C);
    rreg(1, 4'd1, r); ck("RR1 no errors", {24'd0, r & 8'h70}, 0);
    rreg(1, 4'd0, r); ck("RR0 empty", {31'd0, r[0]}, 0);
    ck("irq off", {31'd0, irq}, 0);

    // a framing error is a special condition
    send_rx(8'h11, 0);
    rises_wait(16);
    rreg(1, 4'd1, r); ck("RR1 framing", {31'd0, r[6]}, 1);
    ck("special", {31'd0, dbg[6]}, 1);

    repeat (20) @(posedge clk);
    ck("/DS falls", falls, accs); ck("/DS rises", rises, accs);
    if (rr == 0) begin errs++; $display("  no read after a read"); end
    if (errs == 0) $display("PASS scc, %0d checks, %0d accesses", checks, accs);
    else $display("FAIL scc, %0d of %0d checks", errs, checks);
    $finish;
  end
  initial begin #50ms; $display("FAIL timeout"); $finish; end
endmodule
