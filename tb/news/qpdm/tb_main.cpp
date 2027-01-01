// NWB-251 QPDM engine bench: plays a stream (the machine bench's log or a
// random one) into the host ports as mrx does, with the DDR3 answering at
// random latency, gaps and waits, and compares the frame memory and the
// Output Block words with the reference model's.
//   +stream= +init= (frame memory before) +expect= (after) +outw= (Output
//   Block words, one hex a line) +seed=
#include "Vnews_qpdm.h"
#include "verilated.h"
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

static Vnews_qpdm *t;
static uint64_t n_clk;
static long line_no;

[[noreturn]] static void die(const char *f, ...) {
  va_list ap; va_start(ap, f);
  printf("FAIL (stream line %ld, clock %lu): ", line_no, (unsigned long)n_clk);
  vprintf(f, ap); printf("\n"); exit(1);
}

static uint64_t rs = 1;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static int rr(int lo, int hi) { return lo + (int)(rnd() % (uint32_t)(hi - lo + 1)); }

static const int W = 2048, H = 1024;
static const uint32_t BASE = 0x30800000 >> 3;
static std::vector<uint8_t> fbm(W * H);

struct Ddr {
  struct Rd { uint64_t due; uint32_t a; int n; };
  std::deque<Rd> q;
  int hold = 0;
  bool waiting = false, h_rd = false, h_we = false; uint32_t h_a = 0; int h_n = 0, h_be = 0; uint64_t h_d = 0;
  uint64_t n_rd = 0, n_wr = 0;
  bool nrdy = false, nbusy = true; uint64_t ndout = 0;
  void step() {
    bool rd = t->m_rd, we = t->m_we, busy = t->m_busy;
    if (rd && we) die("DDR3 read and write together");
    if (waiting && (rd != h_rd || we != h_we || t->m_addr != h_a || t->m_burst != h_n ||
                    (we && (t->m_din != h_d || t->m_be != h_be))))
      die("a DDR3 command changed while it waited");
    waiting = (rd || we) && busy;
    h_rd = rd; h_we = we; h_a = t->m_addr; h_n = t->m_burst; h_d = t->m_din; h_be = t->m_be;
    if ((rd || we) && !busy) {
      uint32_t a = t->m_addr; int n = t->m_burst;
      if (a < BASE || a + n > BASE + W * H / 8 || n == 0 || n > 32) die("DDR3 access outside the frame memory: %x, %d", a, n);
      if (t->split && ((a - BASE) & 255) < 160 && ((a - BASE) & 255) + n > 160) die("a burst across pixel 1280: %x, %d", a, n);
      if (rd) {
        if (q.size() >= 4) die("too many reads open");
        q.push_back({n_clk + (uint64_t)rr(12, 70), a - BASE, n}); n_rd++;
      } else {
        if (n != 1) die("write burst of %d", n);
        for (int i = 0; i < 8; i++) if (t->m_be >> i & 1) fbm[(a - BASE) * 8 + i] = t->m_din >> (8 * i);
        n_wr++;
      }
    }
    nrdy = false; ndout = (uint64_t)rnd() << 32 | rnd();
    if (!q.empty() && q[0].due <= n_clk && rr(0, 99) >= 12) {
      nrdy = true;
      memcpy(&ndout, &fbm[q[0].a * 8], 8);
      q[0].a++; if (!--q[0].n) q.pop_front();
    }
    if (hold) hold--; else if (rnd() % 3000 == 0) hold = rnd() % 300;
    nbusy = hold || rr(0, 99) < 25;
  }
  void drive() { t->m_rdy = nrdy; t->ddr_dout = ndout; t->m_busy = nbusy; }
} ddr;

static void tick() {
  t->eval(); ddr.step();
  t->clk = 1; t->eval();
  ddr.drive();
  t->vs = (n_clk % 40000) < 300;
  t->clk = 0; t->eval(); n_clk++;
}

// one access as the 68030 makes it: sel until ack, with a time-out at the
// bus error of the core (20 us)
static int max_hold;
static uint16_t bus(bool we, int off, uint16_t d) {
  t->sel = 1; t->we = we; t->off = off >> 1; t->wd = d;
  int n = 0;
  do { tick(); if (++n > 2000) die("no answer to an access at %02x (bus error)", off); } while (!t->ack);
  if (n > max_hold) max_hold = n;
  uint16_t r = t->rd;
  t->sel = 0; tick();
  for (int i = rr(0, 6); i > 0; i--) tick();
  return r;
}
static uint16_t status() { return bus(false, 0x38, 0); }

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  t = new Vnews_qpdm;
  const char *a;
  std::string stream, init, expect, outw;
  if ((a = Verilated::commandArgsPlusMatch("seed="))[0]) rs = strtoull(a + 6, 0, 0) * 2654435761u + 1;
  if ((a = Verilated::commandArgsPlusMatch("stream="))[0]) stream = a + 8;
  if ((a = Verilated::commandArgsPlusMatch("init="))[0]) init = a + 6;
  if ((a = Verilated::commandArgsPlusMatch("expect="))[0]) expect = a + 8;
  if ((a = Verilated::commandArgsPlusMatch("outw="))[0]) outw = a + 6;
  if (!init.empty()) {
    FILE *f = fopen(init.c_str(), "rb"); if (!f || fread(fbm.data(), 1, fbm.size(), f) != fbm.size()) die("no %s", init.c_str());
    fclose(f);
  }
  std::vector<uint16_t> want_out;
  if (!outw.empty()) {
    FILE *f = fopen(outw.c_str(), "r"); unsigned v;
    if (!f) die("no %s", outw.c_str());
    while (fscanf(f, "%x", &v) == 1) want_out.push_back(v);
    fclose(f);
  }

  t->por_n = 0; t->rst_n = 0; t->sel = 0;
  t->split = rnd() & 1;        // bursts cut at pixel 1280, as with both color boards
  for (int i = 0; i < 20; i++) tick();
  t->por_n = 1;
  for (int i = 0; i < 20; i++) tick();
  t->rst_n = 1;
  for (int i = 0; i < 20; i++) tick();

  FILE *sf = fopen(stream.c_str(), "r");
  if (!sf) die("no stream %s", stream.c_str());
  char ln[256];
  size_t n_out = 0; uint64_t n_ins = 0, n_bin = 0, n_wait = 0;
  bool blk_first = true;     // as mrx: DREQ before the first word of a block
  while (fgets(ln, sizeof ln, sf)) {
    line_no++;
    char k; unsigned x, y;
    int n = sscanf(ln, " %c %x %x", &k, &x, &y);
    if (n < 2) continue;
    switch (k) {
      case 'I':       // each word waits for room
        while (!(status() & 0x4000)) n_wait++;
        bus(true, 0x00, x); n_ins++; blk_first = true; break;
      case 'B':
        for (int i = 0; blk_first && !(status() & 0x8000); i++) if (i > 1000000) die("no DREQ for Block In");
        blk_first = false;
        bus(true, 0x02, x); n_bin++; break;
      case 'b': {
        for (int i = 0; blk_first && !(status() & 0x8000); i++) if (i > 1000000) die("no DREQ for Block Out");
        blk_first = false;
        uint16_t r = bus(false, 0x02, 0);
        if (n_out < want_out.size() && r != want_out[n_out]) die("Output Block word %zu: %04x, the model %04x", n_out, r, want_out[n_out]);
        n_out++; break;
      }
      case 'A': bus(true, 0x04, x); break;
      case 'D': bus(true, 0x06, x); break;
      case '1': if (x >= 0x30) bus(true, x, y); break;
      default: break;     // palette and control are the board's
    }
  }
  fclose(sf);
  if (n_out != want_out.size()) die("%zu Output Block words read, the model gave %zu", n_out, want_out.size());
  // until the engine is idle with nothing queued
  int idle = 0;
  for (int i = 0; i < 4000000 && idle < 3; i++) idle = (status() & 0x0400) ? idle + 1 : 0;
  if (idle < 3) die("the engine does not come to rest");
  for (int i = 0; i < 200; i++) tick();

  if (!expect.empty()) {
    std::vector<uint8_t> e(W * H);
    FILE *f = fopen(expect.c_str(), "rb"); if (!f || fread(e.data(), 1, e.size(), f) != e.size()) die("no %s", expect.c_str());
    fclose(f);
    long bad = 0, first = -1;
    for (size_t i = 0; i < e.size(); i++) if (e[i] != fbm[i]) { if (first < 0) first = i; bad++; }
    if (bad) die("%ld pixels differ from the model; first at %ld,%ld: %02x, the model %02x", bad, first % W, first / W,
                 fbm[first], e[first]);
  }
  printf("PASS %lu instruction words, %lu block words in, %zu out, %lu DDR3 reads, %lu writes, %lu clocks, "
         "longest bus hold %d%s\n", (unsigned long)n_ins, (unsigned long)n_bin, n_out, (unsigned long)ddr.n_rd,
         (unsigned long)ddr.n_wr, (unsigned long)n_clk, max_hold, t->split ? ", split at 1280" : "");
  delete t;
  return 0;
}
