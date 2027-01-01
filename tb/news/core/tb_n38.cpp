#include "Vtb_n38.h"
#include "verilated.h"
#include "verilated_save.h"
#include "dmacheck.h"
#include "netpeer.h"
#include <cstdio>
#include <deque>
#include <memory>
#include <string>

static std::string arg(VerilatedContext& c, const char* name) {
  const std::string p = std::string("+") + name + "=", a = c.commandArgsPlusMatch((std::string(name) + "=").c_str());
  return a.empty() ? "" : a.substr(p.size());
}

int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv);
  Vtb_n38 t{&ctx};
  const std::string save = arg(ctx, "save"), from = arg(ctx, "restore"), ev = arg(ctx, "every");
  const uint64_t every = ev.empty() ? 288000000 : std::stoull(ev);
  std::deque<std::string> kept;
  NetPeer net; t.reopen = 0; t.ddr_busy = 0; t.ddr_dout_ready = 0;
  if (!from.empty()) {
    VerilatedRestore in; in.open(from.c_str());
    if (!in.isOpen()) { printf("FAIL no snapshot %s\n", from.c_str()); return 1; }
    in >> t; in.close();
    t.reopen = 1; t.eval(); t.reopen = 0; t.eval();
    if (t.net_on && !net.load((from + ".net").c_str())) printf("no state of the peer for %s: it starts anew\n", from.c_str());
    printf("[clock %lu] restored\n", (unsigned long)t.n);
  }
  std::unique_ptr<DmaCheck> dma;
  if (!arg(ctx, "dma").empty()) dma.reset(new DmaCheck(*t.rootp, arg(ctx, "hd"), arg(ctx, "mo"), arg(ctx, "dma")));
  if (const std::string pc = arg(ctx, "pcap"); !pc.empty()) net.log.open(pc.c_str(), !from.empty());
  t.eval();
  while (!ctx.gotFinish()) {
    if (dma) dma->clock(t.n);
    if (t.net_on) {
      const bool rd = t.ddr_rd, we = t.ddr_we, tv = t.net_tx_take, rv = t.net_rx_take, tl = t.net_tx_last, rl = t.net_rx_last;
      const uint32_t a = t.ddr_addr, b = t.ddr_burstcnt, be = t.ddr_be; const uint64_t d = t.ddr_din, n = t.n;
      const uint8_t td = t.net_tx_data, rx = t.net_rx_data;
      t.clk = 1; t.eval();
      if (n > 30) net.clock(n, rd, we, a, b, d, be);
      if (tv) net.chip_tx(n, td, tl);
      if (rv) net.chip_rx(n, rx, rl);
      t.ddr_busy = net.s.busy; t.ddr_dout_ready = net.s.ready; t.ddr_dout = net.s.dout;
    } else { t.clk = 1; t.eval(); }
    t.clk = 0; t.eval();
    if (!save.empty() && t.n % every == 0) {
      const std::string name = save + "." + std::to_string(t.n), tmp = name + ".part";
      VerilatedSave out; out.open(tmp.c_str()); out << t; out.close();
      if (t.net_on) net.save((name + ".net").c_str());
      rename(tmp.c_str(), name.c_str()); kept.push_back(name);
      if (kept.size() > 3) { remove(kept.front().c_str()); remove((kept.front() + ".net").c_str()); kept.pop_front(); }
    }
  }
  if (dma) dma->done(t.n);
  if (t.net_on) net.report(t.n);
  t.final(); return 0;
}
