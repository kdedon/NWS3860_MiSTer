// NWB-225A bench: raster operations against a model that works on pixels,
// scan-out against the raster, the frame memory and the palette.
//
// The operations are set up with the register sequences of the NEWS-OS
// (mrx) and monitor drivers. The DDR3 answers with random latency, gaps
// and waits; the font memory gives data only with the ack.
//
// With +two= the board is the NWB-225A and the NWB-251 at once: the NWB-251
// in slot 7, its frame memory at 30E00000, a QPDM stream (+two= the stream,
// +init2= before, +expect2= after, +outw2= the Output Block words, all from
// the QPDM model) played into it between the NWB-225A's accesses, each
// board against its own model, and the scan-out changed from one board to
// the other a whole frame at a time.
#include "Vnews_nwb225.h"
#include "Vnews_nwb225___024root.h"
#include "verilated.h"
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

static Vnews_nwb225 *t;
static uint64_t n_clk, n_pix;
static double clk_ps = 1e6 / 100.0, pix_ps = 1e6 / 86.748113, next_clk, next_pix;
static std::string phase = "start";

[[noreturn]] static void die(const char *f, ...) {
  va_list ap; va_start(ap, f);
  printf("FAIL (%s, clock %lu): ", phase.c_str(), (unsigned long)n_clk);
  vprintf(f, ap); printf("\n"); exit(1);
}

static uint64_t rs = 1;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static int rr(int lo, int hi) { return lo + (int)(rnd() % (uint32_t)(hi - lo + 1)); }
static uint64_t rnd64() { return (uint64_t)rnd() << 32 | rnd(); }

// ---------------------------------------------------------------- memories
static const int W = 2048, H = 1024;
static const uint32_t BASE = 0x30800000 >> 3, BASE2 = 0x30E00000 >> 3;
static std::vector<uint8_t> fbm(W * H);           // as the DDR3 holds it: a byte a pixel
static std::vector<uint8_t> fbm2(W * H);          // the NWB-251's, with two
static bool two;
static uint64_t n_reg[2], n_turns;                // DDR3 commands to each board's memory, and changes between them
static int last_reg = -1;
static std::vector<uint32_t> font(0x40000);       // at 7F00000 of the SDRAM
#ifdef INTER
// Both boards in one 4 MB of 4096-byte lines at 31000000: A 0-1279, B 0-1279,
// A 1280-2047, B 1280-2047. pm is what the DDR3 holds; fbm and fbm2 follow it.
static const uint32_t REGION = 0x31000000 >> 3;
static std::vector<uint8_t> pm(4096 * H);
static uint32_t phys_byte(int reg, uint32_t off) {     // a board's byte to the region's
  uint32_t y = off / W, x = off % W;
  return y * 4096 + (x < 1280 ? reg * 1280 + x : 2560 + reg * 768 + x - 1280);
}
static void to_phys() {
  for (uint32_t i = 0; i < (uint32_t)(W * H); i++) { pm[phys_byte(0, i)] = fbm[i]; pm[phys_byte(1, i)] = fbm2[i]; }
}
#define LADDR t->l_addr
#define REGION_W REGION
#define WQ_V t->rootp->tb_three__DOT__u_fbc__DOT__wq_v
#else
#define LADDR t->ddr_addr
#define REGION_W 0
#define WQ_V t->rootp->news_nwb225__DOT__wq_v
#endif

struct Ddr {
  struct Rd { uint64_t due; uint32_t a; int n; };
  std::deque<Rd> q;
  int lat_lo = 20, lat_hi = 60, busy_pct = 25, gap_pct = 12, hold = 0, wleft = 0;
  bool calm = false;
  uint32_t wa = 0, pa = 0; int wreg = 0;
  uint64_t n_rd = 0, n_wr = 0, beats = 0;
  // the command that waits, which must not change
  bool waiting = false, h_rd = false, h_we = false; uint32_t h_a = 0; int h_n = 0, h_be = 0; uint64_t h_d = 0;

  // Before the rising edge, with settled outputs; inputs the device samples at the edge were set the step before.
  void step() {
    if (!t->por_n) { q.clear(); wleft = 0; waiting = false; t->ddr_busy = 1; t->ddr_dout_ready = 0; return; }
    bool rd = t->ddr_rd, we = t->ddr_we, busy = t->ddr_busy;
    if (rd && we) die("DDR3 read and write together");
    if (waiting && (rd != h_rd || we != h_we || t->ddr_addr != h_a || t->ddr_burst != h_n || (we && (t->ddr_din != h_d || t->ddr_be != h_be))))
      die("a DDR3 command changed while it waited");
    waiting = (rd || we) && busy;
    h_rd = rd; h_we = we; h_a = t->ddr_addr; h_n = t->ddr_burst; h_d = t->ddr_din; h_be = t->ddr_be;
    if ((rd || we) && !busy) {
      uint32_t a = LADDR; int n = t->ddr_burst;
      int reg = two && a >= BASE2;
      uint32_t b = reg ? BASE2 : BASE;
      if (!(we && wleft) && (a < b || a + n > b + W * H / 8 || n == 0)) die("DDR3 access outside the frame memory: %x, %d", a, n);
      if (two && !(we && wleft) && ((a - b) & 255) < 160 && ((a - b) & 255) + n > 160) die("a burst across pixel 1280: %x, %d", a, n);
#ifdef INTER
      if (!(we && wleft) && t->ddr_addr != REGION + phys_byte(reg, (a - b) * 8) / 8)
        die("board %d word %x at DDR3 %x, not %x", reg, a - b, t->ddr_addr, REGION + phys_byte(reg, (a - b) * 8) / 8);
#endif
      if (!(we && wleft)) { n_reg[reg]++; if (last_reg >= 0 && reg != last_reg) n_turns++; last_reg = reg; }
      if (rd) {
        if (wleft) die("a read inside a write burst");
        if (q.size() >= 8) die("too many reads open");
#ifdef INTER
        q.push_back({n_clk + (calm ? 30 : rr(lat_lo, lat_hi)), t->ddr_addr - REGION, n}); n_rd++;
#else
        q.push_back({n_clk + (calm ? 30 : rr(lat_lo, lat_hi)), (a - b) | (uint32_t)reg << 31, n}); n_rd++;
#endif
      } else {
        if (!wleft) { wa = a - b; pa = t->ddr_addr - REGION_W; wreg = reg; wleft = n; n_wr++; }
        std::vector<uint8_t> &m = wreg ? fbm2 : fbm;
        for (int i = 0; i < 8; i++) if (t->ddr_be >> i & 1) m[wa * 8 + i] = t->ddr_din >> (8 * i);
#ifdef INTER
        for (int i = 0; i < 8; i++) if (t->ddr_be >> i & 1) pm[pa * 8 + i] = t->ddr_din >> (8 * i);
#endif
        wa++; pa++; wleft--;
      }
    }
    nrdy = false; ndout = rnd64();
    if (!q.empty() && q[0].due <= n_clk && (calm || rr(0, 99) >= gap_pct)) {
      nrdy = true; beats++;
#ifdef INTER
      memcpy(&ndout, &pm[q[0].a * 8], 8);
#else
      memcpy(&ndout, &(q[0].a >> 31 ? fbm2 : fbm)[(q[0].a & 0x7fffffff) * 8], 8);
#endif
      q[0].a++; if (!--q[0].n) q.pop_front();
    }
    if (hold) hold--; else if (!calm && rnd() % 3000 == 0) hold = rnd() % 300;
    nbusy = hold || (!calm && rr(0, 99) < busy_pct);
  }
  bool nrdy = false, nbusy = true; uint64_t ndout = 0;
  void drive() { if (t->por_n) { t->ddr_dout_ready = nrdy; t->ddr_dout = ndout; t->ddr_busy = nbusy; } }
} ddr;

static int fg_wait = -1;
static void font_step() {                // the ack is a pulse with the data
  t->mem_rdata = rnd();
  bool had = t->fg_ack; t->fg_ack = 0;
  if (!t->rst_n || !t->fg_req || had) { fg_wait = -1; return; }
  if (fg_wait < 0) fg_wait = rr(6, 40);
  if (fg_wait-- == 0) {
    uint32_t a = t->fg_addr << 2;
    if (a < 0x7F00000) die("font read from %x", a);
    t->mem_rdata = font[(a - 0x7F00000) >> 2]; t->fg_ack = 1;
  }
}

// ---------------------------------------------------------------- video
static uint32_t pal[256], pal2[256]; static uint8_t rmask = 0xff;
static const int HA = 1280, VA = 1024, HT = 1360, VT = 1056, HFP = 16, HS = 32, VFP = 3, VS = 3;
struct Video {
  int x = -1, y = -1;               // raster position, -1 until the first vsync
  bool pvs = false, synced = false, checking = false;
  uint64_t frames = 0, bad = 0, shown = 0, frames_a = 0, frames_b = 0;
  bool ok_a = true, ok_b = true, whole = false;   // two: this frame all NWB-225A's, all NWB-251's
  int last_b = -1, n_change = 0;
  std::vector<uint32_t> img = std::vector<uint32_t>(HA * VA);
  void step() {
    if (n_pix < 16) return;
    bool vs = t->vid_vs, hs = t->vid_hs, de = t->vid_de;
    if (vs && !pvs) {
      if (synced && (x != HT - 1 || y != VA + VFP - 1)) die("vsync at pixel %d of line %d", x + 1, y);
      // hsync starts HA + HFP pixels into a line
      x = -1; y = VA + VFP; synced = true;
    } else if (synced && x == HT - 1) {
      x = -1;
      if (++y == VT) {
        y = 0; frames++;
        if (whole) {
          if (!ok_a && !ok_b) die("frame %lu shows neither board alone", (unsigned long)frames);
          int b = !ok_a; if (ok_a) frames_a++; else frames_b++;
          if (last_b >= 0 && b != last_b) n_change++;
          last_b = b;
        }
        ok_a = ok_b = true;
      }
    }
    if (synced) {
      x++;
      bool ede = x < HA && y < VA, ehs = x >= HA + HFP && x < HA + HFP + HS, evs = y >= VA + VFP && y < VA + VFP + VS;
      if (de != ede || hs != ehs || vs != evs) die("sync or blanking wrong at pixel %d of line %d", x, y);
      uint32_t c = t->vid_r << 16 | t->vid_g << 8 | t->vid_b;
      if (!de && c) die("color in the blanking");
      if (de) {
        img[y * HA + x] = c;
        if (checking) { shown++; if (c != pal[fbm[y * W + x] & rmask]) bad++; }
        if (whole) { shown++; ok_a &= c == pal[fbm[y * W + x]]; ok_b &= c == pal2[fbm2[y * W + x]]; }
      }
    }
    pvs = vs;
  }
} vid;

static uint64_t late;
static uint32_t sh_pal[2][256];         // what the Bt458s' copies for the scaler say
#ifdef INTER
static uint32_t sc_pal[512];            // the scaler's palette, side by side
#endif
static void tick() {           // to the next rising edge of clk
  for (;;) {
    if (next_pix < next_clk) {
      next_pix += pix_ps;
      vid.step(); t->clk_pix = 1; t->eval(); t->clk_pix = 0; t->eval(); n_pix++;
    } else {
      next_clk += clk_ps;
      t->eval(); ddr.step(); if (t->under) late++;
      if (t->pal_wr) sh_pal[t->pal_b][t->pal_a] = t->pal_d;
#ifdef INTER
      if (t->sc_wr) sc_pal[t->sc_a] = t->sc_d;
#endif
      t->clk = 1; t->eval();              // inputs change after the edge
      ddr.drive(); font_step();
      t->clk = 0; t->eval(); n_clk++;
      return;
    }
  }
}

// ---------------------------------------------------------------- bus
static bool idle_bus = true;
static void qpdm_step();
static int q_share;                       // two: one access in q_share is the NWB-251's
static uint16_t dev(bool we, uint32_t a, uint16_t d, int be = 3) {
  static bool inq;
  if (q_share && !inq && rnd() % q_share == 0) { inq = true; qpdm_step(); inq = false; }
  t->sel = 1; t->we = we; t->addr = a; t->wd = d; t->be = be;
  for (int i = 0; !t->ack; i++) { tick(); if (t->nak) die("no answer at %06x (bus error)", a); if (i > 30000000) die("no answer from %06x", a); }
  uint16_t r = t->rd;
  t->sel = 0; tick();
  if (t->ack) die("ack without sel");
  t->addr = rnd(); t->wd = rnd(); t->be = rnd();
  for (int n = rnd() % 4 || !idle_bus ? 1 : rr(1, 12); n; n--) tick();
  return r;
}
static const uint32_t B = 0x100000;
static void wr(uint32_t a, uint16_t d) { dev(true, B | a, d); }
static uint16_t rd(uint32_t a) { return dev(false, B | a, rnd()); }
static uint32_t rdfont(uint32_t a) { uint32_t h = dev(false, a, 0); return h << 16 | dev(false, a + 2, 0); }
static bool in_slot7(uint32_t a) { return two && (a & 0x1effc0) == 0xe0000; }
static void for_clocks(int n) { while (n--) tick(); }

// ---------------------------------------------------------------- model
static std::vector<uint8_t> ref(W * H);
static uint8_t func_[8], prot;
static bool fn1(int f, bool s, bool d) {
  switch (f) {
    case 0: return !s;          case 1: return !(s || d);   case 2: return !s && d;  case 3: return false;
    case 4: return !(s && d);   case 5: return !d;          case 6: return s != d;   case 7: return s && !d;
    case 8: return !s || d;     case 9: return s == d;      case 10: return d;       case 11: return s && d;
    case 12: return true;       case 13: return s || !d;    case 14: return s || d;  default: return s;
  }
}
static uint64_t fcov[8][16], ops;
static uint8_t fn(uint8_t s, uint8_t d) {
  uint8_t r = 0;
  for (int p = 0; p < 8; p++) r |= (prot >> p & 1 ? d >> p & 1 : fn1(func_[p], s >> p & 1, d >> p & 1)) << p;
  return r;
}
static uint8_t &px(int x, int y) { return ref[(size_t)(y & (H - 1)) * W + (x & (W - 1))]; }
static std::string desc;              // the last operation, for a report
// whole: false after a cut-off operation, which the model has in full
static void compare(int x0, int y0, int w, int h, bool whole = true) {
  static int n;                          // a margin each time, the whole memory now and then
  if (++n % 256 == 0 && whole) { x0 = y0 = 0; w = W; h = H; } else { x0 -= 40; y0 -= 3; w += 80; h += 6; }
  for (int y = y0; y < y0 + h; y++) for (int x = x0; x < x0 + w; x++) {
    uint8_t v = fbm[(size_t)(y & (H - 1)) * W + (x & (W - 1))];
    if (v != px(x, y)) die("%s: pixel %d,%d is %02x, %02x expected", desc.c_str(), x & (W - 1), y & (H - 1), v, px(x, y));
  }
}

// ---------------------------------------------------------------- driver
static void reset_engine() { wr(0x80000, 0); wr(0x80000, 1); }
static void wait_idle() { for (int i = 0; rd(0x80000) & 3; i++) if (i > 400000) die("engine stays busy"); }
static void planes(uint8_t m) { wr(0xA0000, (uint16_t)(~m << 8) | (rnd() & 0xff)); prot = ~m; }
static void dac(uint8_t a, uint8_t v) { wr(0xC0000, a); wr(0xC0004, v); }
static void color(int n, uint32_t c) {
  wr(0xC0000, n); wr(0xC0002, c >> 16); wr(0xC0002, c >> 8 & 0xff); wr(0xC0002, c & 0xff); pal[n] = c & 0xffffff;
}
static void board_init() {              // set-up, palette chip, grey ramp, all planes open
  static const uint16_t e[7] = {0x400, 2, 5, 0xd8, 0, 6, 0};
  reset_engine();
  for (int i = 0; i < 7; i++) wr(0xE0000 + 2 * i, e[i]);
  if ((rd(0x80000) & 0xe0) != 0x40) die("status %04x: not a color board with 8 planes", rd(0x80000));
  dac(4, 0xff); dac(5, 0); dac(6, 0x40); dac(7, 0); rmask = 0xff;
  for (int i = 0; i < 256; i++) color(i, i * 0x010101);
  wr(0xA0000, 0); prot = 0;
}
static void funcs(uint32_t a, const uint8_t *f) { for (int p = 0; p < 8; p++) { wr(a + 2 * p, f[p] | (rnd() & 0xf0)); func_[p] = f[p]; fcov[p][f[p]]++; } }
static void rfuncs(uint8_t *f, bool konst) {
  static const uint8_t k[4] = {3, 5, 10, 12};
  int same = rnd() % 3, v = rnd() % 16;
  for (int p = 0; p < 8; p++) f[p] = konst ? k[(same ? v : rnd()) & 3] : same == 1 ? v : same == 2 ? (rnd() % 2 ? 3 : 15) : rnd() % 16;
}
static void rplanes() { if (rnd() % 4 == 0) planes(rnd() % 2 ? 1 << rnd() % 8 : rnd()); else planes(0xff); }

static uint64_t cov[3][16][16];
static void note(const char *f, ...) { char b[200]; va_list ap; va_start(ap, f); vsnprintf(b, 200, f, ap); va_end(ap); desc = b; }
static void copy(int sx, int sy, int w, int h, int dx, int dy, const uint8_t *f, bool monitor = false) {
  wait_idle();
  bool xr = sx < dx, yr = sy < dy;      // from the right, from the bottom
  if (monitor) funcs(0x60700 | !xr << 4 | !yr << 5, f);
  else { funcs(0x60730, f); if (rnd() % 2) wait_idle(); wr(0x60300 | !xr << 4 | !yr << 5, 0); }
  wr(0x8000 + 2 * (dy + (yr ? h - 1 : 0)), dx + (xr ? w : 0));
  wr(0x22000 + 2 * (sy + (yr ? h - 1 : 0)), sx + (xr ? w : 0));
  wr(0x54000 + 2 * (h - 1), dx + (xr ? 0 : w));
  std::vector<uint8_t> s(w * h);
  for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) s[y * w + x] = px(sx + x, sy + y);
  for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) px(dx + x, dy + y) = fn(s[y * w + x], px(dx + x, dy + y));
  cov[xr][sx & 15][dx & 15]++; ops++;
}
static void fill(int x, int y, int w, int h, const uint8_t *f) {
  wait_idle(); funcs(0x60730, f); wait_idle();
  wr(0x603b0, 0); wr(0x8000, 0); wr(0x22000, 0); wr(0x8000 + 2 * y, x); wr(0x54000 + 2 * (h - 1), x + w);
  for (int j = 0; j < h; j++) for (int i = 0; i < w; i++) px(x + i, y + j) = fn(0, px(x + i, y + j));
  ops++;
}
static void fillscan(int n, const uint8_t *f) {     // one row after another, set up once
  wait_idle(); funcs(0x60730, f); wr(0x603b0, 0); wr(0x8000, 0); wr(0x22000, 0);
  while (n--) {
    int x0 = rr(0, 1270), x1 = rr(x0, rnd() % 2 ? std::min(x0 + 40, W - 1) : W - 1), y = rr(0, H - 1);
    if (rd(0x80000) & 3) wait_idle();
    wr(0x8000 + 2 * y, x0); wr(0x54000, x1 + 1);
    for (int x = x0; x <= x1; x++) px(x, y) = fn(0, px(x, y));
  }
  ops++;
}
// A bitmap of host words, such as a character; sp is its first pixel.
static void hwrite(int sp, int x, int y, int w, int h, const uint8_t *f, const uint16_t *bits = nullptr) {
  int n = (sp + w + 15) / 16;
  wait_idle(); funcs(0x60630, f); if (rnd() % 2) wait_idle();
  wr(0x8000 + 2 * y, x); wr(0x22000, sp); wr(0x44000 + 2 * (h - 1), x + w);
  for (int j = 0; j < h; j++) {
    uint16_t v[130];
    for (int k = 0; k < n; k++) { v[k] = bits ? *bits++ : rnd(); wr(0x70230, v[k]); }
    for (int i = 0; i < w; i++) { int b = sp + i; px(x + i, y + j) = fn(v[b / 16] >> (15 - b % 16) & 1 ? 0xff : 0, px(x + i, y + j)); }
  }
  cov[2][sp][x & 15]++; ops++;
}
// One pattern word a row, as the monitor clears lines; it fixes the word's
// first pixel to the frame memory's word. The monitor does not wait first.
static void hfill(int x, int y, int w, int h, const uint8_t *f) {
  wait_idle(); funcs(0x606b0, f);
  wr(0x2000, 0); wr(0x8000 + 2 * y, x); wr(0x44000 + 2 * (h - 1), x + w);
  for (int j = 0; j < h; j++) {
    uint16_t v = rnd(); wr(0x702b0, v);
    for (int i = 0; i < w; i++) px(x + i, y + j) = fn(v >> (15 - ((x + i) & 15)) & 1 ? 0xff : 0, px(x + i, y + j));
  }
  ops++;
}
static void hread(int ph, int x, int y, int w, int h, int plane) {
  int n = (ph + w + 15) / 16, span = n * 16;
  wait_idle();
  wr(0x60130, 0); wr(0, (x & ~15) + ph); wr(0x22000 + 2 * y, x);
  wr(0x40000 + 2 * (h - 1), ((x & 15) > ph ? x + span : (x & ~15) + span) - 1);
  wr(0x70130 + 2 * plane, 0);
  for (int j = 0; j < h; j++) for (int k = 0; k < n; k++) {
    uint16_t v = rd(0x70130 + 2 * plane);
    for (int b = 0; b < 16; b++) {
      int i = k * 16 + b - ph;
      if (i >= 0 && i < w && (v >> (15 - b) & 1) != (px(x + i, y + j) >> plane & 1))
        die("read of plane %d at %d,%d phase %d: pixel %d of row %d wrong", plane, x, y, ph, i, j);
    }
  }
  reset_engine(); ops++;
}
static void end_pixels() {
  for (int i = 0; (rd(0x80000) & 3) == 3; i++) if (i > 1000) die("pixel mode stays busy");
  if ((rd(0x80000) & 3) != 2) die("pixel mode status");
  reset_engine();
}
static void dot_mode(const uint8_t *f) { wait_idle(); funcs(0x60e30, f); wr(0x60a30, 0x8000); wr(0x45ffe, 4095); wr(0x22000, 0); }
static void dot(int x, int y) { wr(0x1a000 + 2 * y, x); px(x, y) = fn(0xff, px(x, y)); }
static void dots(int n, const uint8_t *f) {
  dot_mode(f);
  while (n--) dot(rr(0, W - 1), rr(0, H - 1));
  end_pixels(); ops++;
}
static void line(int x0, int y0, int x1, int y1, const uint8_t *f) {
  dot_mode(f);
  int ax = abs(x1 - x0), ay = abs(y1 - y0), n = std::max(ax, ay), ux = x1 < x0 ? -1 : 1, uy = y1 < y0 ? -1 : 1, e = n / 2;
  int x = x0, y = y0;
  for (int i = 0; i <= n; i++) {
    dot(x, y); e -= ax > ay ? ay : ax;
    if (ax > ay) { x += ux; if (e < 0) { e += n; y += uy; } } else { y += uy; if (e < 0) { e += n; x += ux; } }
  }
  end_pixels(); ops++;
}
// Dashed lines along an axis are host writes.
static void hvline(int x, int y, int n, bool horiz, const uint8_t *f) {
  wait_idle(); funcs(0x60630, f); wr(0x8000 + 2 * y, x); wr(0x22000, 0);
  uint32_t d = rnd();
  if (horiz) {
    wr(0x44000, x + n);
    for (int k = 0; k < (n + 15) / 16; k++) { d = d << 16 | d >> 16; wr(0x70230, d); for (int i = 0; i < 16 && k * 16 + i < n; i++) px(x + k * 16 + i, y) = fn(d >> (15 - i) & 1 ? 0xff : 0, px(x + k * 16 + i, y)); }
  } else {
    wr(0x44000 + 2 * (n - 1), x + 1);
    for (int k = 0; k < n; k++) { wr(0x70230, d); px(x, y + k) = fn(d >> 15 & 1 ? 0xff : 0, px(x, y + k)); d = d << 1 | d >> 31; }
  }
  ops++;
}
static void palette_ops() {
  int n = rnd() % 256, k = rr(1, 8);
  wr(0xC0000, n);
  for (int i = 0; i < k; i++) { uint32_t c = rnd() & 0xffffff; for (int s = 16; s >= 0; s -= 8) wr(0xC0002, c >> s & 0xff); pal[(n + i) & 255] = c; }
  n = rnd() % 256; wr(0xC0000, n);
  for (int i = 0; i < k; i++) for (int s = 16; s >= 0; s -= 8) {
    uint8_t v = rd(0xC0002); if (v != (pal[(n + i) & 255] >> s & 0xff)) die("color %d reads %02x", (n + i) & 255, v);
  }
}
static void font_ops() {
  for (int k = rr(1, 24), a = rnd() & 0xffffc; k; k--, a = (a + 4) & 0xffffc)
    if (!in_slot7(a) && rdfont(a) != font[a >> 2]) die("font ROM at %05x", a);
}

// ---------------------------------------------------------------- NWB-251
// The stream as the QPDM bench plays it, one bus access a step: each
// instruction word after the room flag, the first word of a block after
// DREQ.
static const uint32_t S7 = 0xF0000;       // slot 7's registers
static std::vector<std::pair<char, uint32_t>> qs;
static std::vector<uint16_t> q_outw;
static size_t q_pos, q_nout; static bool q_poll = true, q_first = true;
static uint64_t q_ins;
static uint16_t qbus(bool we, int off, uint16_t d) { return dev(we, S7 | off, d); }
static void qpdm_step() {
  while (q_pos < qs.size()) {
    char k = qs[q_pos].first; uint32_t x = qs[q_pos].second;
    if (k == 'I' || ((k == 'B' || k == 'b') && q_first)) {
      if (q_poll) {
        uint16_t st = qbus(false, 0x38, 0);
        if (st & (k == 'I' ? 0x4000 : 0x8000)) q_poll = false;
        return;
      }
    }
    q_poll = true;
    switch (k) {
      case 'I': qbus(true, 0x00, x); q_first = true; q_ins++; break;
      case 'B': q_first = false; qbus(true, 0x02, x); break;
      case 'b': { q_first = false; uint16_t v = qbus(false, 0x02, 0);
        if (q_nout < q_outw.size() && v != q_outw[q_nout]) die("Output Block word %zu: %04x, the model %04x", q_nout, v, q_outw[q_nout]);
        q_nout++; break; }
      case 'A': qbus(true, 0x04, x); break;
      case 'D': qbus(true, 0x06, x); break;
      default: qbus(true, x >> 16, x & 0xffff); break;     // '1': a chip alone
    }
    q_pos++; return;
  }
}
static void load_stream(const std::string &f) {
  FILE *sf = fopen(f.c_str(), "r"); if (!sf) die("no stream %s", f.c_str());
  char ln[256];
  while (fgets(ln, sizeof ln, sf)) {
    char k; unsigned x, y; int n = sscanf(ln, " %c %x %x", &k, &x, &y);
    if (n < 2) continue;
    if (k == 'I' || k == 'B' || k == 'b' || k == 'A' || k == 'D') qs.push_back({k, x});
    else if (k == '1' && x >= 0x30) qs.push_back({'1', x << 16 | y});
  }
  fclose(sf);
}
static void load(const std::string &f, std::vector<uint8_t> &m) {
  FILE *o = fopen(f.c_str(), "rb"); if (!o || fread(m.data(), 1, m.size(), o) != m.size()) die("no %s", f.c_str()); fclose(o);
}
static void color2(int n, uint32_t c) {
  qbus(true, 0x10, n); qbus(true, 0x12, c >> 16); qbus(true, 0x12, c >> 8 & 0xff); qbus(true, 0x12, c & 0xff); pal2[n] = c & 0xffffff;
}

static int size1() { int k = rnd() % 10; return k < 5 ? rr(1, 34) : k < 9 ? rr(1, 300) : rr(1, W); }
static void random_op() {
  int w = size1(), h = rr(1, rnd() % 4 ? 4 : 24); uint8_t f[8];
  if (w > 300 && h > 6) h = 6;
  int x = rr(0, W - w), y = rr(0, H - h), sx = rr(0, W - w), sy = rr(0, H - h), k = rnd() % 16;
  rfuncs(f, k == 8 || k == 9);
  wait_idle(); rplanes();
  note("operation %d: %dx%d at %d,%d from %d,%d, planes %02x, functions %d %d %d %d %d %d %d %d", k, w, h, x, y, sx, sy, prot ^ 255, f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7]);
  switch (k) {
    case 0: case 1: copy(sx, sy, w, h, x, y, f); break;
    case 2: case 3: case 4: case 5: {              // overlapping
      int dx = rnd() % 3 ? sx + rr(-std::min(w, 40), std::min(w, 40)) : sx, dy = rnd() % 3 ? sy + rr(-h, h) : sy;
      x = std::max(0, std::min(dx, W - w)); y = std::max(0, std::min(dy, H - h));
      copy(sx, sy, w, h, x, y, f, k == 5); break; }
    case 6: case 7: { w = std::min(w, 700); int sp = rnd() & 15; hwrite(sp, x, y, w, h, f); break; }
    case 8: fill(x, y, w, h, f); break;
    case 9: fillscan(rr(1, 12), f); x = y = 0; w = W; h = H; break;
    case 10: hfill(x, y, w, h, f); break;
    case 11: { int ph = rnd() & 15; w = std::min(w, W - 32 - 0); x = rr(0, W - 32 - w); hread(ph, x, y, w, h, rnd() & 7); break; }
    case 12: dots(rr(1, 30), f); x = y = 0; w = W; h = H; break;
    case 13: { int n = rr(1, 200); x = rr(0, W - 1 - n); hvline(x, rr(0, H - 1), n, true, f); y = 0; h = H; break; }
    case 14: { int n = rr(1, 200); y = rr(0, H - n); hvline(x, y, n, false, f); w = 1; h = n; break; }
    default: { int x1 = rr(0, W - 1), y1 = rr(0, H - 1); x = std::max(0, x1 - 60); y = std::max(0, y1 - 60);
      int x2 = rr(x, std::min(W - 1, x1 + 60)), y2 = rr(y, std::min(H - 1, y1 + 60));
      line(x1, y1, x2, y2, f); w = h = 125; break; }
  }
  wait_idle();
  do for_clocks(40); while (t->ddr_we || ddr.hold || WQ_V);   // the last word, through the arbiter
  if (w == W && h == H) { static int n; if (++n % 8 == 0) compare(0, 0, W, H); } else compare(x, y, w, h);
  if (rnd() % 8 == 0) palette_ops();
  if (rnd() % 8 == 0) font_ops();
}
static void settle() { for_clocks(4000); if (!ddr.q.empty() || ddr.wleft) { for_clocks(20000); } }
static void from_mem() { ref = fbm; }

static std::string arg(const char *k, const char *d) {
  std::string m = Verilated::commandArgsPlusMatch(k);
  return m.empty() ? d : m.substr(strlen(k) + 1);
}
static void frames(const char *what, int n, int work, bool expect_bad = false) {  // work: 0 none, 1 hidden part only
  phase = what; uint64_t f = vid.frames, l0;
  settle(); while (vid.frames < f + 2) tick();
  vid.bad = 0; l0 = late; vid.checking = true; f = vid.frames;
  uint8_t ff[8];
  while (vid.frames < f + n) {
    if (!work) { tick(); continue; }
    rfuncs(ff, false); int w = rr(1, 700), h = rr(1, 60);
    copy(rr(0, W - w), rr(0, H - h), w, h, rr(1280, W - w), rr(0, H - h), ff);
  }
  vid.checking = false; wait_idle(); settle();
  bool lost = late != l0;
  if (expect_bad) { if (!vid.bad || !lost) die("a starved scan-out was not noticed"); }
  else if (vid.bad || lost) die("%lu wrong pixels, %lu late lines", (unsigned long)vid.bad, (unsigned long)(late - l0));
  printf("  %-44s %d frames, %s\n", what, n, expect_bad ? "errors seen, as it should" : "every pixel right");
}
static void timed(const char *what, void (*op)(), double real_lo, double real_hi) {
  wait_idle(); uint64_t c = n_clk; op(); wait_idle();
  printf("  %-44s %6.2f ms, real board estimate %.0f-%.0f ms\n", what, (n_clk - c) / 96e3, real_lo, real_hi);
}
static void ppm(const char *name) {
  FILE *o = fopen(name, "wb"); if (!o) die("cannot write %s", name);
  fprintf(o, "P6\n%d %d\n255\n", HA, VA);
  for (uint32_t c : vid.img) { fputc(c >> 16, o); fputc(c >> 8, o); fputc(c, o); }
  fclose(o);
}

// ---------------------------------------------------------------- both boards
static int two_main(const std::string &stream, uint64_t nops) {
  load_stream(stream); load(arg("init2=", ""), fbm2);
  std::vector<uint8_t> want2(W * H); load(arg("expect2=", ""), want2);
  { FILE *f = fopen(arg("outw2=", "").c_str(), "r"); unsigned v; if (!f) die("no Output Block words");
    while (fscanf(f, "%x", &v) == 1) q_outw.push_back(v); fclose(f); }
  for (auto &w : font) w = rnd(); for (auto &b : fbm) b = rnd(); from_mem();
  t->both = 1;
#ifdef INTER
  to_phys();
#endif
  for_clocks(20); t->por_n = 1; for_clocks(50); t->rst_n = 1; for_clocks(20);
#ifdef INTER
  t->sc_on = 1;
#endif

  phase = "the two boards' addresses"; board_init(); wait_idle();
  static const uint16_t rom[32] = {0, 0x0107, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x0001, 0x8000};
  for (int i = 0; i < 32; i++) if (dev(false, 0xE0000 + 2 * i, 0) != rom[i]) die("NWB-251 ROM word %d", i);
  for (int i = 0; i < 200; i++) {        // the NWB-225A's font ROM everywhere else, also at slot 7 past the ROM's words
    uint32_t a = (i < 40 ? 0xE0040 + 4 * i : i < 60 ? 0xF0040 + 4 * (i - 40) : rnd() & 0xffffc);
    if (!in_slot7(a) && rdfont(a) != font[a >> 2]) die("font ROM at %05x", a);
  }
  qbus(true, 0x20, 2);                    // the NWB-251's font view: not taken
  if ((rd(0x80000) & 0xe0) != 0x40) die("NWB-225A status behind the NWB-251's font view");
  if (rdfont(0x40000) != font[0x10000]) die("font ROM with the NWB-251's font view on");
  if ((qbus(false, 0x20, 0) & 3) != 2) die("NWB-251 control register");
  qbus(true, 0x20, 0);
  // the Bt458s apart
  qbus(true, 0x10, 4); qbus(true, 0x14, 0xff); qbus(true, 0x10, 6); qbus(true, 0x14, 0x40);
  for (int i = 0; i < 256; i++) { color(i, rnd() & 0xffffff); color2(i, rnd() & 0xffffff); }
  for (int i = 0; i < 256; i++) {
    if (sh_pal[0][i] != pal[i] || sh_pal[1][i] != pal2[i]) die("color %d as the scaler's copy has it", i);
  }
  qbus(true, 0x10, 17); for (int s2 = 16; s2 >= 0; s2 -= 8) if (qbus(false, 0x12, 0) != (pal2[17] >> s2 & 0xff)) die("NWB-251 color 17 read back");
  wr(0xC0000, 17); for (int s2 = 16; s2 >= 0; s2 -= 8) if (rd(0xC0002) != (pal[17] >> s2 & 0xff)) die("NWB-225A color 17 read back");

  phase = "both drawing";                 // the NWB-251's stream between the NWB-225A's operations
  q_share = 3;
  for (uint64_t i = 0; i < nops || q_pos < qs.size(); i++) {
    if (i < nops) random_op(); else qpdm_step();
    if (i > nops + 50000000) die("the stream does not end");
  }
  q_share = 0;
  for (int i = 0, idle = 0; idle < 3; i++) { idle = (qbus(false, 0x38, 0) & 0x0400) ? idle + 1 : 0; if (i > 4000000) die("the QPDMs do not come to rest"); }
  wait_idle(); settle();
  if (q_nout != q_outw.size()) die("%zu Output Block words read, the model gave %zu", q_nout, q_outw.size());
  if (fbm != ref) die("NWB-225A memory differs at the end");
  { long bad = 0, first = -1;
    for (size_t i = 0; i < want2.size(); i++) if (want2[i] != fbm2[i]) { if (first < 0) first = i; bad++; }
    if (bad) die("NWB-251: %ld pixels differ from the model; first at %ld,%ld", bad, first % W, first / W); }
  if (n_turns < 200) die("the memory port changed hands only %lu times", (unsigned long)n_turns);
  printf("  %lu NWB-225A operations and %lu QPDM instruction words together; DDR3 commands %lu and %lu, %lu changes between\n",
         (unsigned long)ops, (unsigned long)q_ins, (unsigned long)n_reg[0], (unsigned long)n_reg[1], (unsigned long)n_turns);

#ifdef INTER
  phase = "the scaler's 2560-pixel picture";
  for (int i = 0; i < 256; i++) if (sc_pal[i] != pal[i] || sc_pal[256 + i] != pal2[i]) die("scaler color %d of each half", i);
  for (int y = 0; y < H; y++) for (int x = 0; x < 2560; x++) {
    uint8_t v = pm[(size_t)y * 4096 + x], w = x < 1280 ? ref[y * W + x] : want2[y * W + x - 1280];
    if (v != w) die("pixel %d,%d of the picture is %02x, the %s model has %02x", x, y, v, x < 1280 ? "NWB-225A" : "NWB-251", w);
    if (sc_pal[(x >= 1280) << 8 | v] != (x < 1280 ? pal[v] : pal2[v])) die("pixel %d,%d shows the wrong color", x, y);
  }
  printf("  2560 x 1024 at 31000000, 4096 a line: each half its board's model, through its own 256 colors\n");
#endif
  phase = "the picture, one board then the other";
  settle();
  { uint64_t f = vid.frames; while (vid.frames < f + 1) tick(); }   // from a frame's start, every frame whole
  vid.whole = true;
  for (int i = 0; i < 12; i++) {
    for_clocks(rr(0, 1500000));
    t->alt = !t->alt;
    uint64_t f = vid.frames; while (vid.frames < f + 3) tick();
    if (vid.last_b != (int)t->alt) die("the picture is not the %s's two frames after the change", t->alt ? "NWB-251" : "NWB-225A");
  }
  vid.whole = false;
  if (vid.frames_a < 6 || vid.frames_b < 6 || vid.n_change < 10)
    die("frames %lu and %lu, %d changes", (unsigned long)vid.frames_a, (unsigned long)vid.frames_b, vid.n_change);
  printf("  %lu frames of the NWB-225A, %lu of the NWB-251, each whole, %d changes\n",
         (unsigned long)vid.frames_a, (unsigned long)vid.frames_b, vid.n_change);
  printf("PASS NWB-225A and NWB-251: %lu operations, %lu instruction words, %lu pixels shown right, %lu clocks\n",
         (unsigned long)ops, (unsigned long)q_ins, (unsigned long)vid.shown, (unsigned long)n_clk);
  delete t; return 0;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  rs = 0x9E3779B97F4A7C15ull * strtoull(arg("seed=", "1").c_str(), 0, 0) | 1;
  for (int i = 0; i < 10; i++) rnd();
  uint64_t nops = strtoull(arg("ops=", "6000").c_str(), 0, 0);
  std::string image = arg("image=", "");
  t = new Vnews_nwb225;
  t->clk = t->clk_pix = 0; t->por_n = 0; t->rst_n = 0; t->on = 1; t->ext = 0; t->park = 0; t->sel = 0; t->fg_ack = 0; t->ddr_busy = 1; t->ddr_dout_ready = 0; t->qpdm = 0; t->both = 0; t->alt = 0; t->eval();
  std::string stream2 = arg("two=", "");
#ifdef INTER
  t->sc_on = 0;
  if (stream2.empty()) die("needs +two=");
#endif
  if (!stream2.empty()) { two = true; return two_main(stream2, nops); }
  for (auto &w : font) w = rnd(); for (auto &b : fbm) b = rnd(); from_mem();
  for_clocks(20); t->por_n = 1; for_clocks(50); t->rst_n = 1; for_clocks(20);

  phase = "start-up"; board_init(); wait_idle();
  if (rd(0) != 0) die("a register read");
  if (fbm != ref) die("start-up changed the picture");
  phase = "operations";
  for (uint64_t i = 0; i < nops; i++) random_op();
  phase = "small overlaps";
  for (int dy = -1; dy <= 1; dy++) for (int dx = -40; dx <= 40; dx++) for (int k = 0; k < 2; k++) {
    uint8_t f[8]; rfuncs(f, false); if (k) memset(f, 15, 8);
    int x = rr(40, 1300), y = rr(4, 1000), w = rr(1, 600), h = rr(1, 4);
    planes(0xff); note("overlap %dx%d from %d,%d by %d,%d", w, h, x, y, dx, dy);
    copy(x, y, w, h, x + dx, y + dy, f); wait_idle(); settle(); compare(x + dx, y + dy, w, h);
  }
  phase = "over the end of a line";
  for (int i = 0; i < 400; i++) {
    uint8_t f[8]; rfuncs(f, false); planes(0xff);
    int w = rr(1, 700), h = rr(1, 3), sx = W - rr(1, w), dx = W - rr(1, w), sy = rr(0, 400), dy = rr(500, 1000);
    if (i % 2) std::swap(sy, dy);
    if (i % 3 == 0) sx = rr(0, W - w); else if (i % 3 == 1) dx = rr(0, W - w);
    note("line end %dx%d from %d,%d to %d,%d", w, h, sx, sy, dx, dy);
    copy(sx, sy, w, h, dx, dy, f); wait_idle(); settle(); compare(dx, dy, w, h);
  }
  phase = "nothing to draw"; wait_idle();
  { uint8_t f[8]; memset(f, 12, 8); funcs(0x60730, f); wr(0x60330, 0); wr(0x8000, 35); wr(0x22000, 2); wr(0x54000, 35); wait_idle(); }
  phase = "interrupts";
  wr(0x80000, 0x09); for (int i = 0; !(rd(0x80000) & 8); i++) if (i > 400000) die("no vsync interrupt");
  if (!t->irq || !(rd(0x80000) & 4)) die("vsync: irq %d, status %04x", t->irq, rd(0x80000));
  wr(0x80000, 0x11); for_clocks(4); if (t->irq) die("the vsync interrupt stays");
  { uint8_t f[8]; memset(f, 5, 8); fill(5, 5, 40, 3, f); wait_idle(); for_clocks(4); if (!t->irq || !(rd(0x80000) & 16)) die("no interrupt after a fill"); }
  wr(0x80000, 0x01); for_clocks(4); if (t->irq || rd(0x80000) & 0x1b) die("the done interrupt stays");
  settle(); if (fbm != ref) die("memory differs at the end");
  for (int k = 0; k < 8; k++) for (int f = 0; f < 16; f++) if (nops >= 4000 && !fcov[k][f]) die("function %d of plane %d not tried", f, k);
  if (nops >= 4000) for (int k = 0; k < 3; k++) { int n = 0; for (auto &a : cov[k]) for (auto b : a) n += b != 0; if (n < 200) die("only %d of 256 phases in class %d", n, k); }
  printf("  %lu operations, each compared with the model\n", (unsigned long)ops);

  phase = "switching off";               // the driver's reset after a timeout, the machine's reset
  for (int i = 0; i < 300; i++) {
    uint8_t f[8]; rfuncs(f, false); copy(rr(0, 900), rr(0, 500), rr(1, 1000), rr(1, 60), rr(0, 1000), rr(0, 900), f);
    for_clocks(rr(0, 900));
    if (i % 3) reset_engine();
    else { t->rst_n = 0; t->sel = 0; for_clocks(rr(1, 60)); t->rst_n = 1; for_clocks(5); reset_engine(); prot = 0; rmask = 0xff; }
    if (i % 3 == 1) {                    // off and on at once, and the next copy at once
      wait_idle(); settle(); from_mem();
      rfuncs(f, false); copy(rr(0, 900), rr(0, 500), 1000, 60, rr(0, 1000), rr(0, 500), f); for_clocks(rr(0, 400));
      wr(0x80000, 0); wr(0x80000, 1); prot = 0; wr(0xa0000, 0);
      int x = rr(0, 1000), y = rr(700, 1000), w = rr(1, 300), h = rr(1, 4);
      rfuncs(f, false); copy(rr(0, 1000), rr(600, 690), w, h, x, y, f);
      note("after off and on: %dx%d to %d,%d", w, h, x, y); wait_idle(); settle(); compare(x, y, w, h, false);
    }
    if (i % 2) settle();
    wait_idle(); settle(); from_mem();
    for (int k = 0; k < 3; k++) random_op();
  }
  printf("  300 operations cut off, the next ones right\n");

  phase = "board kind changed";          // NWB-251 and back at a reset, while the port is held
  for (int i = 0; i < 60; i++) {
    uint8_t f[8]; rfuncs(f, false); planes(0xff); fill(0, rr(0, 900), W - rr(0, 64), rr(8, 60), f);
    for_clocks(rr(20, 2000));
    ddr.hold = rr(20, 300); for_clocks(rr(0, 12));
    for (int q = 1; q >= 0; q--) {
      t->rst_n = 0; t->sel = 0; t->qpdm = q; for_clocks(rr(1, 60)); t->rst_n = 1;
      uint64_t n = ddr.n_rd; for_clocks(120000);   // longer than the vertical blanking
      if (ddr.wleft) die("a write burst left open as the board changed to %s", q ? "NWB-251" : "NWB-225A");
      if (ddr.n_rd == n) die("no picture after the board changed to %s", q ? "NWB-251" : "NWB-225A");
    }
    for_clocks(5); reset_engine(); prot = 0; rmask = 0xff;
    wait_idle(); settle(); from_mem();
    random_op();
  }
  printf("  60 changes of board with a write under way\n");

  t->rst_n = 0; for_clocks(5); t->rst_n = 1; for_clocks(5); phase = "picture"; board_init();
  for (int i = 0; i < 256; i++) color(i, rnd() & 0xffffff);
  frames("picture", 2, 0);
  dac(4, 0x0f); rmask = 0x0f; frames("read mask 0F", 1, 0); dac(4, 0xff); rmask = 0xff;
  frames("picture beside copies", 4, 1);
  int lo = ddr.lat_lo, hi = ddr.lat_hi; ddr.lat_lo = 6000; ddr.lat_hi = 9000; frames("starved", 1, 0, true);
  ddr.lat_lo = lo; ddr.lat_hi = hi; frames("again", 1, 0);

  phase = "not fitted";
  t->rst_n = 0; t->on = 0; settle(); { uint64_t n = ddr.n_rd + ddr.n_wr; for_clocks(200000); if (ddr.n_rd + ddr.n_wr != n) die("DDR3 traffic"); }
  t->on = 1; t->rst_n = 1; for_clocks(5); board_init(); from_mem();

  phase = "speed"; ddr.calm = true; idle_bus = false;
  static uint8_t cp[8], k3[8], x6[8]; memset(cp, 15, 8); memset(k3, 3, 8); memset(x6, 6, 8); planes(0xff);
  timed("scroll 1280 x 994", [] { copy(0, 30, 1280, 994, 0, 0, cp); }, 24, 48);
  timed("scroll, 7 pixels to the right", [] { copy(0, 30, 1270, 994, 7, 0, cp); }, 24, 48);
  timed("exclusive or of the screen with itself", [] { copy(0, 0, 1280, 1024, 0, 0, x6); }, 24, 48);
  timed("fill the screen", [] { fill(0, 0, 1280, 1024, k3); }, 12, 25);
  settle(); if (fbm != ref) die("memory differs after the timed operations");
  if (!image.empty()) { while (vid.y != 1030) tick(); ppm(image.c_str()); }
  printf("PASS NWB-225A: %lu operations, %lu pixels shown right, %lu clocks, %lu DDR3 reads, %lu writes\n", (unsigned long)ops,
         (unsigned long)vid.shown, (unsigned long)n_clk, (unsigned long)ddr.n_rd, (unsigned long)ddr.n_wr);
  delete t; return 0;
}
