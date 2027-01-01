// NWB-512 bench: raster operations against a model that works on pixels,
// scan-out against the raster and the frame memory. Turned (+rot=), the
// turn is also changed while the board runs: the pixel logic is held while
// the pixel clock is set, with short pulses on it, and comes back at the
// other rate, as news_pixclk makes it; nothing held may change, and the
// board must take one vsync a frame throughout.
//
// Then the board's vsync is handed to a raster in core clocks and back, as
// news_swap does: its own raster held at the end of its vsync meanwhile,
// sometimes through a setting of the pixel clock, turned or not; one vsync
// a frame throughout, the first whole frame after it right.
//
// The operations are set up with the register sequences of the NEWS-OS and
// monitor drivers, through the slot port. One memory serves both clients
// with random delays and gives data only with the ack.
#include "Vtb_fb.h"
#include "verilated.h"
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <deque>


static Vtb_fb *t;
static uint64_t now_ps, n_clk, n_pix;
static double clk_ps = 1e6 / 100.0, pix_ps = 1e6 / 70.7, next_clk, next_pix;
static std::string phase = "start";

[[noreturn]] static void die(const char *f, ...) {
  va_list ap; va_start(ap, f);
  printf("FAIL (%s, clock %lu): ", phase.c_str(), (unsigned long)n_clk);
  vprintf(f, ap); printf("\n"); exit(1);
}

static uint64_t rs = 1;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static int rr(int lo, int hi) { return lo + (int)(rnd() % (uint32_t)(hi - lo + 1)); }

// ---------------------------------------------------------------- memory
// Longwords as the SDRAM port sees them: frame memory, then the font ROM.
static const uint32_t FB = 0x7E00000 >> 2, FONT = 0x7E80000 >> 2;
static std::vector<uint32_t> fbm(0x20000), font(0x10000);

struct Server {
  int lat_lo = 6, lat_hi = 40;       // clocks from grant to the first word
  int gap_pct = 10;                  // chance of a pause between burst words
  int steal_pct = 20, steal = 40;    // another client holds the memory first
  int who = -1, wait = 0, left = 0;
  uint32_t a = 0;
  bool we = false;
  uint32_t wd = 0; int be = 0;
  uint64_t fs_n = 0, fg_n = 0, fg_rd = 0, fg_wr = 0;
  uint32_t h_fs = 0, h_fg = 0, h_wd = 0; int h_b = 0; bool hs_fs = false, hs_fg = false, h_we = false;
  bool last_fs = false, last_fg = false;

  // Called before the rising edge with the DUT's settled outputs; returns
  // through the t->*_ack inputs what the DUT samples at that edge.
  void step() {
    if (!t->rst_n) { who = -1; return; }
    // requests hold still until the last ack
    if (hs_fs && !last_fs && (!t->fs_req || t->fs_addr != h_fs)) die("fs_ request moved");
    if (hs_fg && !last_fg && (!t->fg_req || t->fg_addr != h_fg || t->fg_we != h_we || t->fg_wdata != h_wd || t->fg_be != h_b))
      die("fg_ request moved");
    t->fs_ack = t->fg_ack = 0; t->mem_last = rnd() & 1; t->mem_rdata = rnd();
    last_fs = last_fg = false;
    if (who < 0) {
      if (t->fs_req) start(0); else if (t->fg_req) start(1);
    } else if (wait) wait--;
    else if (left) {
      if (left > 1 && rr(0, 99) < gap_pct) { hold(); return; }
      if (we) {
        if (a < FB || a >= FB + fbm.size()) die("write outside the frame memory: %x", a << 2);
        uint32_t m = 0; for (int i = 0; i < 4; i++) if (be >> i & 1) m |= 0xffu << (8 * i);
        fbm[a - FB] = (fbm[a - FB] & ~m) | (wd & m);
      } else {
        if (a >= FB && a < FB + fbm.size()) t->mem_rdata = fbm[a - FB];
        else if (a >= FONT && a < FONT + font.size() && who == 1) t->mem_rdata = font[a - FONT];
        else die("read outside the board's memory: %x", a << 2);
      }
      a++; left--;
      t->mem_last = left == 0;
      if (who == 0) { t->fs_ack = 1; last_fs = left == 0; } else { t->fg_ack = 1; last_fg = left == 0; }
      if (!left) who = -1;
    }
    hold();
  }
  void hold() {
    hs_fs = t->fs_req; h_fs = t->fs_addr; hs_fg = t->fg_req; h_fg = t->fg_addr; h_we = t->fg_we; h_wd = t->fg_wdata; h_b = t->fg_be;
    if (last_fs) hs_fs = false; if (last_fg) hs_fg = false;
  }
  void start(int w) {
    who = w; wait = rr(lat_lo, lat_hi); if (rr(0, 99) < steal_pct) wait += rr(1, steal);
    if (w == 0) { a = t->fs_addr; we = false; left = t->fs_burst ? t->fs_burst : 1; fs_n++; if (left > 8) die("burst %d", left); }
    else { a = t->fg_addr; we = t->fg_we; wd = t->fg_wdata; be = t->fg_be; left = we ? 1 : (t->fg_burst ? t->fg_burst : 1); fg_n++; (we ? fg_wr : fg_rd)++; }
  }
} mem;

// ---------------------------------------------------------------- video
// upright, or turned (+rot=1 clockwise, 2 the other way) in the NWB-225A's raster
// +vesa=1: VESA 1280x1024 at 108 MHz (fp 48 and 1, sync 112 and 3, bp 248
// and 38), the picture in the middle of its 1280 x 1024, either way
static int rot = 0, vesa = 0;
static int HA = 816, VA = 1024, HT = 1106, VT = 1066, HFP = 64, HS = 96, VFP = 3, VS = 3;
static void geom(bool turned) {
  if (turned) { HA = 1024; VA = 816; HT = 1360; VT = 1056; HFP = 144; HS = 32; VFP = 107; VS = 3; }
  else        { HA = 816; VA = 1024; HT = 1106; VT = 1066; HFP = 64; HS = 96; VFP = 3; VS = 3; }
  if (vesa) {
    int bh = (1280 - HA) / 2, bv = (1024 - VA) / 2;
    HT = 48 + 112 + 248 + 1280; VT = 1 + 3 + 38 + 1024;
    HFP = bh + 48; HS = 112; VFP = bv + 1; VS = 3;
  }
}
static double pix_mhz(bool turned) { return vesa ? 108.0 : turned ? 86.748 : 70.7; }
static int frame_bit(int r, int x, int y) {  // the pixel shown at (x, y)
  int sx = x, sy = y;
  if (r == 1) { sx = y; sy = 1023 - x; } else if (r == 2) { sx = 815 - y; sy = x; }
  return fbm[sy * 64 + sx / 32] >> (31 - sx % 32) & 1;
}
struct Video {
  int x = -1, y = -1;               // raster position, -1 until the first vsync
  int rf = 0;                       // the turn of the frame shown, as the board took it
  bool pde = false, pvs = false, synced = false;
  int grab = 0;                     // frames left to check
  uint64_t frames = 0, bad = 0;
  std::vector<uint8_t> img = std::vector<uint8_t>(1024 * 1024);
  int white = 255;
  bool hold = false, resync_de = false, pde_in = false;  // held raster; take it up where the next picture starts
  void step() {
    if (!t->ce_pix || n_pix < 32) return;  // pipeline registers fill, the turn crosses
    bool vs = t->vid_vs, hs = t->vid_hs, de = t->vid_de;
    if (n_pix == 32) pvs = vs;             // a vsync already on is not its start
    if (hold) return;
    if (resync_de && de && !pde_in) { resync_de = false; synced = true; x = -1; y = 0; rf = t->rot_on; }
    pde_in = de;
    if (vs && !pvs) {
      if (synced && (x != HT - 1 || y != VA + VFP - 1)) die("vsync at pixel %d of line %d", x + 1, y);
      x = -1; y = VA + VFP; synced = true;
    } else if (synced && x == HT - 1) {
      x = -1; if (++y == VT) { y = 0; frames++; rf = t->rot_on; if (grab) grab--; }
    }
    if (synced) {
      x++;
      bool ede = x < HA && y < VA, ehs = x >= HA + HFP && x < HA + HFP + HS, evs = y >= VA + VFP && y < VA + VFP + VS;
      if (de != ede || hs != ehs || vs != evs) die("sync or blanking wrong at pixel %d of line %d", x, y);
      if ((t->vid_r != t->vid_g || t->vid_r != t->vid_b)) die("not grey");
      if (!de && t->vid_r) die("video in blanking");
      if (de) {
        img[y * HA + x] = t->vid_r;
        if (checking) {
          int bit = frame_bit(rf, x, y);
          if (t->vid_r != (bit ? 0 : white)) bad++;
        }
      }
    }
    pvs = vs;
  }
  bool checking = false;
} vid;

// The pixel clock: a change of turn holds the pixel logic 20 us later for
// GAP, with pulses 0.3 to 20 ns apart, then 8 clocks at the other rate. vsyncs
// as the board takes them, their spacing.
static const double GAP = 150e6;
static bool turned_now;
static double gap_at = -1, gap_end, gap_ps;
static int held = 0;           // 1: pulses; 2..9: clocks at the new rate
static uint64_t held_out, n_runt;
static uint32_t held_sr;
static uint64_t outs() {
  return (uint64_t)t->vid_hs << 26 | (uint64_t)t->vid_vs << 25 | (uint64_t)t->vid_de << 24 |
         (uint64_t)t->vid_r << 16 | (uint64_t)t->vid_g << 8 | t->vid_b | (uint64_t)t->p_pos << 27;
}
static bool vs_check;
static double last_vs = -1, vs_lo = 1e30, vs_hi;
static uint64_t n_vs, n_gaps;
static const double FR_UP = 1106.0 * 1066 / 70.7e6 * 1e12, FR_TURN = 1360.0 * 1056 / 86.748e6 * 1e12;

static void tick() {           // to the next rising edge of clk
  for (;;) {
    if (next_pix < next_clk) {
      if (gap_at >= 0 && next_pix >= gap_at) { t->pix_en = 0; t->eval(); held_out = outs(); held_sr = t->p_sr; held = 1; gap_at = -1; n_gaps++; }
      now_ps = (uint64_t)next_pix;
      if (held == 1) {
        next_pix += 300 + rnd() % 19700; n_runt++;
        if (next_pix >= gap_end) { next_pix = gap_end; pix_ps = gap_ps; held = 2; }
      } else next_pix += pix_ps;
      if (!held) vid.step();
      t->clk_pix = 1; t->eval(); t->clk_pix = 0; t->eval(); n_pix++;
      if (held) {
        if (outs() != held_out || t->p_sr != held_sr) die("a held register changed");
        if (held >= 2 && ++held == 10) { held = 0; t->pix_en = 1; t->eval(); }
      }
    } else {
      now_ps = (uint64_t)next_clk; next_clk += clk_ps;
      mem.step(); t->eval(); t->clk = 1; t->eval(); t->clk = 0; t->eval(); n_clk++;
      if ((t->rot_on != 0) != turned_now) {
        turned_now = t->rot_on != 0; geom(turned_now); vid.synced = false;
        // VESA: the same clock either way, the raster changes running
        if (!vesa) { gap_at = now_ps + 20e6; gap_end = gap_at + GAP; gap_ps = 1e6 / pix_mhz(turned_now); }
      }
      if (t->vs_edge) {
        if (vs_check && last_vs >= 0) {
          double d = now_ps - last_vs;
          vs_lo = std::min(vs_lo, d); vs_hi = std::max(vs_hi, d);
          if (d < 0.85 * FR_TURN) die("two vsyncs %.3f ms apart", d / 1e9);
          if (d > 1.15 * FR_UP + GAP + 20e6) die("no vsync for %.3f ms", d / 1e9);
        }
        last_vs = now_ps; n_vs++;
      }
      return;
    }
  }
}

// ---------------------------------------------------------------- bus
static uint32_t slot(bool we, uint32_t a, uint32_t d, int be, bool *berr = nullptr) {
  t->s_sel = 1; t->s_we = we; t->s_addr = a >> 2; t->s_be = be; t->s_wdata = d;
  for (int i = 0;; i++) {
    tick();
    if (t->s_ack || t->s_berr) break;
    if (i > 30000000) die("no answer from %06x", a);
  }
  if (berr) *berr = t->s_berr; else if (t->s_berr) die("bus error at %06x", a);
  uint32_t r = t->s_rdata;
  t->s_sel = 0; tick();
  for (int n = rnd() % 4 ? 0 : rr(1, 12); n; n--) tick();
  return r;
}
static const uint32_t B = 0xF00000;
static void wr(uint32_t a, uint16_t d) {
  slot(true, B | a, (a & 2) ? (rnd() << 16 | d) : (uint32_t)d << 16 | (rnd() & 0xffff), (a & 2) ? 3 : 12);
}
static uint16_t rd(uint32_t a) {
  uint32_t v = slot(false, B | a, rnd(), (a & 2) ? 3 : 12);
  uint16_t r = (a & 2) ? v : v >> 16;
  return r;
}
static void for_clocks(int n) { while (n--) tick(); }
static void idle() { for (int i = 0; rd(0x80000) & 3; i++) if (i > 4000000) die("engine stays busy"); }
static int dim;               // dimmer bits, kept over a reset
static void reset_engine() { int ctl = dim; wr(0x80000, ctl); wr(0x80000, ctl | 1); }

// ---------------------------------------------------------------- model
static std::vector<uint8_t> ref(2048 * 2048);     // one byte a pixel
static bool fn(int f, bool s, bool d) {
  switch (f) {
    case 0: return !s;          case 1: return !(s || d);   case 2: return !s && d;  case 3: return false;
    case 4: return !(s && d);   case 5: return !d;          case 6: return s != d;   case 7: return s && !d;
    case 8: return !s || d;     case 9: return s == d;      case 10: return d;       case 11: return s && d;
    case 12: return true;       case 13: return s || !d;    case 14: return s || d;  default: return s;
  }
}
static uint8_t &px(int x, int y) { return ref[(size_t)(y & 2047) * 2048 + (x & 2047)]; }
static bool mpx(int x, int y) { x &= 2047; y &= 2047; return fbm[y * 64 + x / 32] >> (31 - x % 32) & 1; }
static bool region_only;
static void compare(const char *what, int x0, int y0, int w, int h) {
  // the rectangle with a margin each time, the whole memory now and then
  static int n;
  if (!region_only && ++n % 256 == 0 || w > 2000 || h > 2000) { x0 = y0 = 0; w = h = 2048; }
  else { x0 -= 40; y0 -= 3; w += 80; h += 6; }
  for (int y = y0; y < y0 + h; y++) for (int x = x0; x < x0 + w; x++)
    if (mpx(x, y) != px(x, y)) die("%s: pixel %d,%d is %d", what, x & 2047, y & 2047, mpx(x, y));
}
static void from_mem() { for (int y = 0; y < 2048; y++) for (int x = 0; x < 2048; x++) px(x, y) = mpx(x, y); }
static void load_random(bool all) {
  for (int i = all ? 0 : 0x10000; i < 0x20000; i++) fbm[i] = rnd() << 16 ^ rnd();
  from_mem();
}

// ---------------------------------------------------------------- operations
static uint64_t cov[3][16][16];       // copy up, copy down, host write by source, destination phase
static uint64_t fcov[16], ops;
static bool sometimes_wait = true;
static void maybe_idle() { if (!sometimes_wait || rnd() % 2) idle(); }

static void copy(int sx, int sy, int w, int h, int dx, int dy, int f) {
  maybe_idle();
  wr(0x60730, f);
  if (rnd() % 2) maybe_idle();
  bool xr = sx < dx, yr = sy < dy;
  wr(0x60300 | !xr << 4 | !yr << 5, f);
  wr(0x8000 + 2 * (dy + (yr ? h - 1 : 0)), dx + (xr ? w : 0));
  wr(0x22000 + 2 * (sy + (yr ? h - 1 : 0)), sx + (xr ? w : 0));
  wr(0x54000 + 2 * (h - 1), dx + (xr ? 0 : w));
  std::vector<uint8_t> s(w * h);
  for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) s[y * w + x] = px(sx + x, sy + y);
  for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) px(dx + x, dy + y) = fn(f, s[y * w + x], px(dx + x, dy + y));
  cov[xr][sx & 15][dx & 15]++; fcov[f]++; ops++;
}
// An overlapping copy in either direction, such as one that repeats a
// pattern across a row: each 16-pixel source word is read just before the
// first destination word that uses it is written.
static void smear(int sx, int y, int w, int h, int dx, bool right, int f) {
  maybe_idle();
  wr(0x60730, f); wr(0x60320 | right << 4, f);
  wr(0x8000 + 2 * y, dx + (right ? 0 : w)); wr(0x22000 + 2 * y, sx + (right ? 0 : w));
  wr(0x54000 + 2 * (h - 1), dx + (right ? w : 0));
  for (int j = 0; j < h; j++) {
    uint8_t got[16]; int have = -1;
    for (int k = 0; k < w;) {
      uint8_t s[16]; int a = k, word = (dx + (right ? k : w - 1 - k)) / 16;
      for (; k < w; k++) {                // take the source of one word
        int i = right ? k : w - 1 - k, p = sx + i;
        if ((dx + i) / 16 != word) break;
        if (p / 16 != have) { have = p / 16; for (int b = 0; b < 16; b++) got[b] = px(have * 16 + b, y + j); }
        s[(dx + i) & 15] = got[p & 15];
      }
      for (; a < k; a++) { int x = dx + (right ? a : w - 1 - a); px(x, y + j) = fn(f, s[x & 15], px(x, y + j)); }
    }
  }
  fcov[f]++; ops++;
}
static void fill(int x, int y, int w, int h, int f) {   // f ignores the source
  maybe_idle();
  wr(0x60730, f); wr(0x603b0, f); wr(0x8000, 0); wr(0x22000, 0);
  wr(0x8000 + 2 * y, x); wr(0x54000 + 2 * (h - 1), x + w);
  for (int j = 0; j < h; j++) for (int i = 0; i < w; i++) px(x + i, y + j) = fn(f, 0, px(x + i, y + j));
  fcov[f]++; ops++;
}
// Source bitmap of host words: row stride is what the engine asks for.
static void hwrite(int sp, int x, int y, int w, int h, int f) {
  int n = (sp + w + 15) / 16;
  maybe_idle();
  wr(0x60630, f); wr(0x8000 + 2 * y, x); wr(0x22000, sp); wr(0x44000 + 2 * (h - 1), x + w);
  for (int j = 0; j < h; j++) {
    std::vector<uint16_t> v(n);
    for (auto &q : v) { q = rnd(); wr(0x70230, q); }
    for (int i = 0; i < w; i++) { int b = sp + i; px(x + i, y + j) = fn(f, v[b / 16] >> (15 - b % 16) & 1, px(x + i, y + j)); }
  }
  cov[2][sp][x & 15]++; fcov[f]++; ops++;
}
// One pattern word a row, as the monitor clears lines.
static void hfill(int x, int y, int w, int h, int f) {
  maybe_idle();
  wr(0x606b0, f); wr(0x2000, 0); wr(0x8000 + 2 * y, x); wr(0x44000 + 2 * (h - 1), x + w);
  for (int j = 0; j < h; j++) {
    uint16_t v = rnd(); wr(0x702b0, v);
    for (int i = 0; i < w; i++) px(x + i, y + j) = fn(f, v >> (15 - ((x + i) & 15)) & 1, px(x + i, y + j));
  }
  fcov[f]++; ops++;
}
// One frame memory word a row repeated across it.
static void tile(int sx, int sy, int x, int y, int w, int h, int f) {
  maybe_idle();
  wr(0x60730, f); wr(0x603b0, f); wr(0x8000, 0); wr(0x22000, 0);
  wr(0x8000 + 2 * y, x); wr(0x20000 + 2 * sy, sx); wr(0x54000 + 2 * (h - 1), x + w);
  for (int j = 0; j < h; j++) {
    uint8_t p[16]; for (int i = 0; i < 16; i++) p[i] = px(sx + i, sy + j);
    for (int i = 0; i < w; i++) px(x + i, y + j) = fn(f, p[(x + i) & 15], px(x + i, y + j));
  }
  fcov[f]++; ops++;
}
// phase: where the first pixel goes in the host's word
static void hread(int phase, int x, int y, int w, int h) {
  int n = (phase + w + 15) / 16, span = n * 16;
  idle();
  wr(0x60130, 0); wr(0, (x & ~15) + phase); wr(0x22000 + 2 * y, x);
  wr(0x40000 + 2 * (h - 1), ((x & 15) > phase ? x + span : (x & ~15) + span) - 1);
  wr(0x70130, 0);
  for (int j = 0; j < h; j++) for (int k = 0; k < n; k++) {
    uint16_t v = rd(0x70130);
    for (int b = 0; b < 16; b++) {
      int i = k * 16 + b - phase;
      if (i >= 0 && i < w && (v >> (15 - b) & 1) != px(x + i, y + j)) die("read at %d,%d phase %d: pixel %d of row %d wrong", x, y, phase, i, j);
    }
  }
  idle();
  if (rnd() % 2) reset_engine();
  ops++;
}
static void dots(int n, int f, bool one) {
  idle();
  wr(0x60e30, f); wr(0x60a30, one ? 0x8000 : 0); wr(0x45ffe, 4095); wr(0x22000, 0);
  int x = rr(0, 2047), y = rr(0, 2047);
  for (int i = 0; i < n; i++) {
    wr(0x1a000 + 2 * y, x); px(x, y) = fn(f, one, px(x, y));
    if (rnd() % 8) { x = (x + rr(-1, 1)) & 2047; y = (y + rr(-1, 1)) & 2047; } else { x = rr(0, 2047); y = rr(0, 2047); }
  }
  for (int i = 0; (rd(0x80000) & 3) == 3; i++) if (i > 1000) die("pixel mode stays busy");
  if ((rd(0x80000) & 3) != 2) die("pixel mode status");
  reset_engine();
  fcov[f]++; ops++;
}

static const int CONSTF[4] = {3, 5, 10, 12};
static int size1() { int k = rnd() % 10; return k < 5 ? rr(1, 34) : k < 9 ? rr(1, 120) : rr(1, 900); }
static void random_op(int y0, int y1) {            // rows y0..y1-1 only
  int w = size1(), h = rr(1, rnd() % 4 ? 4 : 24), f = rnd() % 16;
  if (w > 200 && h > 6) h = 6;
  auto X = [&](int ww) { return rr(0, 2048 - ww); };
  auto Y = [&](int hh) { return rr(y0, y1 - hh); };
  switch (rnd() % 12) {
    case 0: case 1: case 2: copy(X(w), Y(h), w, h, X(w), Y(h), f); break;
    case 3: case 4: case 5: {              // overlapping
      int sx = X(w), sy = Y(h), dx = sx + rr(-w, w), dy = sy + rr(-h, h);
      if (rnd() % 3 == 0) dy = sy;
      if (rnd() % 3 == 0) dx = sx;
      dx = std::max(0, std::min(dx, 2048 - w)); dy = std::max(y0, std::min(dy, y1 - h));
      copy(sx, sy, w, h, dx, dy, f); break; }
    case 6: fill(X(w), Y(h), w, h, CONSTF[f & 3]); break;
    case 7: case 8: hwrite(rnd() & 15, X(w), Y(h), w, h, f); break;
    case 9: rnd() % 2 ? hfill(X(w), Y(h), w, h, f) : tile(rr(0, 127) * 16, Y(h), X(w), Y(h), w, h, f); break;
    case 10: hread(rnd() & 15, X(w), Y(h), w, h); break;
    default: if (y0 == 0) dots(rr(1, 30), f, rnd() % 4); break;
  }
}

static void glyph(int c, int col, int row, bool inv) {  // the monitor's character cell
  uint32_t o = 0xC0000 | ((c - 32) & 0xe0) << 7 | ((c - 32) & 31) << 5;
  uint16_t g[24] = {};
  for (int i = 0; i < 16; i++) g[i + 5] = rd(o + 2 * i) & 0xff00;
  wr(0x60630, inv ? 0 : 15); wr(0xA000 + 2 * (row * 24 + 8), col * 10 + 8); wr(0x44000 + 2 * 23, col * 10 + 18);
  for (uint16_t v : g) wr(0x70230, v);
}

static std::string arg(const char *k, const char *d) {
  std::string m = Verilated::commandArgsPlusMatch(k);
  return m.empty() ? d : m.substr(strlen(k) + 1);
}
static void frame_check(const char *what, int nframes, bool work, bool expect_bad = false, int settle = 2) {
  phase = what;
  uint64_t f = vid.frames;
  while (vid.frames < f + settle) tick(); // let the fetched lines of the old picture go
  vid.bad = 0; vid.checking = true; f = vid.frames;
  while (vid.frames < f + nframes) { if (work) random_op(1024, 2048); else tick(); }
  vid.checking = false;
  if (expect_bad) { if (!vid.bad) die("a starved scan-out was not noticed"); }
  else if (vid.bad) die("%lu wrong pixels", (unsigned long)vid.bad);
  printf("  %-44s %d frames, %s\n", what, nframes, expect_bad ? "errors seen, as it should" : "every pixel right");
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  rs = 0x9E3779B97F4A7C15ull * strtoull(arg("seed=", "1").c_str(), 0, 0) | 1;
  for (int i = 0; i < 10; i++) rnd();
  uint64_t nops = strtoull(arg("ops=", "25000").c_str(), 0, 0);
  std::string ff = arg("font=", ""), image = arg("image=", "");
  t = new Vtb_fb;
  rot = atoi(arg("rot=", "0").c_str());
  vesa = atoi(arg("vesa=", "0").c_str());
  turned_now = rot != 0; geom(turned_now);
  pix_ps = 1e6 / pix_mhz(rot);
  t->rot = rot; t->vesa = vesa;
  // every input set: +verilator+rand+reset+2 starts the inputs random too
  t->clk = t->clk_pix = 0; t->pix_en = 1; t->rst_n = 0; t->s_sel = 0; t->fs_ack = t->fg_ack = 0;
  t->ext = 0; t->xhold = 0; t->park = 0; t->eval();
  for (auto &w : font) w = rnd() << 16 ^ rnd();
  if (!ff.empty()) {
    FILE *f = fopen(ff.c_str(), "rb"); std::vector<uint8_t> b(0x40000);
    if (!f || fread(b.data(), 1, b.size(), f) != b.size()) die("font file %s", ff.c_str());
    fclose(f);
    for (int i = 0; i < 0x10000; i++) font[i] = b[4 * i] << 24 | b[4 * i + 1] << 16 | b[4 * i + 2] << 8 | b[4 * i + 3];
  }
  for (int i = 0; i < 20; i++) tick();
  t->rst_n = 1; for (int i = 0; i < 20; i++) tick();
  wr(0x80000, 0);
  load_random(true);

  if (!image.empty()) {
    phase = "image"; reset_engine(); fill(0, 0, 2048, 1024, 3);
    const char *l[] = {"SONY NET WORK STATION MC68030 Monitor Release 1.6", "", "NEWS> ", "",
      " !\"#$%&'()*+,-./0123456789:;<=>?", "@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_", "`abcdefghijklmnopqrstuvwxyz{|}~"};
    for (int r = 0; r < 7; r++) for (int c = 0; l[r][c]; c++) glyph(l[r][c], c, r + 1, false);
    const uint16_t jis[] = {0x467c, 0x4b5c, 0x386c, 0x3441, 0x3b7a, 0x2422, 0x2424, 0x2426, 0x2522, 0x2524, 0x2526, 0x5021, 0x7421};
    for (int k = 0; k < 13; k++) {
      int c = jis[k], i, hi = c & 0x7000;
      if (hi == 0x2000 || hi == 0x7000) i = (c & 31) | (c & 0x60) << 5 | (c & 0x700) >> 1 | (hi == 0x7000) << 12;
      else if (hi < 0x5000) i = (c & 0x7f) | (c & 0xf00) >> 1 | (c & 0x4000) >> 3;
      else i = (c & 0x7f) | (c & 0xf00) >> 1 | (c & 0x2000) >> 2 | 0x1000;
      wr(0x60630, 15); wr(0x8000 + 2 * 240, 24 + 20 * k); wr(0x22000, 0); wr(0x44000 + 2 * 15, 40 + 20 * k);
      for (int r = 0; r < 16; r++) wr(0x70230, rd(0xC0000 + 32 * i + 2 * r));
    }
    idle(); from_mem();
    for (int f = 0; f < 16; f++) { int x = 24 + 96 * (f % 8), y = 300 + 96 * (f / 8);
      hfill(x, y, 80, 80, 15); copy(8, 32, 72, 72, x + 4, y + 4, f); }
    copy(8, 32, 500, 80, 11, 560, 15); copy(11, 560, 500, 80, 200, 590, 6);
    idle(); compare("image", 0, 0, 2048, 2048);
    wr(0x60e30, 15); wr(0x60a30, 0x8000); wr(0x45ffe, 4095); wr(0x22000, 0);
    for (int i = 0; i < 816; i++) { wr(0x1a000 + 2 * (800 + i % 200), i); wr(0x1a000 + 2 * (999 - i % 200), i); }
    while ((rd(0x80000) & 3) == 3) {} reset_engine();
    frame_check("image", 1, false);
    FILE *f = fopen(image.c_str(), "wb"); if (!f) die("cannot write %s", image.c_str());
    fprintf(f, "P5\n%d %d\n255\n", HA, VA); fwrite(vid.img.data(), 1, (size_t)HA * VA, f); fclose(f);
    printf("PASS image in %s\n", image.c_str()); return 0;
  }

  phase = "registers";
  bool be;
  if (t->irq) die("interrupt after reset");
  slot(false, 0x600000, 0, 15, &be); if (!be) die("no bus error in an empty slot range");
  if ((rd(0x80000) & ~4) != 0x20) die("status after reset is %04x", rd(0x80000));
  wr(0x60730, 3); wr(0x603b0, 0); wr(0x8000, 0); wr(0x22000, 0); wr(0x54000 + 198, 100);   // engine off
  if (rd(0x80000) & 3) die("a command ran with the engine off");
  compare("engine off", 0, 0, 2048, 2048);
  slot(true, B | 0x80000, 0, 8); slot(true, B | 0x80000, 0x01000000, 8);                   // bytes
  fill(3, 5, 100, 9, 3); idle(); compare("engine on by a byte write", 3, 5, 100, 9);
  if (rd(0x70130) || rd(0x40000) || rd(0xa0000)) die("stray reads");
  for (int i = 0; i < 3000; i++) {
    uint32_t a = rnd() & 0x3fffe; if (i & 1) a = (a & 0x3ffe0) | (i & 31 & ~1);
    uint16_t w = font[a >> 2] >> (a & 2 ? 0 : 16), v = rd(0xC0000 | a);
    if (v != w) die("font ROM at %05x: %04x, expected %04x", a, v, w);
    if (slot(false, B | 0xC0000 | (a & ~3), 0, 15) != font[a >> 2]) die("font ROM longword at %05x", a & ~3);
  }
  printf("  registers, font ROM, bus error range: ok\n");

  phase = "directed copies";
  for (int s = 0; s < 16; s++) for (int d = 0; d < 16; d++) for (int dir = 0; dir < 4; dir++) {
    int w = rr(1, 70), h = rr(1, 4), a = 16 * rr(8, 50), b = 16 * rr(60, 110), ya = rr(0, 900), yb = rr(1000, 2000);
    copy((dir & 1 ? a : b) + s, dir & 2 ? ya : yb, w, h, (dir & 1 ? b : a) + d, dir & 2 ? yb : ya, rnd() % 16);
    idle(); compare("copy", (dir & 1 ? b : a) + d, dir & 2 ? yb : ya, w, h);
  }
  phase = "directed host writes";
  for (int s = 0; s < 16; s++) for (int d = 0; d < 16; d++) for (int w : {1, 15, 16, 17, rr(2, 80)}) {
    int x = 16 * rr(0, 100) + d, y = rr(0, 2000), h = rr(1, 3);
    hwrite(s, x, y, w, h, rnd() % 16); idle(); compare("host write", x, y, w, h);
  }
  phase = "directed reads";
  for (int s = 0; s < 16; s++) for (int d = 0; d < 16; d++) hread(d, 16 * rr(0, 100) + s, rr(0, 2000), rr(1, 60), rr(1, 3));
  phase = "small overlaps";
  for (int dy = -1; dy <= 1; dy++) for (int dx = -34; dx <= 34; dx++) for (int k = 0; k < 2; k++) {
    int x = rr(40, 1800), y = rr(4, 2000), w = rr(1, 100), h = rr(1, 4);
    copy(x, y, w, h, x + dx, y + dy, k ? 15 : rnd() % 16); idle(); compare("overlap", x + dx, y + dy, w, h);
  }
  phase = "repeating overlaps";
  for (int d = -50; d <= 50; d++) for (int right = 0; right < 2; right++) for (int k = 0; k < 4; k++) {
    int x = rr(60, 1700), y = rr(4, 2000), w = rr(1, 200), h = rr(1, 3);
    smear(x, y, w, h, x + d, right, k ? 15 : rnd() % 16); idle(); compare("repeating overlap", x + d, y, w, h);
  }
  phase = "every function";
  for (int f = 0; f < 16; f++) {
    int x = rr(0, 1900), y = rr(0, 2000);
    copy(rr(0, 1900), rr(0, 2000), 77, 3, x, y, f); idle(); compare("function", x, y, 77, 3);
    dots(40, f, true); dots(20, f, false); idle(); compare("dots", 0, 0, 2048, 2048);
  }
  phase = "empty and whole";
  wr(0x60730, 15); wr(0x60330, 0); wr(0x8000, 35); wr(0x22000, 2); wr(0x54000, 35); idle();       // no width
  compare("empty", 0, 0, 2048, 2048);
  copy(0, 24, 2048, 2024, 0, 0, 15); idle(); compare("scroll", 0, 0, 2048, 2048);
  load_random(true);
  printf("  alignments, overlaps, functions: ok\n");

  phase = "random operations";
  int prof = 0;
  for (uint64_t n = 0; n < nops; n++) {
    if (n % 1000 == 0) {
      prof = (n / 1000) % 4;
      static const int P[4][5] = {{6, 40, 10, 20, 40}, {0, 2, 0, 0, 1}, {1, 200, 50, 30, 150}, {12, 16, 0, 40, 60}};
      mem.lat_lo = P[prof][0]; mem.lat_hi = P[prof][1]; mem.gap_pct = P[prof][2]; mem.steal_pct = P[prof][3]; mem.steal = P[prof][4];
      sometimes_wait = n / 4000 % 2 == 0;
      idle(); load_random(true);
    }
    random_op(0, 2048);
    if (n % 16 == 15) { idle(); compare("random operation", 0, 0, 64, 1); }
    if (n % 250 == 249) { idle(); compare("random operation", 0, 0, 2048, 2048); }
  }
  idle(); compare("random operation", 0, 0, 2048, 2048);
  printf("  %lu raster operations: ok (%lu memory reads, %lu writes)\n", (unsigned long)ops, (unsigned long)mem.fg_rd, (unsigned long)mem.fg_wr);
  int lo = 1 << 30; for (auto &m : cov) for (auto &r : m) for (uint64_t c : r) lo = std::min(lo, (int)c);
  if (lo < 2) die("an alignment was tried only %d times", lo);
  for (uint64_t c : fcov) if (c < 20) die("a function was tried only %lu times", (unsigned long)c);
  printf("  each of 3 x 256 source and destination alignments: %d times or more\n", lo);

  phase = "reset during an operation";
  sometimes_wait = false;
  for (int i = 0; i < 300; i++) {
    int k = rnd() % 3;
    if (k == 0) copy(5, 5, 900, 20, 300, 1000, 6);
    else if (k == 1) { wr(0x60630, 15); wr(0x8000, 3); wr(0x22000, 0); wr(0x44000 + 20, 500); for (int j = rr(0, 20); j; j--) wr(0x70230, rnd()); }
    else fill(100, 100, 900, 40, 5);
    for (int j = rr(0, 300); j; j--) tick();
    reset_engine();
    if (int s = rd(0x80000) & 3) die("status %d after a reset, %d still later", s, (for_clocks(400), rd(0x80000) & 3));
    if (i & 1) {           // straight on, rows the aborted operations leave alone
      region_only = true;
      for (int k = 0; k < 2; k++) {
        int w = rr(1, 100), x = rr(60, 1900), y = rr(1500, 1700), f = rnd() % 16;
        copy(rr(0, 1900), rr(1200, 1400), w, 2, x, y, f); idle(); compare("copy right after a reset", x, y, w, 2);
      }
      region_only = false;
    }
    while (t->fg_req) tick();
    for_clocks(4);
    static std::vector<uint32_t> a; a = fbm; for (int j = 0; j < 100; j++) tick();
    if (a != fbm) die("writes go on after a reset");
    int x = rr(0, 1900), y = rr(0, 2000);
    hwrite(rnd() & 15, x, y, 0 + rr(1, 100), 2, 15); idle();
    from_mem();
    copy(x, y, 60, 4, rr(0, 1900), rr(0, 2000), 15); idle(); compare("copy after a reset", 0, 0, 2048, 2048);
  }
  printf("  300 resets during operations: ok\n");

  phase = "interrupts";
  sometimes_wait = true; idle(); wr(0x80000, 0x11);
  if (t->irq) die("done interrupt too early");
  fill(0, 0, 100, 4, 12); idle(); for (int i = 0; i < 4; i++) tick();
  if (!t->irq || !(rd(0x80000) & 0x10)) die("no done interrupt");
  wr(0x80000, 1); tick(); tick(); if (t->irq || rd(0x80000) & 0x10) die("done interrupt not cleared");
  wr(0x80000, 9); { uint64_t f = vid.frames; while (!t->irq) { tick(); if (vid.frames > f + 2) die("no vsync interrupt"); } }
  if (!(rd(0x80000) & 8) || !(rd(0x80000) & 4)) die("vsync status");
  wr(0x80000, 1); tick(); tick(); if (t->irq) die("vsync interrupt not cleared");
  printf("  interrupts: ok\n");

  auto lat = [](int lo, int hi, int g, int s, int st) { mem.lat_lo = lo; mem.lat_hi = hi; mem.gap_pct = g; mem.steal_pct = s; mem.steal = st; };
  load_random(true);
  lat(6, 40, 10, 20, 40);    frame_check("scan-out, engine busy", 2, true);
  // turned, a band of 64 lines takes 1024 reads of a longword pair: about 95 clocks each at most
  if (rot) { lat(50, 80, 0, 20, 40); frame_check("scan-out, 50 to 120 clocks a read", 1, false); }
  else     { lat(150, 200, 0, 20, 100); frame_check("scan-out, 150 to 300 clocks a burst", 1, false); }
  dim = 0xC0; wr(0x80000, dim | 1); vid.white = 64;
  pix_ps = 1e6 / 64.0; lat(6, 40, 10, 20, 40); frame_check("scan-out, 64 MHz, darkest", 1, true);
  dim = 0; wr(0x80000, 1); vid.white = 255;
  pix_ps = 1e6 / pix_mhz(rot); lat(700, 700, 0, 0, 1); frame_check("scan-out, 700 clocks a burst", 1, false, true);
  lat(6, 40, 10, 20, 40);    frame_check("scan-out, after starvation", 1, false);

  if (rot) {
    // asked for anywhere in a frame, mid-band, or with the engine busy; the
    // first whole frame after the change must be right
    static const char *NAME[3] = {"upright", "clockwise", "anticlockwise"};
    const int seq[] = {3 - rot, 0, rot, 0, 3 - rot, rot, 0, rot};
    int mid_band = 0;
    vs_check = true; last_vs = -1;
    for (int i = 0; i < 8; i++) {
      int to = seq[i], how = i % 3;
      for_clocks(rr(1, 1700000));
      if (how == 1 && turned_now) {
        while (!t->band_busy) tick();
        for_clocks(rr(1, 2000));
        mid_band += t->band_busy;
      }
      // the picture stays as it was until the frame ends
      phase = "before a change"; vid.bad = 0; vid.checking = true;
      t->rot = to;
      uint64_t c = n_clk;
      while (t->rot_on != to) {
        if (how == 2) random_op(1024, 2048); else tick();
        if (n_clk - c > 4000000) die("a change to %s not taken", NAME[to]);
      }
      vid.checking = false;
      if (vid.bad) die("%lu wrong pixels before the change to %s was taken", (unsigned long)vid.bad, NAME[to]);
      char what[64]; snprintf(what, sizeof what, "changed to %s%s", NAME[to], how == 2 ? ", engine busy" : "");
      frame_check(what, 1, how == 2, false, 1);
    }
    if (!mid_band) die("no change asked for mid-band");
    if (n_gaps != (vesa ? 0u : 6u)) die("%lu pixel clock changes, %d expected", (unsigned long)n_gaps, vesa ? 0 : 6);
    if (!vesa && n_runt < 6 * 7000) die("%lu pulses while held", (unsigned long)n_runt);
    printf("  %lu vsyncs taken, %.3f to %.3f ms apart, %lu pixel clock changes\n", (unsigned long)n_vs,
           vs_lo / 1e9, vs_hi / 1e9, (unsigned long)n_gaps);
  }
  {
    // handed to a raster in core clocks as the own vsync ends, and back with
    // the own raster held at the end of its vsync, at random points
    vs_check = true; last_vs = -1;
    uint64_t gaps0 = n_gaps;
    int through_gap = 0;
    for (int i = 0; i < 6; i++) {
      for_clocks(rr(1, 1700000));
      t->xhold = 1;
      for (uint64_t c = n_clk; !t->x_at; tick()) if (n_clk - c > 4000000) die("core-clock raster not held");
      bool q = t->own_vs;
      for (uint64_t c = n_clk;; q = t->own_vs) { tick(); if (q && !t->own_vs) break; if (n_clk - c > 4000000) die("no own vsync"); }
      t->ext = 1; t->xhold = 0;
      if (rot && i % 2) t->rot = i % 4 == 1 ? 0 : rot;     // turned or not behind the scaler
      for_clocks(rr(20000, 3000000));
      if (!t->copy) die("no copy while handed over");
      t->park = 1; vid.hold = true; vid.synced = false;
      for (uint64_t c = n_clk; !t->parked; tick()) if (n_clk - c > 4000000) die("own raster not held");
      uint32_t hc = (uint32_t)(t->p_pos >> 22) & 0xFFF, vc = (uint32_t)(t->p_pos >> 10) & 0xFFF;
      if (hc != 0 || vc != (uint32_t)(VA + VFP + VS)) die("held at %u,%u", hc, vc);
      t->xhold = 1;
      for (uint64_t c = n_clk; !t->x_at; tick()) if (n_clk - c > 4000000) die("core-clock raster not stopped");
      if (i % 3 == 0) {                   // a setting of the pixel clock while held
        gap_at = now_ps + 1e6; gap_end = gap_at + GAP; gap_ps = pix_ps; through_gap++;
        while (gap_at >= 0 || held) tick();
      }
      t->ext = 0; t->park = 0; vid.hold = false; vid.resync_de = true; vid.pde_in = true;
      char what[64]; snprintf(what, sizeof what, "handed back%s, %s", i % 3 == 0 ? " through a clock setting" : "", rot ? "turned" : "upright");
      frame_check(what, 1, false, false, 0);
      if (t->copy) die("copy on after the hand-back");
    }
    if (n_gaps - gaps0 < (uint64_t)through_gap) die("pixel clock not set while held");
    printf("  handed over and back 6 times: %lu vsyncs, %.3f to %.3f ms apart\n", (unsigned long)n_vs, vs_lo / 1e9, vs_hi / 1e9);
  }
  printf("PASS %lu clocks, %lu pixel clocks, %lu frames\n", (unsigned long)n_clk, (unsigned long)n_pix, (unsigned long)vid.frames);
  return 0;
}
