// Tests netpeer.h: a second host at the chip's side of the ring stands in for
// NEWS-OS. usage: Vtb_peer SEED [FAULT [PCAP]]; a fault 1-6 must give FAIL.
#include "Vtb_peer.h"
#include "../core/netpeer.h"
int main(int argc, char** argv) {
  const int seed = argc > 1 ? atoi(argv[1]) : 1, fault = argc > 2 ? atoi(argv[2]) : 0;
  Vtb_peer t; NetPeer p(seed); Rng r{uint64_t(seed) * 77777 + 5};
  if (argc > 3) p.log.open(argv[3], false);
  static StackState gs; static Fifo<16> go; NetLog gl; gl.who = "guest"; p.log.who = "peer";
  Stack g{gs, go, gl}; memcpy(gs.mac, p.s.host.peer_mac, 6); memcpy(gs.peer_mac, p.s.host.mac, 6);
  gs.ip = p.s.host.peer_ip; gs.peer_ip = p.s.host.ip;
  Frame in{}; int at = 0; uint64_t n = 0; t.reset = 1; t.por_n = 0;
  const uint64_t end = 100000000ull * (fault ? 14 : 3);
  for (; n < end; n++) {
    if (n == 20) t.por_n = 1;
    if (n == 50) t.reset = 0;
    if (n == 200000) gs.go = 1;
    const bool tv = t.tx_valid && t.tx_ready && !t.reset, rv = t.rx_valid && t.rx_ready && !t.reset;
    const uint8_t td = t.tx_data, rd = t.rx_data; const bool tl = t.tx_last, rl = t.rx_last;
    const uint8_t seen = fault == 5 && n > 1000000 && rl ? rd ^ 1 : rd;
    const bool was = t.ddr_rd, we = t.ddr_we; const uint32_t a = t.ddr_addr, b = t.ddr_burstcnt, e = t.ddr_be; const uint64_t d = t.ddr_din;
    t.clk = 1; t.eval();
    if (n > 5) p.clock(n, was, we, a, b, d, e);
    t.ddr_busy = p.s.busy; t.ddr_dout_ready = p.s.ready; t.ddr_dout = p.s.dout;
    if (tv) { p.chip_tx(n, td, tl); at++; if (tl) { at = 0; go.r++; } }
    if (rv) { p.chip_rx(n, seen, rl); in.b[in.len++] = rd; if (rl) { g.in(n, in.b, in.len); in.len = 0; } }
    if (tv || !t.tx_valid) {
      t.tx_valid = 0;
      if (!go.empty() && r.upto(3)) {
        Frame& f = go.get(); int len = f.len < 60 && fault != 1 ? 60 : f.len;
        if (fault == 2 && at == 0 && f.b[12] == 8 && f.b[13] == 0 && f.b[23] == 1) f.b[37] ^= 1;
        if (fault == 3 && at == 0 && f.b[23] == 1 && f.b[34] == 0 && f.len > 200) { f.b[100] ^= 1; f.b[102] ^= 1; uint8_t* q = f.b + 34; q[2] = q[3] = 0; Stack::wr16(q + 2, 0xFFFF ^ Stack::sum(q, f.len - 34)); }
        if (fault == 4 && f.b[23] == 1 && f.b[13] == 0) len = f.len + 20;
        if (fault == 6 && at == 0 && f.b[23] == 6 && f.len > 60) f.b[f.len - 1] ^= 4;
        t.tx_valid = 1; t.tx_data = f.b[at]; t.tx_last = at == len - 1;
      }
    }
    t.rx_ready = r.upto(3) != 0;
    t.clk = 0; t.eval();
    if (n % 1000 == 0) g.tick(n);
    if (g.done() && p.host.done() && go.empty() && n > 1000000 && n % 1000000 == 0) break;
    if (fault && p.log.errors) break;
  }
  bool ok = p.report(n); g.report(n); ok = ok && g.done() && !gl.errors;
  printf("%s tb_peer seed %d fault %d\n", ok ? "PASS" : "FAIL", seed, fault); return !ok;
}
