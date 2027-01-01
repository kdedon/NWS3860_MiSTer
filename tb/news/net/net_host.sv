// The far side of news_net: the MiSTer's DDR3 port and, behind it, Main's
// generic network bridge with a list of frames each way.
//   DDR3    random BUSY, reads answered after a random time with gaps
//           between the beats; checks the port's rules and who writes where
//   bridge  Main's steps (clear the magic once, open on magic and valid
//           configuration, resync on a new epoch, move frames), its reads
//           and writes spread over time as a processor's are
// Frames: f_byte() makes byte i of frame number s; every frame carries its
// number and length, so one can be checked alone.
`timescale 1ns/1ps
`default_nettype none
module net_host #(parameter logic [28:0] BASE = 29'h0608_0000) (
  input  wire         clk,
  output logic        ddr_busy,
  input  wire  [7:0]  ddr_burstcnt,
  input  wire  [28:0] ddr_addr,
  output logic [63:0] ddr_dout,
  output logic        ddr_dout_ready,
  input  wire         ddr_rd,
  input  wire  [63:0] ddr_din,
  input  wire  [7:0]  ddr_be,
  input  wire         ddr_we
);
  localparam logic [63:0] MAGIC = 64'h3154_454E_5254_534D;

  int errors = 0;
  task automatic bad(input string what);
    if (errors < 20) $display("  [%0t] FAILED %s", $time, what);
    errors++;
  endtask

  function automatic logic [7:0] f_byte(input int s, input int len, input int i);
    logic [31:0] h;
    case (i)
      0: return 8'(s >> 8);
      1: return 8'(s);
      2: return 8'(len >> 8);
      3: return 8'(len);
      default: ;
    endcase
    h = 32'(s * 7919 + i * 104729 + 17); h ^= h >> 13; h *= 32'h5BD1E995; h ^= h >> 15;
    return h[7:0];
  endfunction

  // ------------------------------------------------------------ DDR3
  logic [63:0] mem [logic [28:0]];
  logic [63:0] rq_d [$];
  longint      rq_t [$];
  longint      cyc = 0, last_t = 0;
  int          wleft = 0, busy_for = 0, n_cmd = 0, n_net = 0, max_wait = 0, wt = 0;
  int          busy_pct = 20;                 // clocks with BUSY
  int          long_pm = 1, lat_lo = 12, lat_hi = 60;  // long BUSY, in 1000 clocks; clocks to a read's first beat
  logic [28:0] waddr;
  logic        p_held = 1'b0;
  logic [110:0] p_cmd;
  initial begin ddr_busy = 1'b0; ddr_dout_ready = 1'b0; ddr_dout = '0; end

  function automatic logic [63:0] rd64(input logic [28:0] a);
    return mem.exists(a) ? mem[a] : {2{32'hDEAD0000 ^ 32'(a)}};
  endfunction

  function automatic logic in_ring(input logic [28:0] a);
    return a >= BASE && a < BASE + 29'h2000;
  endfunction

  always @(posedge clk) begin
    logic [28:0] a;
    logic [63:0] w;
    cyc <= cyc + 1;
    // the first clocks carry what the registers held before their reset
    if (cyc > 3) begin
    if (p_held && {ddr_rd, ddr_we, ddr_addr, ddr_burstcnt, ddr_din, ddr_be} != p_cmd) bad("command changed while BUSY");
    p_held <= (ddr_rd || ddr_we) && ddr_busy;
    p_cmd  <= {ddr_rd, ddr_we, ddr_addr, ddr_burstcnt, ddr_din, ddr_be};
    if (ddr_rd && ddr_we) bad("RD and WE together");
    if ((ddr_rd || ddr_we) && ddr_burstcnt == 0) bad("burst of 0");
    if (ddr_rd && !ddr_busy) begin
      n_cmd++;
      if (wleft != 0) bad("read inside a write burst");
      if (in_ring(ddr_addr)) begin
        n_net++;
        if (ddr_addr + 29'(ddr_burstcnt) > BASE + 29'h1200) bad("read past the ring");
      end
      if (last_t < cyc) last_t = cyc;
      last_t += $urandom_range(lat_hi, lat_lo);
      for (int i = 0; i < int'(ddr_burstcnt); i++) begin
        rq_d.push_back(rd64(ddr_addr + 29'(i)));
        last_t += longint'($urandom_range(7) == 0 ? $urandom_range(1, 12) : 1);
        rq_t.push_back(last_t);
      end
    end
    if (ddr_we && !ddr_busy) begin
      if (wleft == 0) begin a = ddr_addr; wleft = int'(ddr_burstcnt) - 1; n_cmd++; if (in_ring(a)) n_net++; end
      else begin a = waddr; wleft--; end
      waddr = a + 29'd1;
      w = rd64(a);
      for (int b = 0; b < 8; b++) if (ddr_be[b]) w[8 * b +: 8] = ddr_din[8 * b +: 8];
      mem[a] = w;
      if (in_ring(a)) begin
        int o; o = int'(a - BASE);
        if (!(o < 8 && o != 5) && !(o >= 'h200 && o < 'hA00)) bad($sformatf("write to word %0h", o));
      end
    end
    end
    // BUSY: single clocks, and now and then long
    if (busy_for != 0) busy_for--;
    else if ($urandom_range(999) < long_pm) busy_for = $urandom_range(20, 300);
    ddr_busy <= busy_for != 0 || $urandom_range(99) < busy_pct;
    ddr_dout_ready <= 1'b0;
    ddr_dout       <= {$urandom, $urandom};
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      ddr_dout_ready <= 1'b1;
      ddr_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  // ------------------------------------------------------------ bridge
  logic [7:0]  wire_in [$][$];                // to the core
  logic [63:0] raw_len [$];                   // not 0: length word to write in place of the true one
  int          got_s [$], got_len [$];        // frames from the core
  logic        check_frames = 1'b1;           // they are ours, f_byte
  logic [7:0]  last_f [$];
  logic [7:0]  out_f [$][$];                  // whole frames, when they are not ours
  logic        on = 1'b0, hold = 1'b0, up = 1'b0, purged = 1'b0, fresh = 1'b0;
  logic        stall_rx = 1'b0;
  logic [63:0] up_cfg = '0;
  logic [8:0]  epoch = 9'h100;
  logic [31:0] tx_rd = 0, rx_wr = 0;
  int          slots = 8, n_out = 0, n_in = 0, n_up = 0, n_resync = 0, n_stale = 0, pass_max = 600;

  task automatic nap(input int n); repeat ($urandom_range(n)) @(posedge clk); endtask

  task automatic resync();
    logic [31:0] w1, w2;
    w1 = 32'(rd64(BASE + 1)); w2 = 32'(rd64(BASE + 2));
    tx_rd = (w1 - w2) <= 32'(slots) ? w2 : w1;
    if (fresh) begin n_stale += int'(w1 - tx_rd); tx_rd = w1; fresh = 0; end
    rx_wr = 32'(rd64(BASE + 4));
    mem[BASE + 2] = 64'(tx_rd);
    mem[BASE + 3] = 64'(rx_wr);
    n_resync++;
  endtask

  task automatic take(input logic [31:0] n);
    logic [28:0] s;
    logic [63:0] lw, w;
    int len, seq, flen, e;
    s = BASE + 29'h200 + {18'd0, 3'(n & 32'(slots - 1)), 8'd0};
    lw = rd64(s); len = int'(lw[15:0]); e = 0;
    if (lw[63:16] != 0 || len < 14 || len > 1536) begin bad($sformatf("TX length word %h", lw)); return; end
    last_f.delete();
    for (int i = 0; i < len; i++) begin
      w = rd64(s + 29'd1 + 29'(i / 8));
      last_f.push_back(w[8 * (i % 8) +: 8]);
    end
    seq = int'({last_f[0], last_f[1]}); flen = int'({last_f[2], last_f[3]});
    if (check_frames) begin
      if (flen != len) bad($sformatf("TX frame %0d: %0d bytes, made with %0d", seq, len, flen));
      else for (int i = 4; i < len; i++) if (last_f[i] != f_byte(seq, len, i)) e++;
      if (e != 0) bad($sformatf("TX frame %0d of %0d bytes: %0d wrong", seq, len, e));
    end
    if (!check_frames) out_f.push_back(last_f);
    got_s.push_back(seq); got_len.push_back(len);
    n_out++;
  endtask

  task automatic put(input logic [31:0] n);
    logic [28:0] s;
    logic [63:0] w, rl;
    int len;
    s = BASE + 29'hA00 + {18'd0, 3'(n & 32'(slots - 1)), 8'd0};
    len = wire_in[0].size(); rl = raw_len.pop_front();
    for (int i = 0; i < len; i += 8) begin
      w = {$urandom, $urandom};
      for (int b = 0; b < 8 && i + b < len; b++) w[8 * b +: 8] = wire_in[0][i + b];
      mem[s + 29'd1 + 29'(i / 8)] = w;
    end
    mem[s] = rl != 0 ? rl : 64'(len);
    wire_in.delete(0);
    n_in++;
  endtask

  task automatic send(input int s, input int len);
    logic [7:0] f [$];
    f.delete();
    for (int i = 0; i < len; i++) f.push_back(f_byte(s, len, i));
    wire_in.push_back(f); raw_len.push_back(64'd0);
  endtask

  task automatic pass();
    logic [63:0] c, e;
    logic [31:0] w1, w4, old;
    int iface;
    if (!purged) begin
      purged = 1; up = 0;
      if (rd64(BASE + 7) == MAGIC) mem[BASE + 7] = 0;
      return;
    end
    if (rd64(BASE + 7) != MAGIC) begin up = 0; return; end
    c = rd64(BASE + 6); iface = int'(c[14:12]);
    if (up && c != up_cfg) up = 0;
    if (!up) begin
      if (c[7:0] != 1 || c[10:8] > 3 || iface < 1 || iface > 5) return;
      nap(200);
      mem[BASE + 5] = {16'h8000, c[63:16]};
      up = 1; fresh = 1; up_cfg = c; slots = 1 << c[10:8]; epoch = 9'h100; n_up++;
    end
    e = rd64(BASE); nap(8);
    w1 = 32'(rd64(BASE + 1)); nap(8);
    w4 = 32'(rd64(BASE + 4));
    if ({1'b0, e[7:0]} != epoch || w1 - tx_rd > 32'(slots) || rx_wr - w4 > 32'(slots)) begin
      epoch = {1'b0, e[7:0]};
      resync();
      w1 = 32'(rd64(BASE + 1)); w4 = 32'(rd64(BASE + 4));
    end
    if (tx_rd != w1) begin
      for (; tx_rd != w1; tx_rd++) begin take(tx_rd); nap(40); end
      mem[BASE + 2] = 64'(tx_rd);
    end
    old = rx_wr;
    while (!stall_rx && rx_wr - w4 < 32'(slots) && wire_in.size() != 0) begin put(rx_wr); rx_wr++; nap(40); end
    if (rx_wr != old) mem[BASE + 3] = 64'(rx_wr);
    nap(4);
    if ({1'b0, 8'(rd64(BASE))} != epoch) begin epoch = {1'b0, 8'(rd64(BASE))}; resync(); end
  endtask

  initial forever begin
    nap(pass_max); @(posedge clk);
    if (on && !hold) pass();
  end
endmodule
`default_nettype wire
