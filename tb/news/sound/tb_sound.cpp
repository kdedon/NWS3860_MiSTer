// Plays sounds through news_sound the way the NEWS-OS driver does, and
// compares each output sample, and its time, with a decoder written apart.
#include "Vnews_sound.h"
#include "verilated.h"
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <random>
#include <vector>

typedef std::vector<uint8_t> Bytes;
struct Frame { int l, r; };
typedef std::vector<Frame> Frames;

static Vnews_sound *d;
static uint64_t now;
static std::mt19937 rng;
static int seed;
static int rnd(int n) { return rng() % n; }
static const double HZ = CLK_HZ;

static void fail(const char *what, long a = 0, long b = 0) {
  printf("FAIL %s: %ld, expected %ld, clock %lu\n", what, a, b, now);
  exit(1);
}
static void eq(const char *what, long a, long b) { if (a != b) fail(what, a, b); }

// ------------------------------------------------------------ output check
static struct {
  bool on = false, locked = false;
  Frames f;
  double t0 = 0, per = 0;
  size_t first = 0, next = 0;
  int l = 0, r = 0, tol = 0;
  Frames got;
} mon;

static void watch(const Frames &f, double rate, int tol = 0) {
  mon.tol = tol; mon.got.assign(f.size(), {0, 0});
  mon.f = f; mon.per = HZ / rate; mon.locked = false; mon.next = 0; mon.l = mon.r = 0;
  mon.first = 0;
  while (mon.first < f.size() && !f[mon.first].l && !f[mon.first].r) mon.first++;
  if (mon.first == f.size()) fail("test data is silence");
  mon.on = true;
}
static double end_time() { return mon.t0 + mon.f.size() * mon.per; }

static void sample() {
  int l = (int16_t)d->aud_l, r = (int16_t)d->aud_r;
  if (!mon.on) return;
  bool change = l != mon.l || r != mon.r;
  mon.l = l; mon.r = r;
  if (!mon.locked) {
    if (!change) return;
    mon.locked = true;
    mon.t0 = now - mon.first * mon.per;
    mon.next = mon.first;
  } else if (change) {
    double k = (now - mon.t0) / mon.per;
    if (fabs(k - round(k)) * mon.per > 70) fail("sample time, clocks off", (long)((k - round(k)) * mon.per), 0);
  }
  if (mon.next < mon.f.size() && now >= mon.t0 + (mon.next + 0.5) * mon.per) {
    mon.got[mon.next] = {l, r};
    if (abs(l - mon.f[mon.next].l) > mon.tol || abs(r - mon.f[mon.next].r) > mon.tol) {
      printf("sample %zu of %zu: %d %d, expected %d %d\n", mon.next, mon.f.size(), l, r, mon.f[mon.next].l, mon.f[mon.next].r);
      fail("sample");
    }
    mon.next++;
  }
}

static void clk(int n = 1) {
  while (n--) {
    d->clk = 0; d->eval();
    d->clk = 1; d->eval();
    now++;
    sample();
  }
}

// ------------------------------------------------------------ bus
static int bus(bool we, int a, int v) {
  d->sel = 1; d->we = we; d->addr = a; d->wd = v;
  int n = 0;
  do { clk(); if (++n > 20) fail("no acknowledge", a); } while (!d->ack);
  int q = d->rd;
  d->sel = 0; d->wd = rnd(256); d->addr = rnd(8);
  clk();
  if (d->ack) fail("second acknowledge", a);
  clk(rnd(4));
  return q;
}
static void wr(int a, int v) { bus(true, a, v); }
static int rd(int a) { return bus(false, a, 0); }

static void setup(int mode, int info = 0, int layout = 0) {
  wr(0, 0);
  wr(1, mode); wr(1, mode & 0x40 ? 31 : 3); wr(1, info); wr(1, layout);
  wr(2, 0x40);
  wr(4, 0x10);
}
static void start() { wr(4, 0); wr(4, 3); wr(4, 1); }

// ------------------------------------------------------------ reference
static int vol_mode[2] = {4, 4}, vol_lvl[2] = {63, 63};
static int gain(int ch, int s) {
  int m = vol_mode[ch];
  double g = !(m & 4) ? 0 : m & 8 ? 1 : pow(10, -(m & 16 ? 32.0 : (63 - vol_lvl[ch]) / 2.0) / 20);
  return (int)floor(s * round(g * 32768) / 32768);
}
static void volume(int ch, int mode, int lvl) {
  wr(7, ch | mode); wr(6, lvl);
  if (ch < 2) { vol_mode[ch] = mode; vol_lvl[ch] = lvl; }
}

static Frames ref_pcm(const Bytes &b, bool st, bool w16) {
  Frames f;
  size_t fs = (st ? 2 : 1) * (w16 ? 2 : 1);
  for (size_t i = 0; i < b.size(); i += fs) {
    auto at = [&](size_t k) { return i + k < b.size() ? b[i + k] : 0; };
    auto s = [&](int c) { return w16 ? (int16_t)(at(2 * c) * 256 + at(2 * c + 1)) : (int8_t)at(c) * 256; };
    f.push_back({gain(0, s(0)), gain(1, s(st ? 1 : 0))});
  }
  return f;
}

// One sector of 18 sound groups, unit after unit.
struct Adpcm {
  int h[2][2] = {{0, 0}, {0, 0}};
  double low[2] = {0, 0};
  // one pole and one zero, unit gain at 0 Hz
  int soft(int c, int coding, int s) {
    static const double G[4] = {0.42218, 0.63049, 0.79999, 0}, H[4] = {0.11066, 0, 0.0119, 0};
    if (!(coding & 0x40)) { low[c] = s; return s; }
    int r = coding >> 2 & 3;
    low[c] += G[r] * (s - low[c]);
    return (int)lround(low[c] + H[r] * (s - low[c]));
  }
  void group(const uint8_t *g, int coding, int route, Frames &out) {
    static const int K1[4] = {0, 960, 1840, 1568}, K2[4] = {0, 0, -832, -880};
    bool st = coding & 1, b8 = coding & 0x10;
    int units = b8 ? 4 : 8, pcm[8][28];
    for (int u = 0; u < units; u++) {
      int par = g[u < 4 ? u : u + 4], c = st ? u & 1 : 0;
      for (int i = 0; i < 28; i++) {
        const uint8_t *w = g + 16 + 4 * i;
        int v = b8 ? w[u] : (u & 1 ? w[u / 2] >> 4 : w[u / 2] & 15), top = b8 ? 8 : 4;
        if (v >= 1 << (top - 1)) v -= 1 << top;
        int s = v * (1 << (16 - top)) / (1 << (par & 15));
        s += (K1[par >> 4] * h[c][0] + K2[par >> 4] * h[c][1]) / 1024;
        s = s > 32767 ? 32767 : s < -32768 ? -32768 : s;
        h[c][1] = h[c][0]; h[c][0] = s;
        pcm[u][i] = s;
      }
    }
    for (int u = 0; u < units; u += st ? 2 : 1)
      for (int i = 0; i < 28; i++) {
        int l = soft(0, coding, pcm[u][i]), r = st ? soft(1, coding, pcm[u + 1][i]) : l;
        int a = route & 0x80 ? 0 : route & 0x20 ? r : l, b = route & 0x40 ? 0 : route & 0x10 ? l : r;
        out.push_back({gain(0, a), gain(1, b)});
      }
  }
};

static Bytes noise(size_t n) {
  Bytes b(n);
  for (auto &x : b) x = rng();
  if (n) b[0] = 0x55;
  return b;
}
static void add_group(Bytes &b, bool b8, bool loud) {
  Bytes g = noise(128);
  for (int u = 0; u < 8; u++) {
    int p = rnd(4) << 4 | (loud ? rnd(3) : 2 + rnd(b8 ? 7 : 11));
    g[u < 4 ? u : u + 4] = p; g[u < 4 ? u + 4 : u + 8] = p;
  }
  b.insert(b.end(), g.begin(), g.end());
}

// ------------------------------------------------------------ the driver
static int wait_irq(double limit) {
  uint64_t t = now;
  while (!d->irq) { clk(); if (now - t > limit) fail("no interrupt"); }
  int c = rd(3);
  if (!(c & 0x80)) fail("cause without bit 7", c);
  wr(2, 0x40); wr(3, 0);
  clk(3);
  if (d->irq && !(c & 4)) fail("interrupt with all causes off", c);
  return c & 0x1F;
}

static void play(const Bytes &b, size_t limit = 31744) {
  size_t pos = 0;
  bool going = false;
  for (;;) {
    int room = limit - rd(1) * 1024;
    while (room-- > 0 && pos < b.size()) wr(5, b[pos++]);
    if (!going) { if (d->irq) fail("early interrupt"); start(); going = true; }
    bool last = pos == b.size();
    wr(2, last ? 0x46 : 0x4E);
    int c = wait_irq(HZ * 10);
    if (c & 4) fail("decoder stopped");
    if (c & 8) { if (last) fail("write request while off"); if (rd(1) >= 31) fail("early write request"); }
    if (c & 2) {
      if (!last) fail("FIFO ran empty");
      break;
    }
  }
}

static void finish() {                  // after the empty interrupt
  if (mon.next != mon.f.size()) fail("samples played", mon.next, mon.f.size());
  if (fabs(now - end_time()) > 120) fail("time of the end, clocks off", (long)(now - end_time()), 0);
  mon.on = false;
  wr(0, 0);
  clk(4);
  eq("silence after a reset", d->aud_l | d->aud_r, 0);
}

// ------------------------------------------------------------ tests
static void t_regs() {
  eq("id", rd(0) & 15, 3);
  setup(0xD2);
  eq("status, empty", rd(2), 0x80);
  std::deque<uint8_t> q;
  for (int round = 0; round < 3; round++) {
    int n = round == 1 ? 40000 : 5000 + rnd(9000);
    for (int i = 0; i < n; i++) {
      int v = rnd(256);
      wr(5, v);
      if (q.size() < 32768) q.push_back(v);
      if (i % 97 == 0 || (q.size() & 1023) < 2 || q.size() > 32766) {
        int kb = q.size() / 1024;
        eq("residue", rd(1), kb > 31 ? 31 : kb);
        eq("status", rd(2), (q.size() < 32768 ? 0x80 : 0) | 0x40);
        wr(2, 0x48); clk(2);
        eq("write request", d->irq, kb < 31);
        eq("cause", rd(3), kb < 31 ? 0x88 : 0);
        wr(2, 0x40);
      }
    }
    n = round == 2 ? q.size() : rnd(q.size());
    while (n--) { eq("read back", rd(5), q.front()); q.pop_front(); }
  }
  eq("read when empty", rd(5), 0);
  eq("status, empty again", rd(2), 0x80);
  wr(2, 0x46); clk(2);
  eq("empty, stopped", d->irq, 1);
  for (int i = 0; i < 3000; i++) wr(5, i);
  wr(0, 0); wr(1, 0xD2);
  eq("residue after a reset", rd(1), 0);
  eq("enables after a reset", rd(3), 0);
  clk(2);
  eq("interrupt after a reset", d->irq, 0);
}

static const int RATE_PCM[4] = {0xE, 0xC, 0xA, 2}, RATE_XA[3] = {0, 4, 8};
static const double RATES[4] = {37800, 18900, 9450, 8000};

static void t_pcm() {
  for (int fmt = 0; fmt < 4; fmt++)
    for (int rate = 0; rate < 4; rate++) {
      bool st = fmt & 1, w16 = fmt & 2;
      static const int MODES[4] = {4, 4, 0x0C, 0x14};
      volume(0, MODES[rnd(4)], 30 + rnd(34)); volume(1, MODES[rnd(4)], rnd(64));
      volume(2, 0, 0); volume(3, 4, 5);
      Bytes b = noise((rate == 0 ? 33000 : 300) + rnd(40));
      setup(0x80 | 0x40 | st << 5 | w16 << 4 | RATE_PCM[rate]);
      watch(ref_pcm(b, st, w16), RATES[rate]);
      play(b);
      finish();
    }
  volume(0, 0, 63);
  Bytes b = noise(200);
  setup(0xF2); watch(ref_pcm(b, true, true), 8000); play(b); finish();
  volume(0, 4, 63); volume(1, 4, 63);
}

static void t_adpcm(bool b8, bool st, int rate, bool sub, int route, int sectors, int emph = 0) {
  int coding = RATE_XA[rate] | b8 << 4 | st;
  Bytes b;
  Frames f;
  Adpcm ref;
  for (int s = 0; s < sectors; s++) {
    if (sub) {
      Bytes h = noise(8);
      if (emph) coding = (coding & ~0x40) | (s + emph & 1) << 6;
      h[3] = coding; h[7] = coding;
      b.insert(b.end(), h.begin(), h.end());
    }
    if (emph && !sub) coding |= 0x40;
    for (int g = 0; g < 18; g++) {
      add_group(b, b8, rnd(3) == 0);
      ref.group(&b[b.size() - 128], coding, route, f);
    }
    if (sub) { Bytes t = noise(24); b.insert(b.end(), t.begin(), t.end()); }
  }
  // in 2336 mode the coding set beforehand must not matter
  setup(0x40 | (st ? 0x20 : 0) | RATE_PCM[rate], sub ? coding ^ 0x15 : coding, route | (sub ? 8 : 0xD));
  eq("status, idle decoder", rd(2) & 0x30, 0x10);
  watch(f, RATES[rate], emph ? 3 : 0);
  play(b);
  eq("decoder busy", rd(2) & 0x30, 0x20);
  finish();
}

// Response of the de-emphasis against the 50/15 us network, with a sine of
// its own on each side; the second of two sectors is measured.
static void t_response(int rate) {
  static const int BIN[3][2] = {{30, 404}, {202, 30}, {404, 202}};   // of 1008 samples
  for (auto &bin : BIN) {
    Bytes b;
    Frames f;
    Adpcm ref;
    int coding = RATE_XA[rate] | 0x51, t = 0;
    for (int g = 0; g < 36; g++) {
      Bytes a(128, 0);
      for (int u = 0; u < 4; u++)
        for (int i = 0; i < 28; i++)
          a[16 + 4 * i + u] = (int8_t)lround(80 * cos(2 * M_PI * bin[u & 1] * (t + i + 28 * (u / 2)) / 1008));
      t += 56;
      b.insert(b.end(), a.begin(), a.end());
      ref.group(&b[b.size() - 128], coding, 0, f);
    }
    setup(0x60 | RATE_PCM[rate], coding, 0xD);
    watch(f, RATES[rate], 3);
    play(b);
    finish();
    for (int c = 0; c < 2; c++) {
      double re = 0, im = 0, hz = bin[c] * RATES[rate] / 1008, w = 2 * M_PI * hz;
      for (int i = 1008; i < 2016; i++) {
        double v = c ? mon.got[i].r : mon.got[i].l, p = 2 * M_PI * bin[c] * i / 1008;
        re += v * cos(p); im += v * sin(p);
      }
      double db = 20 * log10(hypot(re, im) / 504 / (80 * 256));
      double want = 10 * log10((1 + w * w * 225e-12) / (1 + w * w * 2500e-12));
      if (seed == 1) printf("  %5.0f Hz at %5.0f: %6.2f dB, 50/15 us %6.2f dB\n", hz, RATES[rate], db, want);
      if (fabs(db - want) > 0.4) fail("response, hundredths of a dB", lround(db * 100), lround(want * 100));
    }
  }
}

// A file end in the middle, then zeros, as the driver leaves it.
static void t_short() {
  for (int n : {1, 3, 5, 8, 9, 100, 135, 136, 137, 2313, 2335, 2340}) {
    Bytes b(n);
    for (int i = 0; i < n; i += 2336) if (i + 3 < n) b[i + 3] = 4;
    setup(0x4C, 4, 8);
    for (auto x : b) wr(5, x);
    start();
    wr(2, 0x46);
    int c = wait_irq(HZ / 18900 * (4200 + 300));
    eq("cause at a short end", c, 2);
    eq("residue at a short end", rd(2) & 0x40, 0);
  }
}

static void t_bad() {
  for (int coding : {0x02, 0x20, 0x0C, 0x42}) {
    setup(0x4E, 0, 8);
    Bytes b(2336); b[3] = coding;
    for (auto x : b) wr(5, x);
    start();
    wr(2, 0x4E);
    uint64_t t = now;
    int c;
    if (coding == 0x42) { wr(2, 0x40); clk(5000); eq("held off", d->irq, 0); wr(2, 0x44); }
    while (!((c = rd(3)) & 4)) if (now - t > 100000) fail("bad coding not reported", coding);
    eq("interrupt", d->irq, 1);
    eq("status, bad data", rd(2) & 0xF0, 0xD0);
    wr(3, 0);
    eq("stop cleared", rd(3) & 4, 0);
    setup(0x4E, 0, 8);
    eq("status after a reset", rd(2), 0x90);
  }
}

static void t_record(int mode, double rate, int bytes) {
  setup(mode);
  wr(2, 0x51); start();
  uint64_t t = now;
  for (int i = 0; i < 2; i++) {
    int c = wait_irq(HZ / rate * 4200);
    eq("cause, read", c, 0x10);
    eq("status, recording", rd(2) & 0xC0, 0xC0);
    int kb = rd(1);
    eq("residue, read", kb, 4);
    for (int k = 0; k < kb * 1024; k++) eq("recorded", rd(5), 0);
    wr(2, 0x51);
  }
  double want = 8192 / bytes / rate * HZ;
  double took = now - t;
  if (took < want - HZ / rate || took > want + 60000) fail("time to record", (long)took, (long)want);
  wr(2, 0x41);                          // now let it run over
  eq("cause, full", wait_irq(HZ / rate * 34000 / bytes), 1);
  eq("residue, full", rd(1), 31);
  eq("status, full", rd(2) & 0xC0, 0x80);
  for (int k = 0; k < 32768; k++) if (rd(2) & 0x80) rd(5);
}

// Pause: stop, read the rest back, trim it to a frame, go on.
static void t_pause() {
  Bytes b = noise(4000);
  setup(0xFC);
  Frames f = ref_pcm(b, true, true);
  for (auto x : b) wr(5, x);
  watch(f, 18900); start();
  clk(HZ / 48);
  mon.on = false;
  wr(4, 0x10);
  Bytes rest;
  while (rd(2) & 0x40) rest.push_back(rd(5));
  if (rest.size() % 4 || rest.size() >= 4000 || rest.empty()) fail("bytes left after a pause", rest.size());
  eq("bytes left", !std::equal(rest.begin(), rest.end(), b.end() - rest.size()), 0);
  for (auto x : rest) wr(5, x);
  watch(Frames(f.end() - rest.size() / 4, f.end()), 18900);
  start(); wr(2, 0x46);
  eq("cause after a pause", wait_irq(HZ), 2);
  finish();
  // audio off mutes, and the sound goes on
  setup(0xFC);
  for (auto x : b) wr(5, x);
  wr(4, 2); clk(HZ / 960);
  eq("audio off", d->aud_l | d->aud_r, 0);
  // the driver's reset sequence reads the FIFO until it is empty
  wr(4, 0); wr(4, 0x10);
  int n = 0;
  while (rd(2) & 0x40) { rd(5); if (++n > 4000) fail("FIFO does not empty"); }
}

static void t_beep(int high) {
  wr(0, 0); clk(3);
  d->beep_high = high;
  d->beep = 1; clk(); d->beep = 0;
  int edges = 0, old = 0;
  uint64_t t = now, last = 0;
  for (int i = 0; i < HZ * 0.057; i++) {
    clk();
    int v = (int16_t)d->aud_l;
    if (v != (int16_t)d->aud_r) fail("beep on one side");
    if ((v > 0) != (old > 0)) { edges++; last = now; }
    old = v;
  }
  eq("beep ends", old, 0);
  eq("beep half periods", edges / 2, high ? 100 : 50);
  if (last - t > HZ * 0.0501 || last - t < HZ * 0.049) fail("beep length", last - t);
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  seed = argc > 1 ? atoi(argv[1]) : 1;
  rng.seed(seed);
  d = new Vnews_sound;
  d->rst_n = 0; clk(5); d->rst_n = 1; clk(2);
  eq("silence after power-up", d->aud_l | d->aud_r, 0);
  t_regs();
  {                                     // the first sound: no volume written yet
    Bytes b = noise(400);
    setup(0xD2); watch(ref_pcm(b, false, true), 8000); play(b); finish();
  }
  t_pcm();
  for (int k = 0; k < 4; k++) t_adpcm(false, k & 1, k == 3 ? 2 : k % 3, k & 2, 0, k == 1 ? 15 : 2);
  t_adpcm(true, true, 0, false, 0, 16);
  t_adpcm(true, false, 0, true, 0, 2);
  volume(0, 4, 50); volume(1, 4, 41);
  for (int r : {0x10, 0x20, 0x30, 0x40, 0x80}) t_adpcm(rnd(2), true, 0, rnd(2), r, 1);
  volume(0, 4, 63); volume(1, 4, 63);
  for (int rate = 0; rate < 3; rate++) {
    t_adpcm(false, rate != 1, rate, false, rate == 2 ? 0x20 : 0, 1, 1);
    t_response(rate);
  }
  t_adpcm(true, true, 0, true, 0, 4, 1);           // on and off by sector
  t_short();
  t_bad();
  t_record(0x92, 8000, 2);
  t_record(0xBE, 37800, 4);
  t_record(0x8C, 18900, 1);
  t_pause();
  t_beep(0);
  t_beep(1);
  d->final();
  printf("PASS sound, seed %d, %.0f M clocks\n", seed, now / 1e6);
  return 0;
}
