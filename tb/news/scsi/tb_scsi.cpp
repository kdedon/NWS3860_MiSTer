// Drives the SCSI channels the way the monitor ROM, the I/O processor's
// kernel and a polling driver do, and the floppy controller the way the
// monitor does. Data is compared end to end with an image model.
#include "Vtb_scsi.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <functional>
#include <map>
#include <random>
#include <string>
#include <vector>
typedef uint8_t u8;
typedef uint32_t u32;
typedef uint64_t u64;
typedef std::vector<u8> Bytes;

static Vtb_scsi *t;
static std::mt19937 rng;
static u64 now;
static int errs;
static u32 rnd(u32 n) { return n ? rng() % n : 0; }
#define FAIL(...) do { printf("%llu: ", (unsigned long long)now); printf(__VA_ARGS__); printf("\n"); \
                       if (++errs > 20) { printf("FAIL\n"); exit(1); } } while (0)
#define CHECK(c, ...) do { if (!(c)) FAIL(__VA_ARGS__); } while (0)

double sc_time_stamp() { return now; }

// ------------------------------------------------------------ images
static const u64 HD = 2711908, MO = 579018, FD = 2880;
static u64 blocks[4];
static int gen[4];                 // which image: each has other contents
static std::map<u32, std::vector<u8>> img[4];
static u8 pat(int l, u32 lba, int i) { return (lba * 2654435761u >> 11) ^ (i * 7) ^ (i >> 8) ^ (l * 0x35) ^ (gen[l] * 0x5b); }
static u8 img_file(int l, u32 lba, int i) {
  auto it = img[l].find(lba);
  return it == img[l].end() ? pat(l, lba, i) : it->second[i];
}

// The CD-ROM's disc (lane 3): track 1 data from frame 0, then audio and
// data tracks. Its image is the data track as 2048-byte sectors, with the
// TOC window at block C000_0000 and frame f (2352 bytes raw) at 8000_0000 + 5f.
struct CdTrack { u32 start; bool data; };
static std::vector<CdTrack> cd_trk;
static u32 cd_lead;
static int cd_xa;                   // the data track is Mode 2 (form 1 sectors at 24)
static const u32 W_RAW = 0x80000000u, W_TOC = 0xC0000000u;
static void cd_disc(int kind) {
  if (kind == 0) { cd_trk = {{0, true}, {1500, false}, {1800, false}, {2200, true}}; cd_lead = 2300; }
  else if (kind == 1) { cd_trk = {{0, true}, {1200, false}}; cd_lead = 1900; }
  else if (kind == 3) { cd_trk = {{0, true}, {300, false}, {308, false}, {318, true}}; cd_lead = 400; }
  else { cd_trk = {{0, true}}; cd_lead = 1000; }
  cd_xa = kind == 2;
}
static int cd_track_of(u32 f) { int k = 0; for (size_t i = 0; i < cd_trk.size(); i++) if (cd_trk[i].start <= f) k = i; return k; }
static u8 bcd(int v) { return u8(v / 10 * 16 + v % 10); }
// a sample of the audio: a 441 Hz sine on the left, its cosine on the right, at amplitude cd_amp
static double cd_amp = 30000;
static bool cd_square;
static int16_t cd_sample(u32 f, int s, int c) {
  long n = long(f) * 588 + s;
  if (cd_square) return (n / 50) % 2 ? -32767 : 32767;
  double ph = 2 * 3.14159265358979 * (n % 100) / 100.0;
  return int16_t(lround(cd_amp * (c ? cos(ph) : sin(ph))));
}
static u8 cd_raw(u32 f, int j) {
  int k = cd_track_of(f);
  if (!cd_trk[k].data) { int16_t v = cd_sample(f, j / 4, j / 2 % 2); return j % 2 ? u8(v >> 8) : u8(v); }
  u32 a = f + 150;
  if (j < 12) return j == 0 || j == 11 ? 0 : 0xff;
  if (j == 12) return bcd(a / 4500);
  if (j == 13) return bcd(a / 75 % 60);
  if (j == 14) return bcd(a % 75);
  if (j == 15) return cd_xa ? 2 : 1;
  int d = j - (cd_xa ? 24 : 16);
  if (k == 0 && d >= 0 && d < 2048) return pat(3, f * 4 + d / 512, d % 512);
  return u8(f * 7 + j * 13 + gen[3]);
}
static u8 cd_toc(int i) {
  if (i == 0) return 1;
  if (i == 1) return cd_trk.size();
  if (i == 2) return cd_xa ? 2 : 1;
  int k = i / 4;
  if (i < 4 || i >= 404 || (k > int(cd_trk.size()) && k != 100)) return 0;
  u32 a = k == 100 ? cd_lead : cd_trk[k - 1].start;
  bool data = k == 100 ? cd_trk.back().data : cd_trk[k - 1].data;
  switch (i % 4) { case 0: return data ? 0x14 : 0x10; case 1: return a >> 16; case 2: return a >> 8; default: return a; }
}
static u8 cd_img(u32 lba, int i) {
  if (lba >= W_TOC) return lba == W_TOC ? cd_toc(i) : 0;
  if (lba >= W_RAW) { u64 o = u64(lba - W_RAW) * 512 + i; u32 f = o / 2560, j = o % 2560; return j < 2352 && f < cd_lead ? cd_raw(f, j) : 0; }
  return lba < blocks[3] ? pat(3, lba, i) : 0;
}

// the image as the guest sees it: with Main's code, its buffered writes too
static u8 (*img_hook)(int l, u32 lba, int i);
static u8 img_byte(int l, u32 lba, int i) {
  if (l == 3) return blocks[3] ? cd_img(lba, i) : 0;
  return img_hook && l < 2 ? img_hook(l, lba, i) : img_file(l, lba, i);
}
static int main_ret;
static bool in_main, real_main;    // Main's code runs and clocks the bench; it is the Main
static bool main_service(int l, bool wr, u32 lba, int n);
static void main_mount(int l, u64 n);
static void main_step();

// ------------------------------------------------------------ DDR3, the disks' area
// Writes land some time after the port took them, but before any later read.
static u64 ddr[1024];
struct Land { u64 t, d; int a; };
static std::vector<Land> land;
static bool mute_end;               // an ack without words or reply has just ended
static struct { std::vector<std::pair<u64, int>> rd; u64 last = 0, gap = 0; int left = 0, a = 0, busy = 0; } dk;
static int dk_pct = 20, dk_lat = 60, dk_land = 300;
static u64 n_burst;
static void settle(bool all) {
  size_t i = 0;
  for (; i < land.size() && (all || land[i].t <= now); i++) ddr[land[i].a] = land[i].d;
  land.erase(land.begin(), land.begin() + i);
}
static void dk_step() {
  settle(false);
  t->dk_dout_ready = 0; t->dk_dout = u64(rng()) << 32 | rng();
  if (!dk.rd.empty() && dk.rd[0].first <= now) {
    t->dk_dout_ready = 1; t->dk_dout = ddr[dk.rd[0].second]; dk.rd.erase(dk.rd.begin());
  }
  if (!t->dk_busy) {
    CHECK(!(t->dk_rd && t->dk_we), "DDR3: RD and WE together");
    if (t->dk_rd) {
      n_burst++;
      CHECK(!dk.left, "DDR3: read inside a write burst");
      CHECK(t->dk_burst && t->dk_addr + t->dk_burst <= 1024, "DDR3: burst of %d from %03x", t->dk_burst, t->dk_addr);
      settle(true);
      if (dk.last < now) dk.last = now;
      dk.last += 10 * (12 + rnd(dk_lat));
      for (int i = 0; i < t->dk_burst; i++) { dk.last += 10 * (rnd(8) ? 1 : 1 + rnd(dk_lat / 5 + 1)); dk.rd.push_back({dk.last, (t->dk_addr + i) & 1023}); }
    }
    if (t->dk_we) {
      if (!dk.left) { dk.a = t->dk_addr; dk.left = t->dk_burst; n_burst++; CHECK(dk.left && dk.a + dk.left <= 1024, "DDR3: burst of %d to %03x", dk.left, dk.a); }
      u64 at = now + 10 * rnd(dk_land + 1);
      if (!land.empty() && at < land.back().t) at = land.back().t;
      land.push_back({at, t->dk_din, dk.a++ & 1023}); dk.left--; dk.gap = now;
    }
  }
  CHECK(!dk.left || now - dk.gap < 4000000 / 100 * 10, "DDR3: a write burst stops with %d beats to come", dk.left);
  if (dk.left && now - dk.gap >= 400000) dk.left = 0;
}
static void dk_busy_step() {
  if (dk.busy) dk.busy--; else if (dk_pct && !rnd(1000)) dk.busy = 20 + rnd(280);
  t->dk_busy = dk.busy || int(rnd(100)) < dk_pct;
}

// ------------------------------------------------------------ Main
// How it serves a request of the disks: with bytes (a stock Main), through
// DDR3, with an ack and nothing else, with an ack and the reply to the
// request before. A request that is not in DDR3 as Main expects it goes by bytes.
enum How { BYTES, DDR, MUTE, OLD };
static int how_pct[4] = {100, 0, 0, 0};
static int n_how[4], n_filled;
static u64 last_rq;
static const u64 SEQ = 0xffull << 48, FILLED = 1ull << 44, TAG = 0xd5ull << 56;

// After a new image during a command: no request for that disk until the
// command ends, but the one already up.
static int stop_l = -1, defer = -1, n_stopped;
static bool stop_one;
static void stop_lane(int l);

struct Sd { int st = 0, wait = 0, l = 0, n = 0, a = 0, how = 0; bool wr = false, pl = false; u32 lba = 0; u64 rq = 0; } sd;
static int sd_ops, sd_slow = 400, sd_stall = 0, n_frames, n_tocs, pl_slow;
static std::vector<u32> fr_log;      // frames asked for, in order
static long look;                                       // clocks until Main looks for requests again
static int chunk = 8;                                   // blocks of the largest image access
static struct { int l = -1; u32 lo = 0, hi = 0; } may;   // the only blocks a write may touch, if l is set
static u32 lanes(const VlWide<4> &v, int l) { return v[l]; }
// Main fails the next accesses of lane l (reads or writes) that touch blocks
// lo-hi with an error reply; the access it failed
static struct { int l = -1, left = 0; bool wr = false; u32 lo = 0, hi = 0, at = 0, n = 0; } fault_at;
static int n_err_replies;
static void img_put(int l, u32 lba, int i, u8 v) {
  if (l == 3) { FAIL("a write to the CD-ROM"); return; }
  if (!blocks[l]) return;
  auto &b = img[l][lba];
  if (b.empty()) for (int k = 0; k < 512; k++) b.push_back(pat(l, lba, k));
  b[i] = v;
}
static void sd_step() {
  t->sd_buff_wr = 0;
  switch (sd.st) {
  case 0:
    if (defer >= 0) { img[defer].clear(); gen[defer]++; defer = -1; }
    if (look > 0) { look--; break; }
    for (int l = 0; l < 4; l++) if ((t->sd_rd | t->sd_wr) >> l & 1) {
      if (l == stop_l) { CHECK(stop_one, "lane %d: a request after a new image", l); stop_one = false; }
      sd.st = 1; sd.l = l; sd.wait = rnd(sd_slow); sd.wr = t->sd_wr >> l & 1; sd.lba = lanes(t->sd_lba, l);
      sd.n = ((t->sd_blk_cnt >> (6 * l) & 63) + 1) * 512; sd.how = BYTES; sd.rq = 0; sd.pl = l == 3 && t->cd_fetch;
      if (sd.pl && pl_slow) sd.wait = pl_slow;
      if (l == 2) break;
      // the request is there before sd_rd or sd_wr, the reply to an earlier one is gone
      u64 want = u64(l) << 40 | u64(sd.wr ? 2 : 1) << 38 | u64(sd.n / 512 - 1) << 32 | sd.lba, rq = ddr[1];
      CHECK((rq & ~(SEQ | FILLED | TAG)) == want && ((rq & TAG) == TAG || !(rq & TAG)), "request %016llx in DDR3 for %016llx",
            (unsigned long long)rq, (unsigned long long)want);
      CHECK(ddr[0] != rq, "the request is in DDR3 with its reply");
      CHECK(rq != last_rq, "the same request twice");
      int p = rnd(100), h = 0;
      while (h < 3 && p >= how_pct[h]) p -= how_pct[h++];
      // what Main takes for a request; a word that is not one goes by bytes
      if (h == DDR && (rq & ~SEQ) != (TAG | want | (sd.wr ? FILLED : 0))) h = BYTES;
      if ((h == MUTE || h == OLD) && !(rq & TAG)) h = BYTES;       // after a restart it works again
      if (sd.wr && h == DDR) n_filled++;
      if (!sd.wr) for (int i = 512; i < 1024; i++) ddr[i] = u64(rng()) << 32 | rng();
      sd.how = h; sd.rq = rq; n_how[h]++;
      break;
    }
    break;
  case 1:
    if (sd.wait-- > 0) break;
  {
    bool generic = sd.how == 9;      // Main's code had no image for it, else it has served it
    if (generic) {
      sd.how = BYTES;
      if (main_ret) { sd_ops++; last_rq = sd.rq; sd.st = 0; break; }
    }
    // a disk that is ejected during a command: Main takes the data and drops it
    if (sd.l == 3 && sd.lba >= W_RAW) {
      bool toc = sd.lba == W_TOC && sd.n == 512, frame = sd.lba < W_TOC && (sd.lba - W_RAW) % 5 == 0 && sd.n == 2560;
      CHECK(toc || frame, "CD-ROM: window access %08x + %d", sd.lba, sd.n / 512);
      CHECK(!frame || (sd.lba - W_RAW) / 5 < cd_lead, "CD-ROM: frame %u past the lead-out", (sd.lba - W_RAW) / 5);
      if (frame && sd.pl && sd.how < MUTE) { n_frames++; fr_log.push_back((sd.lba - W_RAW) / 5); } else if (!frame) n_tocs++;
    } else
    CHECK(!blocks[sd.l] || sd.lba + sd.n / 512 <= blocks[sd.l], "lane %d block %u + %d is outside the image", sd.l, sd.lba, sd.n / 512);
    CHECK(sd.n / 512 <= chunk, "access of %d blocks", sd.n / 512);
    CHECK((sd.wr ? t->sd_wr : t->sd_rd) >> sd.l & 1 && lanes(t->sd_lba, sd.l) == sd.lba, "request withdrawn or changed");
    if (sd.wr && may.l >= 0) CHECK(sd.l == may.l && sd.lba >= may.lo && sd.lba + sd.n / 512 <= may.hi,
      "lane %d: blocks %u + %d written, not asked for", sd.l, sd.lba, sd.n / 512);
    if (real_main && sd.l < 2 && !generic) {
      sd.how = 9; main_service(sd.l, sd.wr, sd.lba, sd.n); break;
    }
  }
    if (sd.how == DDR && fault_at.left > 0 && sd.l == fault_at.l && sd.wr == fault_at.wr &&
        sd.lba < fault_at.hi && sd.lba + sd.n / 512 > fault_at.lo) {
      CHECK(ddr[1] == sd.rq, "request changed while Main serves it");
      fault_at.left--; fault_at.at = sd.lba; fault_at.n = sd.n / 512; n_err_replies++;
      ddr[0] = (sd.rq & ~(0xffull << 56)) | 0xe5ull << 56;
    } else if (sd.how == DDR) {
      CHECK(ddr[1] == sd.rq, "request changed while Main serves it");
      for (int i = 0; i < sd.n; i++) {
        u64 &w = ddr[512 + i / 8]; int sh = 8 * (i % 8);
        if (sd.wr) img_put(sd.l, sd.lba + i / 512, i % 512, w >> sh);
        else w = (w & ~(0xffull << sh)) | u64(img_byte(sd.l, sd.lba + i / 512, i % 512)) << sh;
      }
      ddr[0] = sd.rq;
    }
    if (sd.how == OLD) ddr[0] = last_rq;
    if (sd.l != 2) last_rq = sd.rq;
    sd.a = sd.how == BYTES ? 0 : sd.n; sd.st = 2; sd.wait = 3 + rnd(10);
    t->sd_ack = 1 << sd.l; t->sd_buff_addr = 0; sd_ops += sd.how < MUTE;
    break;
  case 2:
    if (sd.wait-- > 0) break;
    if (sd.a == sd.n) { t->sd_ack = 0; sd.st = 0; mute_end = sd.how == MUTE; break; }
    if (!sd.wr) {
      t->sd_buff_addr = sd.a; t->sd_buff_wr = 1;
      t->sd_buff_dout = img_byte(sd.l, sd.lba + sd.a / 512, sd.a % 512);
      sd.a++; sd.wait = sd_stall && !rnd(2000) ? rnd(sd_stall) : rnd(3);
    } else { t->sd_buff_addr = sd.a; sd.st = 3; sd.wait = 1; }
    break;
  case 3:
    if (sd.wait-- > 0) break;
    img_put(sd.l, sd.lba + sd.a / 512, sd.a % 512, t->sd_buff_din >> (8 * sd.l));
    sd.a++; sd.st = 2; sd.wait = sd_stall && !rnd(2000) ? rnd(sd_stall) : rnd(3);
    break;
  }
}
// an image access under way, in any of its steps
static bool disk_busy() { return sd.st || (t->sd_rd | t->sd_wr) || !t->sd_idle; }

// ------------------------------------------------------------ memory
static u8 *mem;
static int mem_slow = 12, mwait[2] = {-1, -1}, mgap;
static void mem_step() {
  t->m_ack = 0;
  t->m_rdata = rng();
  if (mgap) { mgap--; return; }
  for (int c = 0; c < 2; c++) if (t->m_req >> c & 1) {
    if (mwait[c] < 0) mwait[c] = rnd(50) ? rnd(mem_slow) : rnd(400);
    if (mwait[c]-- > 0) continue;
    mwait[c] = -1;
    u32 a = (c ? t->m_addr >> 25 : t->m_addr & 0x1ffffff) * 4;
    u32 be = t->m_be >> (4 * c) & 15;
    u32 w = t->m_wdata >> (32 * c), r = 0;
    for (int i = 0; i < 4; i++) {
      if ((t->m_we >> c & 1) && (be >> (3 - i) & 1)) mem[a + i] = w >> (24 - 8 * i);
      r = r << 8 | mem[a + i];
    }
    t->m_rdata = r;
    t->m_ack = 1 << c;
    mgap = 1;        // the request falls on the next clock
    break;
  }
}

static std::function<void()> watch;
// a new image for lane pend.l while its request is up and Main has not seen it
static struct { int l = -1, step = 0; } pend;
static int n_pend[3];
static void pend_step() {
  int l = pend.l;
  if (l < 0) return;
  if (pend.step == 0) {
    if (((t->sd_rd | t->sd_wr) >> l & 1) && sd.st == 0 && look > 1) {
      img[l].clear(); gen[l]++;
      t->img_size = blocks[l] * 512; t->img_mounted = 1 << l; pend.step = 1;
    }
  } else {
    t->img_mounted = 0; t->img_size = 0;
    CHECK(!((t->sd_rd | t->sd_wr) >> l & 1), "lane %d: request stays after a new image", l);
    n_pend[l]++; pend = {}; look = 0;
  }
}
static bool aud_on;
static void aud_step();
// the MO drive's unit attention: due after a disk comes, once the drive has
// had a command since the machine's reset; run() takes it unless mo_raw
static bool mo_seen, mo_ua, mo_raw;
static void tick() {
  if (!t->rst_n) mo_seen = mo_ua = false;
  if (aud_on) aud_step();
  if (t->por_n) { if (!in_main) sd_step(); else main_step(); mem_step(); dk_busy_step(); dk_step(); pend_step(); }
  t->clk = 0; t->eval(); now += 5;
  t->clk = 1; t->eval(); now += 5;
  if (watch) watch();
}
static void ticks(int n) { while (n-- > 0) tick(); }

#ifdef REAL_MAIN
static u64 *ddr_area() { return ddr; }
static void main_served_ddr(int, bool wr) { n_how[BYTES]--; n_how[DDR]++; n_filled += wr; }
#include "main_shim.h"
static void main_step() { turns::step(); }
#else
static void main_step() {}
static void main_mount(int, u64) {}
static bool main_service(int, bool, u32, int) { return false; }
static bool main_fails(int l, bool wr, u32 lo, u32 hi) {
  fault_at.l = l; fault_at.wr = wr; fault_at.lo = lo; fault_at.hi = hi; fault_at.left = 1; fault_at.at = fault_at.n = 0;
  return true;
}
static void main_fails_end(int) { CHECK(fault_at.left == 0, "the error was not asked for"); fault_at.l = -1; fault_at.left = 0; }
#endif

// ------------------------------------------------------------ device bus
static int gap = 12;
static u8 access(int dev, int a, bool w, u8 d) {
  t->sel = 1 << dev; t->we = w; t->addr = a; t->wd = d;
  int n = 0;
  do { tick(); if (++n > 50) { FAIL("no answer from device %d", dev); exit(1); } } while (!(t->ack >> dev & 1));
  u8 r = t->rd >> (8 * dev);
  for (int k = 1 + rnd(3); k > 0; k--) { tick(); CHECK(!(t->ack >> dev & 1), "device %d answered twice", dev); }
  t->sel = 0; t->wd = rng();
  ticks(1 + rnd(gap));
  return r;
}
struct Chan {
  int c;
  u8 r(int a) { return access(c, a, false, 0); }
  void w(int a, u8 d) { access(c, a, true, d); }
  u32 dr(int a) { u32 v = 0; for (int i = 0; i < 4; i++) v = v << 8 | access(2 + c, a + i, false, 0); return v; }
  void dw(int a, u32 d) { for (int i = 0; i < 4; i++) access(2 + c, a + i, true, d >> (24 - 8 * i)); }
  bool irq() { return t->irq >> c & 1; }
};

enum Drv { ROM, KERN, POLL };
struct Cmd {
  Drv drv = ROM;
  int id = 0;
  Bytes cdb, out_msg = {0xC0};
  std::vector<u32> pages;       // physical page numbers
  u32 off = 0, count = 0;
  bool dma = true;
  int kill = 0;                 // 1 machine reset, 2 bus reset, 3 ABORT, after a random time
  // results
  int status = -1;
  Bytes msgs, pio;
  u32 resid = 0xffffffff;
  bool out = false, timeout = false, killed = false;
  int bytes = 0;
  std::function<void()> at_irq;  // on the clock that raises the interrupt of a DMA transfer
  std::function<void()> at_status;  // status is on the bus, not yet taken
  long eject = -1;              // clocks in data phases until the disk is ejected
  long swap = -1;               // the same until another image is mounted
  bool swap_pre = false;        // or rather while a request is written to DDR3
  bool swap_post = false;       // or as an ack without a reply ends
  int swap_at = 0;              // or in the clock a write's part is complete (1), or the one before (2)
};
static const u8 OWN = 0x80;

static void dma_setup(Chan &h, Cmd &k, bool in) {
  if (k.drv != POLL) h.dw(0, 4);
  else { h.dw(0, 4); h.dw(0, 0); }
  if (k.drv == KERN)
    for (size_t i = 0; i < k.pages.size(); i++) { h.dw(0x0c, i); h.dw(0x14, k.pages[i]); }
  if (k.drv == KERN) { h.dw(0, 0); h.dw(8, k.count); h.dw(0x10, k.off); h.dw(0x0c, 0); }
  if (k.drv == POLL) {
    h.dw(8, k.count); h.dw(0x10, k.off);
    for (size_t i = 0; i < k.pages.size(); i++) { h.dw(0x0c, i); h.dw(0x14, k.pages[i]); }
    h.dw(0x0c, 0);
  }
  u8 mode = k.drv == KERN ? 0x26 : k.drv == POLL ? 0x0a : 2;
  h.w(3, in ? 1 : 0);
  if (!in) h.w(1, k.drv == ROM ? (h.r(1) & 0x9f) | 1 : 1);
  h.w(2, mode);
  if (k.drv == ROM) {
    h.dw(0, 0); h.dw(8, k.count); h.dw(0x10, k.off); h.dw(0x0c, 0);
    if (in) { h.dw(0, 2); h.dw(0, 3); h.w(7, 0); }
    else    { h.dw(0, 1); h.w(5, 0); }
  } else if (in) { h.dw(0, 2); h.w(7, 0); h.dw(0, 3); }
  else           { h.dw(0, 0); h.w(5, 0); h.dw(0, 1); }
  // what the driver reads back
  if (rnd(4) == 0) {
    u32 s = h.dr(4);
    CHECK((s & 1) && !!(s & 2) == in, "DMAC status %x", s);
  }
}

static int kill_span = 40000;
static bool kill_asked = false;   // reset while a write is asked for and Main has not taken it
static bool kill_burst = false;   // machine reset inside a DDR3 burst
static bool kill_burst_rd;        // a read's, else a write's
static int n_burst_kill, n_pre_swap, n_post_swap, n_at_swap, n_abort_dma;
static void mount(int l, u64 n, bool ro);
static void new_image(int l);

static bool wait_req_low(Chan &h) {
  for (int i = 0; i < 2000; i++) if (!(h.r(4) & 0x20)) return true;
  FAIL("REQ stays up"); return false;
}

static void stop_lane(int l) { stop_l = l; stop_one = ((t->sd_rd | t->sd_wr) >> l & 1) && sd.st == 0; }

static bool select(Chan &h, Cmd &k) {
  stop_l = -1;
  ticks(130);                   // bus free delay
  h.w(0, OWN);
  h.w(2, 1);
  if (!(h.r(1) & 0x40)) { FAIL("no arbitration"); return false; }
  bool kern = k.drv == KERN;    // sets BSY with SEL, the monitor with the data bus
  for (int i = 0; i < (kern ? 6 : 12); i++) CHECK(h.r(1) == 0x40, "command register in arbitration");
  CHECK(h.r(0) == OWN, "bus data in arbitration");
  h.w(4, 0);
  h.w(1, (h.r(1) & 0x9f) | (kern ? 0x0c : 6));
  CHECK(h.r(1) == (kern ? 0x4c : 0x46), "command register with SEL");
  h.w(0, OWN | 1 << k.id);
  h.w(1, (h.r(1) & 0x9f) | (kern ? 3 : 9));
  h.w(2, h.r(2) & 0xfe);
  CHECK(h.r(1) == 0x0f, "command register after arbitration");
  h.w(1, h.r(1) & 0x97);
  for (int i = 0; i < 300; i++) {
    u8 s = h.r(4);
    if (s & 0x40) {
      h.w(3, 5);
      h.w(2, h.r(2) | (kern ? 6 : 2));
      h.w(1, h.r(1) & 0x9a);
      return true;
    }
    CHECK((s & 0xfe) == 0x02, "bus %02x while selecting", s);
  }
  h.w(1, 0); h.w(3, 0); h.w(2, 0); h.w(0, 0);
  k.timeout = true;
  return false;
}

static void pio_out(Chan &h, u8 d) {
  h.w(0, d);
  h.w(1, (h.r(1) & 0x9f) | 1);
}

static int lane_of(int id) { return id == 4 ? 1 : id == 6 ? 3 : 0; }
static void mo_take_ua();
static void run(Chan h, Cmd &k) {
  size_t ci = 0, mi = 0;
  int dma = 0;               // 1 in, 2 out
  if (k.id == 4 && mo_ua && !mo_raw) mo_take_ua();
  if (k.drv != KERN && k.count)
    for (size_t i = 0; i < k.pages.size(); i++) { h.dw(0x0c, i); h.dw(0x14, k.pages[i]); }
  if (!select(h, k)) return;
  if (k.id == 4) mo_seen = true;
  struct UaEnd { Cmd &k; ~UaEnd() { if (k.id == 4 && k.status == 2) mo_ua = false; } } ua_end{k};
  long dead = k.kill && !kill_asked ? 200 + rnd(kill_span) : -1, eject = k.eject;
  int b0 = t->n_bytes;
  for (;;) {
    long n = 0;
    while (k.drv == POLL && dma ? !(h.dr(4) & 8) : !h.irq()) {
      tick();
      if (eject >= 0 && sd.st != 1 && --eject < 0) { stop_lane(lane_of(k.id)); mount(lane_of(k.id), 0, lane_of(k.id) == 3); }
      if (k.swap_pre && k.swap > 0 && sd.st == 0 && dk.left > 0 && !((t->sd_rd | t->sd_wr) >> (lane_of(k.id)) & 1)) { k.swap = 1; n_pre_swap++; }
      if (k.swap_post && k.swap > 0 && mute_end) { k.swap = 1; n_post_swap++; }
      mute_end = false;
      if (k.swap_at && k.swap > 0 && (k.swap_at == 1 ? t->at_commit : t->to_commit)) { k.swap = -1; n_at_swap++; new_image(lane_of(k.id)); }
      if (k.swap >= 0 && sd.st < 2 && --k.swap < 0) new_image(lane_of(k.id));
      if (kill_asked && k.kill && sd.st == 1 && t->sd_wr) { dead = 0; sd.wait = 100000; }
      if (kill_burst && k.kill == 1 && dead > 0 && (kill_burst_rd ? dk.rd.size() > 4 : dk.left > 0 && dk.left < 15)) { dead = 0; n_burst_kill++; }
      if (dead >= 0 && --dead < 0) {
        k.killed = true;
        if (k.kill == 3) {             // ATN, then ABORT when the target asks
          if (dma) n_abort_dma++;
          h.w(1, (h.r(1) & 0x9f) | 2);
          k.out_msg.push_back(0x06);
          continue;
        }
        if (k.kill == 1) {
          t->rst_n = 0; ticks(3 + rnd(20)); t->rst_n = 1; ticks(5);
          for (int c = 0; c < 2; c++) mwait[c] = -1;
        } else {
          h.dw(0, 4); h.w(1, 0x80); ticks(2500);
          CHECK(h.r(4) == 0x80, "bus status in reset");
          h.w(1, 0); h.r(7);
        }
        return;
      }
      if (++n > 8000000) { FAIL("no interrupt, bus %02x status %02x", h.r(4), h.r(5)); exit(1); }
    }
    if (dma && k.at_irq) k.at_irq();
    // interrupt handler
    if (k.drv == ROM) h.r(0);
    u8 bus = h.r(4), st = h.r(5);
    if (dma) {
      k.bytes = t->n_bytes - b0;
      if (k.drv == ROM && dma == 2) h.w(1, h.r(1) & 0x9e);
      k.resid = h.dr(8);
      h.dw(0, k.drv == POLL ? h.dr(0) & ~1u : 4);
      if (k.drv == POLL) h.w(1, 0);
      dma = 0;
    }
    if ((st & 0xf7) == 0x14) {
      h.w(2, 0); h.r(7); h.w(1, 0); h.w(3, 0); h.w(4, 0);
      CHECK(!h.irq(), "interrupt stays"); CHECK((h.r(4) & 0xfe) == 0, "bus not free");
      return;
    }
    if ((st & 0xbd) != 0x10 || (bus & 0xc2) != 0x40) {
      FAIL("unexpected interrupt: bus %02x status %02x", bus, st); exit(1);
    }
    h.w(2, k.drv == KERN ? h.r(2) & ~2 : 0);
    h.r(7);
    b0 = t->n_bytes;
    int ph = h.r(4) >> 2 & 7;
    switch (ph) {
    case 2: {
      h.w(3, 2);
      if (k.drv == KERN) h.w(2, 4);
      size_t last = k.drv == KERN ? k.cdb.size() : ci + 1;
      while (ci < last) {
        // the command waits for an image access, as long as a slow frame's
        for (int i = 0; !(h.r(4) & 0x20); i++) if (i > (pl_slow ? 400000 : 2000)) { FAIL("no REQ for a command byte"); exit(1); }
        pio_out(h, k.cdb.at(ci++));
        h.w(1, (h.r(1) & 0x9f) | 0x10);
        wait_req_low(h);
        if (ci >= last) { h.w(3, 5); h.w(2, h.r(2) | 2); }
        h.w(1, h.r(1) & 0x8e);
      }
      break; }
    case 3:
      if (k.at_status) k.at_status();
      h.w(3, 3);
      k.status = h.r(0);
      h.w(1, (h.r(1) & 0x9f) | 0x10);
      wait_req_low(h);
      h.w(3, 5); h.w(2, k.drv == KERN ? h.r(2) | 6 : 2); h.w(1, h.r(1) & 0x8f);
      break;
    case 7: {
      h.w(1, h.r(1) & 0x9d);
      h.w(3, 5); h.w(2, 4);
      u8 m = h.r(0);
      k.msgs.push_back(m);
      h.w(2, k.drv == KERN ? h.r(2) | 2 : m ? 6 : 4);
      h.w(1, (h.r(1) & 0x9f) | 0x10);
      wait_req_low(h);
      h.w(1, h.r(1) & 0x8f);
      break; }
    case 6: {
      h.w(3, 6); h.w(2, 4);
      while (mi < k.out_msg.size()) {
        for (int i = 0; !(h.r(4) & 0x20); i++) if (i > 2000) { FAIL("no REQ for a message byte"); exit(1); }
        pio_out(h, k.out_msg[mi++]);
        if (mi == k.out_msg.size()) h.w(1, h.r(1) & 0x9d);
        h.w(1, (h.r(1) & 0x9f) | 0x10);
        wait_req_low(h);
        if (mi == k.out_msg.size()) { h.w(3, 5); h.w(2, h.r(2) | 2); }
        h.w(1, h.r(1) & 0x8e);
      }
      break; }
    case 0: case 1:
      if (k.dma) {
        k.out = ph == 0;
        dma = ph ? 1 : 2;
        dma_setup(h, k, ph);
      } else {
        h.w(3, ph);
        if (ph) k.pio.push_back(h.r(0));
        else { pio_out(h, k.pio.empty() ? 0 : k.pio[0]); if (!k.pio.empty()) k.pio.erase(k.pio.begin()); }
        h.w(1, (h.r(1) & 0x9f) | 0x10);
        wait_req_low(h);
        h.w(3, 5); h.w(2, 2); h.w(1, h.r(1) & 0x8e);
      }
      break;
    default: FAIL("phase %d", ph); exit(1);
    }
  }
}

static Chan ch0{0}, ch1{1};
static Drv any_drv() { return Drv(rnd(3)); }

// a command that returns data, received by DMA
static Bytes data_in(int id, Bytes cdb, u32 count, int want_status = 0) {
  Cmd k;
  k.drv = any_drv(); k.id = id; k.cdb = cdb; k.count = count; k.off = rnd(4096);
  u32 np = (k.off + count + 4095) / 4096 + 1;
  for (u32 i = 0; i < np; i++) k.pages.push_back(0x100 + i * 3);
  auto at = [&](u32 i) -> u8 & { u32 o = k.off + i; return mem[k.pages[o >> 12] * 4096 + (o & 4095)]; };
  for (u32 i = 0; i < count; i++) at(i) = 0xee;
  run(ch0, k);
  CHECK(k.status == want_status, "command %02x: status %d, not %d", cdb[0], k.status, want_status);
  CHECK(k.msgs == Bytes{0}, "command %02x: message", cdb[0]);
  Bytes r;
  if (want_status == 0 && k.resid != 0xffffffff) for (u32 i = 0; i < count - k.resid; i++) r.push_back(at(i));
  return r;
}
// info: the block of a medium error, with the valid bit; else no valid bit, no block
static void sense(int id, u8 key, u8 asc, long long info = -1) {
  Bytes s = data_in(id, {3, 0, 0, 0, 18, 0}, 18);
  CHECK(s.size() == 18 && s[2] == key && s[12] == asc, "sense %02x/%02x, not %02x/%02x",
        s.size() > 2 ? s[2] : 0xff, s.size() > 12 ? s[12] : 0xff, key, asc);
  if (s.size() != 18) return;
  u32 got = u32(s[3]) << 24 | s[4] << 16 | s[5] << 8 | s[6];
  CHECK(s[0] == (info < 0 ? 0x70 : 0xf0) && got == (info < 0 ? 0 : u32(info)),
        "sense byte 0 %02x, block %u, not %02x, %lld", s[0], got, info < 0 ? 0x70 : 0xf0, info < 0 ? 0 : info);
}
static void mo_take_ua() {
  bool raw = mo_raw;
  mo_raw = true;
  Cmd q; q.id = 4; q.cdb = {0, 0, 0, 0, 0, 0};
  run(ch0, q);
  CHECK(q.status == 2, "MO: status %d, not unit attention", q.status);
  sense(4, 6, 0x28);
  mo_raw = raw;
}
static int simple(int id, Bytes cdb, Drv d = ROM) {
  Cmd k; k.drv = d; k.id = id; k.cdb = cdb;
  run(ch0, k);
  CHECK(k.msgs == Bytes{0}, "command %02x: message", cdb[0]);
  return k.status;
}

static Bytes rw_cdb(bool w, u32 lba, u32 n) {
  if (lba + n < 0x200000 && n <= 256 && rnd(2))
    return {u8(w ? 0x0a : 8), u8(lba >> 16), u8(lba >> 8), u8(lba), u8(n), 0};
  return {u8(w ? (rnd(4) ? 0x2a : 0x2e) : 0x28), 0, u8(lba >> 24), u8(lba >> 16), u8(lba >> 8), u8(lba), 0,
          u8(n >> 8), u8(n), 0};
}

// one disk transfer; slack: DMA count minus the transfer's length
static u32 near_border();
static void transfer(int id, bool w, u32 lba, u32 n, int slack, int kill = 0, int off = -1) {
  Cmd k;
  k.drv = any_drv(); k.id = id; k.cdb = rw_cdb(w, lba, n); k.kill = kill;
  u32 len = n * 512;
  k.count = len + slack;
  k.off = off >= 0 ? off : rnd(3) ? rnd(4096) : rnd(1024) * 4;
  u32 np = (k.off + k.count + 4095) / 4096;
  std::map<u32, bool> used;
  while (k.pages.size() < np) {
    u32 p = rnd(8) ? rnd(0x7000) : 0x7000 + rnd(0xfff);   // not the last, which is written below
    if (!used[p]) { used[p] = true; k.pages.push_back(p); }
  }
  int l = id == 4;
  auto at = [&](u32 i) -> u8 & { u32 o = k.off + i; return mem[k.pages[o >> 12] * 4096 + (o & 4095)]; };
  std::vector<u8> src(k.count);
  for (u32 p : k.pages) memset(mem + p * 4096, 0x5a, 4096);
  for (u32 i = 0; i < k.count; i++) at(i) = src[i] = w ? rng() : 0xee;
  if (rnd(2) && !w) memset(mem + 0x7fff000, 1, 4096);
  if (!w) k.at_irq = [&] {
    if (k.killed) return;           // an ABORT ends it early
    int bad = 0;
    for (u32 i = 0; i < std::min(len, k.count); i++) bad += at(i) != img_byte(l, lba + i / 512, i % 512);
    CHECK(!bad, "interrupt before the last %d bytes are in memory", bad);
  };
  std::vector<u8> old;
  if (w) {
    for (u32 i = 0; i < len; i++) old.push_back(img_byte(l, lba + i / 512, i % 512));
    // good status: the last byte has left the buffer for the image
    k.at_status = [&] {
      int bad = 0;
      for (u32 i = 0; i < len; i++) bad += img_byte(l, lba + i / 512, i % 512) != (i < std::min(len, k.count) ? src[i] : 0);
      CHECK(!bad && (sd.st == 0 || sd.pl), "write %u+%u: status with %d bytes not in the image", lba, n, bad);
    };
    may.l = l; may.lo = lba; may.hi = lba + n;
  }
  int ops = sd_ops, fr = n_frames, more = disk_busy();       // one left by a reset may still come
  run(ch0, k);
  ops += n_frames - fr;                                      // the player's
  if (k.killed) {
    if (kill == 3) CHECK(k.msgs.empty() || k.msgs == Bytes{0}, "ABORT %u+%u: %zu messages in, the first %02x", lba, n,
                         k.msgs.size(), k.msgs.empty() ? 0 : k.msgs[0]);
    // half of the time the next command does not wait for the access that the reset left
    if (kill_asked || rnd(2)) transfer(rnd(2) ? 4 : 0, false, 400000 + rnd(1000), near_border(), 0);
    // an access that had begun is finished; every block is the old or the new one, the new ones first
    for (int i = 0; disk_busy(); i++) { tick(); if (i > 8000000) { FAIL("image access stays after a reset"); exit(1); } }
    may.l = -1;
    bool gone = false;
    for (u32 b = 0; w && b < n; b++) {
      int no = 0, nn = 0;
      for (u32 i = b * 512; i < b * 512 + 512; i++) {
        u8 v = img_byte(l, lba + b, i % 512);
        no += v != old[i]; nn += v != src[i];
      }
      CHECK(!no || !nn, "reset during write %u+%u: block %u is mixed", lba, n, b);
      if (nn) gone = true; else if (no) CHECK(!gone, "reset during write %u+%u: block %u without those before", lba, n, b);
    }
    return;
  }
  if (w) may.l = -1;
  int acc = (n + chunk - 1) / chunk;
  CHECK(sd_ops - ops == acc || (more && sd_ops - ops == acc + 1), "%u blocks in %d accesses", n, sd_ops - ops);
  CHECK(k.status == 0, "%s %u+%u: status %d", w ? "write" : "read", lba, n, k.status);
  CHECK(k.msgs == Bytes{0}, "no command complete");
  CHECK(k.bytes == int(len), "%d bytes on the bus, not %u", k.bytes, len);   // less the first, plus the status
  u32 moved = std::min(len, k.count);
  u32 want = k.count > len ? k.count - len - (w ? 1 : 0) : 0;
  CHECK(k.resid == want, "%s %u+%u slack %d: residual %u, not %u", w ? "write" : "read", lba, n, slack, k.resid, want);
  int bad = 0;
  if (w) {
    for (u32 i = 0; i < len; i++) bad += img_byte(l, lba + i / 512, i % 512) != (i < moved ? src[i] : 0);
  } else {
    for (u32 i = 0; i < k.count; i++) bad += at(i) != (i < moved ? img_byte(l, lba + i / 512, i % 512) : 0xee);
    for (u32 i = 0; i < k.off; i++) bad += mem[k.pages[0] * 4096 + i] != 0x5a;
    for (u32 i = k.off + k.count; i < k.pages.size() * 4096; i++) bad += mem[k.pages[i >> 12] * 4096 + (i & 4095)] != 0x5a;
  }
  CHECK(!bad, "%s disk %d %u+%u offset %x slack %d driver %d: %d wrong bytes", w ? "write" : "read", id, lba, n, k.off, slack,
        k.drv, bad);
}

static void mount(int l, u64 n, bool ro) {
  while (in_main) tick();          // Main mounts between two requests
  if (l == 1) mo_ua = mo_seen && n;
  blocks[l] = n;
  t->img_size = n * 512; t->img_readonly = ro; t->img_mounted = 1 << l;
  // until Main's I/O enable drops; Main serves no request meanwhile
  u32 hi = 1 + rnd(150);
  if (look < long(hi)) look = hi;
  while (hi--) tick();
  t->img_mounted = 0; t->img_size = 0; t->img_readonly = 0;
  ticks(3);
  if (real_main && l < 2) main_mount(l, n);
}

// Main serves a request that is up from the old image, then switches
static void new_image(int l) {
  if (real_main) {
    stop_lane(l); mount(l, blocks[l], false);
    if (sd.st == 1 && sd.l == l && !((t->sd_rd | t->sd_wr) >> l & 1)) { sd.st = 0; sd_ops++; }
#ifdef REAL_MAIN
    std::lock_guard<std::recursive_mutex> g(main_io::mx);
#endif
    img[l].clear(); gen[l]++;
    return;
  }
  while (sd.st == 1) tick();       // Main serves the request it has taken, then mounts
  if (sd.st && sd.l == l) defer = l; else { img[l].clear(); gen[l]++; }
  stop_lane(l); mount(l, blocks[l], false);
}

static void power() {
  t = new Vtb_scsi;
  t->sel = 0; t->guard = 0; t->img_mounted = 0; t->sd_ack = 0; t->sd_buff_wr = 0; t->dk_busy = 1; t->dk_dout_ready = 0;
  sd = Sd(); dk = {}; land.clear(); last_rq = 0;
  t->por_n = 0; t->rst_n = 0; ticks(5);
  t->por_n = 1; ticks(5);
  mount(0, HD, false); mount(1, MO, false); mount(2, FD, false);
  t->rst_n = 1; ticks(20);
}

static void scsi_tests() {
  for (Chan h : {ch0, ch1}) {
    h.w(1, 0x80); ticks(100);
    CHECK(h.r(4) == 0x80, "reset alone on the bus");
    CHECK(h.irq() && (h.r(5) & 0x10), "reset interrupt");
    h.w(1, 0); ticks(300);
    h.r(7);
    CHECK(h.r(5) == 0x08 && !h.irq(), "interrupt not cleared");
    CHECK(h.r(4) == 0, "bus not free");
    h.dw(0x10, 0xfabc); h.dw(8, 0x12345);
    CHECK(h.dr(0x10) == 0xabc && h.dr(8) == 0x12345, "DMAC registers");
    h.dw(0x0c, 5); h.dw(0x14, 0x7fff); h.dw(0x0c, 128); h.dw(0x14, 0x1234);
    h.dw(0x0c, 5); CHECK(h.dr(0x14) == 0x7fff, "map 5");
    h.dw(0x0c, 128); CHECK(h.dr(0x14) == 0x1234, "map 128");
    h.dw(0, 4); CHECK(h.dr(0x10) == 0 && h.dr(8) == 0 && h.dr(0) == 0, "DMAC reset");
    h.dw(0x0c, 128); CHECK(h.dr(0x14) == 0x1234, "map lost");
    h.dw(0x0c, 0);
  }
  // nobody there
  for (int c = 0; c < 2; c++) for (int id = 0; id < 7; id++) if (c || (id != 0 && id != 4)) {
    Cmd k; k.id = id; k.cdb = {0, 0, 0, 0, 0, 0};
    run(c ? ch1 : ch0, k);
    CHECK(k.timeout, "ID %d on channel %d answered", id, c);
  }
  for (int id : {0, 4}) for (int d = 0; d < 3; d++) CHECK(simple(id, {0, 0, 0, 0, 0, 0}, Drv(d)) == 0, "not ready");

  for (int id : {0, 4}) {
    Bytes q = data_in(id, {0x12, 0, 0, 0, 36, 0}, 36);
    std::string s(q.begin() + 8, q.end());
    CHECK(q[0] == 0 && q[4] == 52 && s == (id ? "SONY    SMO-C501        1.00" : "SEAGATE ST41520N        1.00"), "INQUIRY %s", s.c_str());
    CHECK(data_in(id, {0x12, 0, 0, 0, 255, 0}, 255).size() == 56, "INQUIRY length");
    CHECK(data_in(id, {0x12, 0, 0, 0, 5, 0}, 36).size() == 5, "INQUIRY short");
    Bytes c = data_in(id, {0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 8);
    u32 last = c[0] << 24 | c[1] << 16 | c[2] << 8 | c[3];
    CHECK(last == blocks[id == 4] - 1 && c[6] == 2 && !c[4] && !c[5] && !c[7], "capacity %u", last);
    Bytes m = data_in(id, {0x1a, 0, 0x3f, 0, 255, 0}, 255);
    CHECK(m.size() == 104 && m[0] == 103 && m[3] == 8, "MODE SENSE %zu bytes", m.size());
    u32 nb = m[5] << 16 | m[6] << 8 | m[7];
    CHECK(nb == (blocks[id == 4] & 0xffffff), "mode blocks %u", nb);
    size_t p = 12; std::string order;
    while (p < m.size()) { order += "0123456789"[m[p] & 63]; p += 2 + m[p + 1]; }
    CHECK(order == "843210" && p == 104, "mode pages %s", order.c_str());
    Bytes g = data_in(id, {0x1a, 0, 4, 0, 255, 0}, 255), f = data_in(id, {0x1a, 0, 3, 0, 255, 0}, 255);
    u32 cyl = g[14] << 16 | g[15] << 8 | g[16], hd = g[17], spt = f[22] << 8 | f[23];
    CHECK(g.size() == 36 && cyl * hd * spt <= blocks[id == 4] && cyl * hd * spt > blocks[id == 4] * 99 / 100,
          "geometry %u/%u/%u", cyl, hd, spt);
    if (id == 0 && blocks[0] == HD) CHECK(cyl == 2099 && hd == 17 && spt == 76, "geometry of the big disk");
    data_in(id, {0x1a, 0, 5, 0, 255, 0}, 0, 2); sense(id, 5, 0x24);
    data_in(id, {0xe7, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 0, 2); sense(id, 5, 0x20); sense(id, 0, 0);
    u32 e = blocks[id == 4];
    CHECK(simple(id, {0x28, 0, u8(e >> 24), u8(e >> 16), u8(e >> 8), u8(e), 0, 0, 1, 0}) == 2, "read past the end");
    sense(id, 5, 0x21);
    e -= 3;
    CHECK(simple(id, {0x2a, 0, u8(e >> 24), u8(e >> 16), u8(e >> 8), u8(e), 0, 0, 4, 0}) == 2, "write past the end");
    sense(id, 5, 0x21);
    CHECK(simple(id, {0x2b, 0, u8(e >> 24), u8(e >> 16), u8(e >> 8), u8(e), 0, 0, 0, 0}) == 0, "seek");
    CHECK(simple(id, {0x2f, 0, 0, 0, 0, 0, 0, 1, 0, 0}) == 0, "verify");
    CHECK(simple(id, {0x1b, 0, 0, 0, 1, 0}, KERN) == 0, "start");
    CHECK(simple(id, {0x04, 0, 0, 0, 0, 0}, KERN) == 0, "format without a list");
    transfer(id, false, e, 3, 0);
    Bytes dl = data_in(id, {0x37, 0, 0x1c, 0, 0, 0, 0, 1, 0, 0}, 256);
    CHECK((dl == Bytes{0, 0x1c, 0, 0}), "defect list");
    for (int n : {0, 8, 100}) {
      Cmd k; k.id = id; k.drv = any_drv(); k.cdb = {u8(n == 8 ? 7 : 4), 0x18, 0, 0, 0, 0}; k.dma = false;
      k.pio = {0, 0, 0, u8(n)}; k.pio.resize(4 + n, 0x77);
      run(ch0, k);
      CHECK(k.status == 0 && k.pio.empty(), "list of %d: status %d, %zu left", n, k.status, k.pio.size());
    }
    Cmd k; k.id = id; k.cdb = {0x15, 0x10, 0, 0, 12, 0}; k.count = 12; k.pages = {7};
    run(ch0, k); CHECK(k.status == 0 && k.out, "MODE SELECT");
  }
  // another logical unit
  {
    Cmd k; k.cdb = {0, 0, 0, 0, 0, 0}; k.out_msg = {0xC1};
    run(ch0, k); CHECK(k.status == 2, "LUN 1 ready"); sense(0, 5, 0x25);
    k = Cmd(); k.cdb = {0x12, 0x20, 0, 0, 1, 0}; k.out_msg = {0x08}; k.dma = false;
    run(ch0, k); CHECK(k.status == 0 && k.pio == Bytes{0x7f}, "LUN 1 INQUIRY");
  }
  // messages
  {
    Cmd k; k.cdb = {0, 0, 0, 0, 0, 0}; k.out_msg = {0x80, 1, 3, 1, 0x32, 8};
    run(ch0, k); CHECK(k.status == 0 && (k.msgs == Bytes{7, 0}), "synchronous request");
    for (u8 m : {0x06, 0x0c}) {
      k = Cmd(); k.cdb = {0, 0, 0, 0, 0, 0}; k.out_msg = {0x80, m}; k.drv = KERN;
      // these end with the bus free, seen because BSY is monitored
      if (!select(ch0, k)) FAIL("no selection");
      while (!ch0.irq()) tick();
      ch0.w(2, 0); ch0.r(7); ch0.w(3, 6); ch0.w(2, 4);
      for (size_t i = 0; i < 2; i++) {
        while (!(ch0.r(4) & 0x20)) ;
        pio_out(ch0, k.out_msg[i]);
        if (i == 1) ch0.w(1, ch0.r(1) & 0x9d);
        ch0.w(1, (ch0.r(1) & 0x9f) | 0x10); wait_req_low(ch0); ch0.w(1, ch0.r(1) & 0x8e);
      }
      ticks(200);
      CHECK(ch0.irq() && (ch0.r(5) & 0xf7) == 0x14, "message %02x: bus not free", m);
      ch0.w(2, 0); ch0.r(7); ch0.w(3, 0); ch0.w(1, 0);
      CHECK(!ch0.irq(), "message %02x: interrupt stays", m);
    }
  }
}

// The busy error: BSYI set and BSY false for 400 ns, 40 clocks. Channel 1 has
// no target, so BSY there is the chip's own.
static bool busy_err(Chan &h) { return h.irq() && (h.r(5) & 0xf7) == 0x14; }
static void quiet_for(Chan &h, int n, const char *what) {
  for (int i = 0; i < n; i++) { tick(); if (h.irq()) { FAIL("busy error: interrupt %s", what); return; } }
}
static void busy_ack(Chan &h) {          // the I/O processor's handler
  h.w(2, 0); h.r(7); h.w(1, 0); h.w(3, 0); h.w(4, 0);
  CHECK(!h.irq() && (h.r(5) & 0x14) == 0, "busy error: stays after the handler");
  quiet_for(h, 400, "again without BSYI");
}
static void busy_error_tests(int n) {
  Chan h = ch1;
  h.w(1, 0); h.w(2, 0); h.w(3, 0); h.r(7);
  for (int i = 0; i < n; i++) {
    gap = i % 3 ? 12 : 1;
    ticks(200 + rnd(300));
    // set on a bus that has long been free
    h.w(2, 4);
    CHECK(busy_err(h), "busy error: BSYI on a free bus");
    ticks(rnd(100));
    h.r(7);                              // the cause is still there
    ticks(2);
    CHECK(busy_err(h), "busy error: not a level");
    h.w(1, 0x1f);
    CHECK((h.r(1) & 0x1f) == 0 && h.r(4) == 0, "busy error: command register not held clear");
    busy_ack(h);
    // a selection that nobody answered, given up as NEWS-OS 5's monitor does
    h.w(0, 0x82); h.w(3, 5); h.w(1, 5);
    quiet_for(h, 300 + rnd(2000), "in a selection without BSYI");
    CHECK(h.r(4) & 2, "busy error: SEL lost without BSYI");
    h.w(1, 0); h.w(3, 0); h.w(2, 4); h.w(0, 0);
    ticks(50);
    CHECK(busy_err(h), "busy error: none after a selection timed out");
    busy_ack(h);
    // set while BSY is up, then BSY goes: 400 ns later, not sooner
    h.w(1, 8); h.w(2, 6); h.w(3, 2);
    quiet_for(h, 200, "while BSY is up");
    CHECK(h.r(2) == 6, "busy error: mode lost while BSY is up");
    t->sel = 1 << h.c; t->we = 1; t->addr = 1; t->wd = 0x10;   // BSY off, ACK on
    tick(); t->sel = 0;
    int late = 0;
    while (!h.irq() && late < 100) { tick(); late++; }
    CHECK(late >= 40 && late <= 43, "busy error: %d clocks after BSY", late);
    CHECK(busy_err(h) && h.r(2) == 4 && h.r(1) == 0, "busy error: mode or command register not cleared");
    busy_ack(h);
    // BSY away for less than 400 ns
    h.w(1, 8); h.w(2, 4);
    gap = 1; h.w(1, 0); h.w(1, 8);
    quiet_for(h, 200, "after a short gap in BSY");
    // BSYI cleared before 400 ns are over, and set again
    h.w(1, 0); h.w(2, 0);
    quiet_for(h, 300, "with BSYI cleared in time");
    CHECK((h.r(5) & 0xf7) == 0, "busy error: latched without BSYI");
    h.w(2, 4);
    CHECK(busy_err(h), "busy error: none when BSYI is set again");
    busy_ack(h);
    // the other mode bits on a free bus
    h.w(2, 0x3a); quiet_for(h, 300, "from another mode bit"); h.w(2, 0);
    h.w(2, 6); CHECK(busy_err(h) && h.r(2) == 4, "busy error: DMA mode on a free bus"); busy_ack(h);
    // arbitration with BSYI: the free bus is an error, our own BSY ends it
    h.w(0, OWN); h.w(2, 5);
    CHECK(h.irq(), "busy error: none at arbitration");
    ticks(150);
    CHECK((h.r(1) & 0x40) && h.r(0) == OWN && (h.r(4) & 0x40), "busy error: stops arbitration");
    h.r(7); quiet_for(h, 200, "while our own BSY is up");
    h.w(1, 0x0d); h.w(2, 4);
    quiet_for(h, 200, "while BSY is up after arbitration");
    CHECK(h.r(1) == 0x0d && (h.r(4) & 0x42) == 0x42, "busy error: SEL or BSY lost");
    h.w(1, 5);                           // selection: SEL does not stand for BSY
    ticks(50);
    CHECK(busy_err(h) && h.r(1) == 0 && h.r(4) == 0, "busy error: none in a selection with BSYI");
    busy_ack(h);
    // own bus reset clears BSYI; its interrupt is not a busy error
    h.w(2, 4); CHECK(busy_err(h), "busy error: none before the reset");
    h.w(1, 0x80);
    CHECK(h.r(2) == 0 && h.irq(), "busy error: mode after a bus reset");
    h.r(7); quiet_for(h, 300, "in a bus reset");
    h.w(1, 0); quiet_for(h, 300, "after a bus reset");
    CHECK((h.r(5) & 0xf7) == 0, "busy error: after a bus reset");
  }
  gap = 12;
}

static void disk_transfers(int n) {
  for (int i = 0; i < n; i++) {
    int id = rnd(3) ? 0 : 4;
    u32 len = rnd(3) ? 1 + rnd(10) : 1 + rnd(48);
    u32 hot = rnd(2) ? rnd(64) : rnd(blocks[id == 4] - len);
    if (rnd(20) == 0) hot = blocks[id == 4] - len;
    int slack = rnd(2) ? 0 : rnd(2) ? 1 + int(rnd(6000)) : -int(1 + rnd(len * 512 > 600 ? 600 : 500));
    mem_slow = rnd(3) ? 12 : 80; sd_slow = rnd(3) ? 400 : 4000; gap = rnd(3) ? 12 : 60;
    transfer(id, rnd(2), hot, len, slack);
  }
  mem_slow = 12; sd_slow = 400; gap = 12;
}

static void reset_tests(int n) {
  for (int i = 0; i < n; i++) {
    sd_slow = i % 2 ? 60000 : 400;
    transfer(rnd(2) ? 4 : 0, rnd(2), 5000 + 100 * i, 1 + rnd(30), 0, 1 + rnd(2));
    transfer(rnd(2) ? 4 : 0, rnd(2), 100 + rnd(50), 1 + rnd(20), 0);
  }
  sd_slow = 400;
}
// ABORT at any point of a transfer, with an image access under way or not
static void abort_tests(int n) {
  int a0 = n_abort_dma;
  for (int i = 0; i < n; i++) {
    sd_slow = i % 3 ? 400 : 60000; kill_span = i % 2 ? 40000 : 400000;
    transfer(rnd(2) ? 4 : 0, rnd(2), 7000 + 100 * i, 1 + rnd(60), 0, 3);
    transfer(rnd(2) ? 4 : 0, rnd(2), 7000 + rnd(600), near_border(), 0);
  }
  sd_slow = 400; kill_span = 40000;
  CHECK(n_abort_dma - a0 >= n / 4, "%d of %d ABORTs in a data phase", n_abort_dma - a0, n);
}

// lengths about the size of the buffer, the end of the disk, both disks in turn, a slow Main
static u32 near_border() {
  u32 c = rnd(4), b = 32 * (1 + rnd(4));
  return c == 0 ? b : c == 1 ? b - 1 - rnd(3) : c == 2 ? b + 1 + rnd(3) : 1 + rnd(130);
}
static void border_tests(int n) {
  for (int i = 0; i < n; i++) {
    int id = rnd(4) ? (i & 1 ? 4 : 0) : (rnd(2) ? 4 : 0);
    u32 end = blocks[id == 4], len = near_border();
    sd_slow = rnd(3) ? 400 : 200000; sd_stall = rnd(2) ? 0 : 20000; mem_slow = rnd(3) ? 12 : 80;
    u32 lba = rnd(4) == 0 ? end - len : rnd(3) ? 3000 + rnd(200) : rnd(end - len);
    transfer(id, true, lba, len, 0);
    // the same blocks, or some of them and what lies about them
    if (rnd(2)) transfer(id, false, lba, len, 0);
    else { u32 a = lba - rnd(std::min(lba, 40u)), l = near_border(); transfer(id, false, std::min(a, end - l), l, 0); }
    // one block or more too far: refused as a whole
    if (rnd(3) == 0) {
      u32 over = 1 + rnd(rnd(2) ? 1 : len), at = end - len + over;
      int ops = sd_ops;
      CHECK(simple(id, {u8(rnd(2) ? 0x28 : 0x2a), 0, u8(at >> 24), u8(at >> 16), u8(at >> 8), u8(at), 0, 0, u8(len), 0}, any_drv()) == 2,
            "%u+%u, past the end", at, len);
      sense(id, 5, 0x21);
      CHECK(sd_ops == ops, "image access for a request past the end");
    }
  }
  sd_slow = 400; sd_stall = 0; mem_slow = 12;
}
// Another image while a command reads or writes: it ends with CHECK
// CONDITION or good status; what it moved is the old image's, the new one has
// none of its writes.
static void swap_tests(int n) {
  for (int i = 0; i < n; i++) {
    int l = rnd(2); u32 len = 20 + rnd(60); bool w = i & 1;
    sd_slow = i % 3 ? 400 : 60000;
    new_image(l);
    Cmd k; k.drv = any_drv(); k.id = l ? 4 : 0; k.cdb = rw_cdb(w, 30000, len); k.count = len * 512; k.swap = rnd(len * 4000); k.swap_pre = i % 3 == 2;
    int keep[4]; memcpy(keep, how_pct, sizeof keep);
    if (w && i % 6 >= 3) { k.swap_pre = false; k.swap = 1L << 40; k.swap_at = i % 6 == 3 ? 1 : 2; if (k.drv == POLL) k.drv = KERN; }   // looks at every clock
    else if (how_pct[DDR] && !real_main && i % 4 == 3) { k.swap_pre = false; k.swap_post = true; k.swap = 1L << 40; memset(how_pct, 0, sizeof how_pct); how_pct[MUTE] = 100; }
    for (u32 p = 0; p <= len / 8; p++) k.pages.push_back(0x100 + p);
    for (u32 j = 0; j < len * 512; j++) mem[0x100000 + j] = w ? rng() : 0xee;
    int g = gen[l];
    run(ch0, k);
    memcpy(how_pct, keep, sizeof keep);
    CHECK((k.status == 0 || k.status == 2) && k.msgs == Bytes{0}, "new image during a command: status %d", k.status);
    if (k.swap >= 0) { CHECK(k.status == 0, "status %d without a new image", k.status); new_image(l); }
    for (int t = 0; defer >= 0 && t < 1000000; t++) tick();
    if (!w) {
      u32 got = k.status == 0 ? len * 512 : k.resid == 0xffffffff ? 0 : k.count - k.resid, bad = 0;   // no data phase: no resid
      int keep = gen[l]; gen[l] = g;
      for (u32 j = 0; j < got; j++) bad += mem[0x100000 + j] != pat(l, 30000 + j / 512, j % 512);
      gen[l] = keep;
      CHECK(!bad, "new image during a read: %u of %u bytes not the old image's", bad, got);
    } else for (u32 b = 0; b < len; b++) CHECK(!img[l].count(30000 + b), "new image during a write: block %u written to it", b);
    if (k.status == 2) { sense(k.id, 6, 0x28); n_stopped++; }
    transfer(k.id, false, 29990, 70, 0); transfer(k.id, true, 30000, near_border(), 0);
  }
  sd_slow = 400;
}
// the same blocks again, answered with the reply to the request before: it
// differs from this one only in its sequence number
static void repeat_tests(int n) {
  int keep[4]; memcpy(keep, how_pct, sizeof keep);
  for (int i = 0; i < n; i++) {
    int id = rnd(2) ? 4 : 0; u32 lba = 40000 + rnd(100), len = 1 + rnd(8);
    memset(how_pct, 0, sizeof how_pct); how_pct[DDR] = 100;
    transfer(id, false, lba, len, 0);
    how_pct[DDR] = 0; how_pct[OLD] = 100;
    int old = n_how[OLD];
    transfer(id, false, lba, len, 0);
    CHECK(n_how[OLD] == old + 1, "no old reply given");
  }
  memcpy(how_pct, keep, sizeof keep);
}
static void long_reset_tests(int n) {
  for (int i = 0; i < n; i++) {
    sd_slow = i % 3 ? 400 : 200000; sd_stall = i % 4 ? 0 : 20000; kill_span = 100000 << rnd(5);
    transfer(rnd(2) ? 4 : 0, rnd(4), 9000 + 50 * i, 1 + rnd(130), 0, 1 + rnd(2));
    transfer(rnd(2) ? 4 : 0, rnd(2), 9000 + rnd(600), near_border(), 0);
  }
  sd_slow = 400; sd_stall = 0; kill_span = 40000;
}
// the next command comes while a write from before the reset still waits for Main
static void asked_reset_tests(int n) {
  for (int i = 0; i < n; i++) {
    kill_asked = true;
    transfer(i & 2 ? 4 : 0, true, 9000 + 50 * i, 65 + rnd(60), 0, 1 + (i & 1));
    kill_asked = false;
    transfer(rnd(2) ? 4 : 0, rnd(2), 9000 + rnd(600), near_border(), 0);
  }
}
// a machine reset inside a burst: the burst and the request run to their end
static void burst_reset_tests(int n) {
  int k0 = n_burst_kill, pct = dk_pct, lat = dk_lat; long span = kill_span; kill_span = 4000000; kill_burst = true;
  for (int i = 0; i < n; i++) {
    kill_burst_rd = i & 2;
    dk_pct = i & 1 ? 90 : pct; dk_lat = i & 1 ? 2000 : lat;    // the request still read back when the next command comes
    transfer(rnd(2) ? 4 : 0, kill_burst_rd ? false : rnd(2), 9000 + 50 * i, 1 + rnd(40), 0, 1);
    transfer(rnd(2) ? 4 : 0, rnd(2), 9000 + rnd(600), near_border(), 0);
  }
  kill_burst = false; kill_span = span; dk_pct = pct; dk_lat = lat;
  CHECK(n_burst_kill - k0 > n / 2, "%d resets inside a burst", n_burst_kill - k0);
}
// ejected in the middle: the command runs to its end, then nobody answers
static void eject_tests(int n) {
  for (int i = 0; i < n; i++) {
    int id = rnd(2) ? 4 : 0, l = id == 4; u32 len = 20 + rnd(110);
    Cmd k; k.drv = any_drv(); k.id = id; k.cdb = rw_cdb(i & 1, 20000, len); k.count = len * 512; k.eject = rnd(len * 4000);
    for (u32 p = 0; p <= len / 8; p++) k.pages.push_back(0x100 + p);
    may.l = l; may.lo = 20000; may.hi = 20000 + len;
    run(ch0, k);
    may.l = -1;
    CHECK((k.status == 0 || k.status == 2) && k.msgs == Bytes{0}, "ejected during a command: status %d", k.status);
    for (int t = 0; disk_busy() && t < 1000000; t++) tick();
    if (blocks[l]) { CHECK(k.status == 0, "status %d with the disk in", k.status); mount(l, 0, false); }
    Cmd q; q.id = id; q.cdb = {0, 0, 0, 0, 0, 0}; run(ch0, q);
    if (l) { CHECK(q.status == 2, "ejected MO: status %d", q.status); sense(4, 2, 0x0a); }
    else CHECK(q.timeout, "ejected disk answers");
    transfer(4 - id, true, 20000, near_border(), 0);
    mount(l, l ? MO : HD, false);
    transfer(id, false, 19990, 150, 0); transfer(id, true, 20000, near_border(), 0);
  }
}

// The guard: the hard disk changed or ejected after a data command since the
// machine's reset holds it until the next reset, the guard off or not;
// held, it answers NOT READY but to INQUIRY and REQUEST SENSE, and asks
// nothing of either image. A probe, the MO and an unused disk never hold it.
static int n_held, n_held_swap;
static void machine_reset() {
  for (int i = 0; disk_busy(); i++) { tick(); if (i > 8000000) { FAIL("image access stays"); exit(1); } }
  t->rst_n = 0; ticks(3 + rnd(20)); t->rst_n = 1; ticks(5);
}
static void held_answers() {
  int ops = sd_ops;
  CHECK(t->held, "not held");
  CHECK(simple(0, {0, 0, 0, 0, 0, 0}, any_drv()) == 2, "held: TEST UNIT READY");
  sense(0, 2, 0x3a);
  CHECK(simple(0, rw_cdb(false, 7, 1), any_drv()) == 2, "held: read"); sense(0, 2, 0x3a);
  CHECK(simple(0, rw_cdb(true, 7, 1), any_drv()) == 2, "held: write"); sense(0, 2, 0x3a);
  CHECK(simple(0, {0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, any_drv()) == 2, "held: READ CAPACITY"); sense(0, 2, 0x3a);
  Bytes q = data_in(0, {0x12, 0, 0, 0, 56, 0}, 56);
  CHECK(q.size() == 56 && q[0] == 0, "held: INQUIRY");
  CHECK(sd_ops == ops && !img[0].count(7), "held: image access");
  transfer(4, true, 600 + rnd(100), 1 + rnd(20), 0);       // the MO goes on
  CHECK(t->held, "MO: no longer held");
}
// what the monitor asks of a disk it looks at, none of it data
static void probe() {
  CHECK(simple(0, {0, 0, 0, 0, 0, 0}, any_drv()) == 0, "probe: TEST UNIT READY");
  CHECK(data_in(0, {0x12, 0, 0, 0, 56, 0}, 56).size() == 56, "probe: INQUIRY");
  CHECK(data_in(0, {0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 8).size() == 8, "probe: READ CAPACITY");
  CHECK(data_in(0, {0x1a, 0, 0x3f, 0, 255, 0}, 255).size() == 104, "probe: MODE SENSE");
  CHECK(simple(0, {0x1b, 0, 0, 0, 1, 0}, any_drv()) == 0, "probe: START");
  CHECK(simple(0, {0x0b, 0, 0, 9, 0, 0}, any_drv()) == 0, "probe: SEEK");
  sense(0, 0, 0);
}
static void guard_tests(int n) {
  t->guard = 1;
  for (int i = 0; i < n; i++) {
    machine_reset();
    CHECK(!t->held, "held after a reset");
    probe();
    new_image(0);                                           // after a probe
    CHECK(!t->held, "held after a probe");
    if (i & 1) {
      mount(0, 0, false); CHECK(!t->held, "held by an eject before any data");
      mount(0, HD, false); CHECK(!t->held, "held by a disk in an empty slot");
    }
    transfer(4, rnd(2), 500 + rnd(100), 1 + rnd(20), 0); new_image(1);
    CHECK(!t->held, "held by the MO");
    if (i % 3 == 2) {
      // used, then ejected: held, and selected
      transfer(0, rnd(2), 300 + rnd(100), 1 + rnd(20), 0);
      CHECK(!t->held, "held without a new image");
      mount(0, 0, false);
      held_answers();
      mount(0, HD, false);
    } else {
      // a new image while a write goes on
      u32 len = 20 + rnd(60);
      Cmd k; k.drv = any_drv(); k.id = 0; k.cdb = rw_cdb(true, 30000, len); k.count = len * 512; k.swap = rnd(len * 4000);
      for (u32 p = 0; p <= len / 8; p++) k.pages.push_back(0x100 + p);
      for (u32 j = 0; j < len * 512; j++) mem[0x100000 + j] = rng();
      run(ch0, k);
      CHECK((k.status == 0 || k.status == 2) && k.msgs == Bytes{0}, "guard, new image during a write: status %d", k.status);
      if (k.swap >= 0) new_image(0); else n_held_swap++;
      for (int t = 0; defer >= 0 && t < 1000000; t++) tick();
      for (int t = 0; disk_busy() && t < 1000000; t++) tick();
      if (k.status == 2) sense(0, 6, 0x28);
      held_answers();
      for (u32 b = 0; b < len; b++) CHECK(!img[0].count(30000 + b), "guard: block %u written to the new image", b);
    }
    n_held++;
    if (i % 4 == 1) {
      // the guard off: still held until the reset; off, a later new image holds nothing
      t->guard = 0; ticks(20); held_answers(); new_image(0); CHECK(t->held, "let go by a new image with the guard off");
      machine_reset(); CHECK(!t->held, "held after the reset");
      transfer(0, rnd(2), 300 + rnd(100), 1 + rnd(20), 0);
      new_image(0); tick(); CHECK(!t->held, "held by a new image with the guard off");
      transfer(0, rnd(2), 300 + rnd(100), 1 + rnd(20), 0);
      t->guard = 1; tick(); CHECK(!t->held, "held as the guard comes on");
    } else {
      machine_reset(); CHECK(!t->held, "held after the reset");
      transfer(0, true, 30000, near_border(), 0); transfer(0, false, 29990, 70, 0);
    }
  }
  CHECK(n_held_swap > 0, "no new image inside a write");
}

// The MO as a removable disk: after a new disk the next command but INQUIRY
// and REQUEST SENSE ends with UNIT ATTENTION, once, and touches nothing;
// empty, NOT READY (no disk) until a disk comes; a machine reset with no disk
// leaves no drive, and a disk then brings no unit attention.
static int n_mo_ua, n_mo_gone;
static void mo_cmd_ua(u8 key, u8 asc) {
  u32 lba = 32000 + rnd(500), len = 1 + rnd(16);
  int ops = sd_ops, k = rnd(5);
  auto before = img[1];
  if (rnd(2)) { Bytes q = data_in(4, {0x12, 0, 0, 0, 56, 0}, 56); CHECK(q.size() == 56 && q[0] == 0, "MO: INQUIRY"); }
  if (k == 0) CHECK(simple(4, {0, 0, 0, 0, 0, 0}, any_drv()) == 2, "MO: TEST UNIT READY");
  if (k == 1) CHECK(simple(4, rw_cdb(false, lba, len), any_drv()) == 2, "MO: read");
  if (k == 2) CHECK(simple(4, rw_cdb(true, lba, len), any_drv()) == 2, "MO: write");
  if (k == 3) CHECK(simple(4, {0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, any_drv()) == 2, "MO: READ CAPACITY");
  if (k == 4) CHECK(data_in(4, {0x1a, 0, 0x3f, 0, 255, 0}, 255, 2).empty(), "MO: MODE SENSE");
  sense(4, key, asc);
  CHECK(sd_ops == ops, "MO: image access with %02x/%02x", key, asc);
  CHECK(img[1] == before, "MO: image written with %02x/%02x", key, asc);
}
static void mo_ua_tests(int n) {
  for (int i = 0; i < n; i++) {
    transfer(4, true, 32000 + rnd(500), 1 + rnd(40), 0); transfer(4, false, 31990, 60, 0);
    mo_raw = true;
    new_image(1);
    mo_cmd_ua(6, 0x28);
    CHECK(simple(4, {0, 0, 0, 0, 0, 0}, any_drv()) == 0, "MO: unit attention twice");
    n_mo_ua++;
    transfer(4, false, 31990, 60, 0); transfer(4, true, 32000 + rnd(500), 1 + rnd(40), 0);
    mount(1, 0, false);
    for (int j = 0; j < 2; j++) mo_cmd_ua(2, 0x0a);
    if (i % 3 == 2) {
      machine_reset();
      Cmd q; q.id = 4; q.cdb = {0, 0, 0, 0, 0, 0}; run(ch0, q); CHECK(q.timeout, "MO: empty drive answers after a reset");
      mount(1, MO, false);
      n_mo_gone++;
    } else {
      mount(1, MO, false);
      mo_cmd_ua(6, 0x28);
    }
    mo_raw = false;
    CHECK(!mo_ua, "MO: unit attention left");
    transfer(4, false, 31990, 60, 0); transfer(4, true, 32000 + rnd(500), near_border(), 0);
  }
}

// A new image while a request is up and Main has not seen it: the request
// goes at once, nothing reaches the new image, and the command ends with
// UNIT ATTENTION.
static void pending_tests(int n) {
  for (int i = 0; i < n; i++) {
    int l = i & 1, id = l ? 4 : 0; bool w = i & 2; u32 len = 1 + rnd(40), lba = 31000 + rnd(500);
    Cmd k; k.drv = any_drv(); k.id = id; k.cdb = rw_cdb(w, lba, len); k.count = len * 512;
    for (u32 p = 0; p <= len / 8; p++) k.pages.push_back(0x100 + p);
    for (u32 j = 0; j < len * 512; j++) mem[0x100000 + j] = w ? rng() : 0xee;
    for (int t = 0; disk_busy() && t < 1000000; t++) tick();
    int before = n_pend[l];
    look = 1L << 40; pend.l = l;
    run(ch0, k);
    CHECK(n_pend[l] == before + 1, "lane %d: no new image while a request was up", l);
    pend = {}; look = 0;
    CHECK(k.status == 2 && k.msgs == Bytes{0}, "lane %d: status %d after a new image under a request", l, k.status);
    for (int t = 0; disk_busy() && t < 1000000; t++) tick();
    for (u32 b = 0; b < len; b++) CHECK(!img[l].count(lba + b), "lane %d: block %u written to the new image", l, lba + b);
    sense(id, 6, 0x28);
    transfer(id, w, lba, len, 0);
  }
}

// a channel stopped and restarted while its read is still under way
static void restart_test() {
  for (int i = 0; i < 4; i++) {
    memset(mem + 0x200000, 0xaa, 4096); memset(mem + 0x300000, 0xbb, 4096);
    Chan h = ch1;
    h.w(3, 0); h.w(1, 1); h.w(2, 2);
    h.dw(0, 4); h.dw(8, 100); h.dw(0x0c, 0); h.dw(0x14, 0x200); h.dw(0x0c, 1); h.dw(0x14, 0x300); h.dw(0x0c, 0);
    mwait[1] = 1500 + 500 * i;
    h.dw(0, 1);
    if (i & 1) h.dw(0, 0); else { h.dw(0, 4); h.dw(8, 100); }
    h.dw(0x0c, 1); h.dw(0, 1);
    CHECK(mwait[1] > 0, "restart came too late for the test");
    h.w(5, 0);
    ticks(5000);
    CHECK(h.r(0) == 0xbb, "stale word after a restart");
    CHECK(h.dr(8) == 99, "count after one byte");
    h.dw(0, 4); h.w(2, 0); h.w(1, 0);
  }
}

static void protect_tests() {
  ticks(20);
  mount(1, MO, true);
  Cmd k; k.id = 4; k.cdb = {0x0a, 0, 0, 5, 1, 0};
  run(ch0, k); CHECK(k.status == 2, "write to a protected disk"); sense(4, 7, 0x27);
  Bytes m = data_in(4, {0x1a, 0, 0, 0, 255, 0}, 255);
  CHECK(m.size() == 16 && m[2] == 0x80, "protect bit");
  transfer(4, false, 77, 3, 0);
  mount(1, MO, false);
  mount(0, 2048000, false);
  Bytes g = data_in(0, {0x1a, 0, 4, 0, 255, 0}, 255);
  CHECK((g[14] << 16 | g[15] << 8 | g[16]) == 2000 && g[17] == 16, "geometry of another disk");
  transfer(0, false, 2047999, 1, 0);
  mount(0, 0, false);
  k = Cmd(); k.cdb = {0, 0, 0, 0, 0, 0}; run(ch0, k); CHECK(k.timeout, "ejected disk answers");
  mount(0, HD, false);
}

// ------------------------------------------------------------ floppy
static u8 fr(int a) { return access(4, a, false, 0); }
static void fw(int a, u8 d) { access(4, a, true, d); }
static bool f_cmd(Bytes b) {
  for (u8 x : b) {
    for (int i = 0; !(fr(4) & 0x80); i++) if (i > 5000) { FAIL("floppy: no RQM"); return false; }
    if (fr(4) & 0x40) { FAIL("floppy: wants to talk"); return false; }
    fw(5, x);
  }
  return true;
}
static Bytes f_isr() {            // interrupt handler of the monitor
  Bytes r;
  while (!(fr(4) & 0x80)) ;
  if (!(fr(4) & 0x40)) fw(5, 8);
  for (;;) {
    u8 s = fr(4);
    if (!(s & 0x80)) continue;
    if (!(s & 0x40)) break;
    r.push_back(fr(5));
    if (r.size() > 16) { FAIL("floppy: result does not end"); break; }
  }
  CHECK(!t->firq, "floppy: interrupt stays");
  return r;
}
// serves the data requests, then the interrupt; extra MSR polls as the kernel's handler
static void new_image(int l);
static size_t f_mount_at = ~size_t(0);    // a new image before this byte
static Bytes f_run(Bytes cmd, Bytes &data, bool out, long kill = -1) {
  if (!f_cmd(cmd)) return {};
  size_t n = 0;
  bool low = true;
  for (long i = 0; !t->firq; i++) {
    tick();
    if (kill >= 0 && i > kill) return {};
    if (i > 60000000) { FAIL("floppy: no interrupt"); exit(1); }
    if (!t->fdrq) { low = true; continue; }
    CHECK(low, "floppy: request does not fall");
    if (n == f_mount_at) new_image(2);
    if (out) access(4, 0x105, true, n < data.size() ? data[n] : 0);
    else     data.push_back(access(4, 0x105, false, 0));
    n++;
    low = !t->fdrq;
    CHECK(!(fr(4) & 0x80), "floppy: RQM during data");
  }
  if (out) CHECK(n == data.size(), "floppy: took %zu bytes of %zu", n, data.size());
  return f_isr();
}
static Bytes f_simple(Bytes cmd) { Bytes d; return f_run(cmd, d, true); }
static int f_cyl = -1;
static void f_seek(int c) {
  if (c == f_cyl) return;
  Bytes r = f_simple({0x0f, 0, u8(c)});
  CHECK(r.size() == 2 && r[0] == 0x20 && r[1] == c, "floppy: seek");
  f_cyl = c;
}
static void f_open(int rate = 0) {
  fw(2, 0x0c);
  fw(4, 0x80);
  ticks(300);
  fw(4, rate);
  f_cmd({3, 0xdf, 0x10});
  fw(2, 0x1c);
  long i = 0;
  while (!t->firq && i++ < 400000) tick();
  CHECK(t->firq, "floppy: no interrupt after reset");
  Bytes r = f_isr();
  CHECK(r.size() == 2 && (r[0] & 0xc0) == 0xc0, "floppy: reset status");
  r = f_simple({7, 0});
  CHECK(r.size() == 2 && r[0] == 0x20 && r[1] == 0, "floppy: recalibrate %02x", r.size() ? r[0] : 0xff);
  f_cyl = 0;
}
static void f_rw(bool w, int lba, int n, int spt = 18) {
  int c = lba / spt / 2, h = lba / spt % 2, s = lba % spt + 1;
  f_seek(c);
  Bytes d;
  if (w) for (int i = 0; i < n * 512; i++) d.push_back(rng());
  Bytes r = f_run({u8(w ? 0x45 : 0x46), u8(h << 2), u8(c), u8(h), u8(s), 2, u8(s + n - 1), 27, 0xff}, d, w);
  CHECK(r.size() == 7 && r[0] == (0x40 | h << 2) && r[1] == 0x80 && r[2] == 0, "floppy: result %zu: %02x %02x %02x", r.size(),
        r[0], r[1], r[2]);
  CHECK(int(d.size()) == n * 512, "floppy: %zu bytes", d.size());
  int bad = 0;
  for (size_t i = 0; i < d.size(); i++) bad += d[i] != img_byte(2, lba + i / 512, i % 512);
  CHECK(!bad, "floppy: %s %d+%d: %d wrong bytes", w ? "write" : "read", lba, n, bad);
}
static void floppy_tests(int n) {
  f_open();
  Bytes r = f_simple({0x4a, 0});
  CHECK((r == Bytes{0, 0, 0, 0, 0, 1, 2}), "floppy: read ID");
  f_cmd({4, 0});
  ticks(10);
  CHECK((fr(4) & 0xc0) == 0xc0, "floppy: no drive status");
  CHECK(fr(5) == 0x38 && fr(4) == 0x80, "floppy: drive status");
  f_cmd({8}); CHECK(fr(5) == 0x80 && fr(4) == 0x80, "floppy: sense without interrupt");
  f_cmd({0x10}); CHECK(fr(5) == 0x90, "floppy: version");
  f_cmd({0x18}); CHECK(fr(5) == 0x80, "floppy: unknown command");
  for (int i = 0; i < n; i++) {
    int s = rnd(18), len = 1 + rnd(i % 4 ? 3 : 18 - s);
    if (s + len > 18) len = 18 - s;
    f_rw(rnd(3) == 0, (rnd(4) ? rnd(160) : 158 + rnd(2)) * 18 + s, len);
  }
  // both heads in one command
  f_seek(3);
  Bytes d; r = f_run({0xc6, 0, 3, 0, 17, 2, 18, 27, 0xff}, d, false);
  CHECK(d.size() == 20 * 512 && r[0] == 0x44 && r[1] == 0x80, "floppy: two heads, %zu bytes", d.size());
  for (size_t i = 0; i < d.size(); i++) if (d[i] != img_byte(2, 3 * 36 + 16 + i / 512, i % 512)) { FAIL("floppy: two heads"); break; }
  // format the other head of the track, interleaved
  d.clear();
  for (int i = 0; i < 18; i++) for (u8 b : {3, 1, i * 5 % 18 + 1, 2}) d.push_back(b);
  r = f_run({0x4d, 4, 2, 18, 84, 0xdb}, d, true);
  CHECK(r.size() == 7 && r[0] == 4 && r[1] == 0, "floppy: format");
  for (int i = 0; i < 18 * 512; i++) if (img_byte(2, 3 * 36 + 18 + i / 512, i % 512) != 0xdb) { FAIL("floppy: filler at %d", i); break; }
  f_rw(false, 3 * 36 + 16, 2); f_rw(false, 4 * 36, 1);
  // errors
  f_seek(5);
  r = f_simple({0x46, 0, 5, 0, 19, 2, 19, 27, 0xff}); CHECK(r[0] == 0x40 && r[1] == 4, "floppy: sector 19");
  r = f_simple({0x46, 0, 6, 0, 1, 2, 1, 27, 0xff});   CHECK(r[0] == 0x40 && r[1] == 4 && r[2] == 0x10, "floppy: cylinder");
  r = f_simple({0x46, 1, 5, 0, 1, 2, 1, 27, 0xff});   CHECK(r[0] == 0x41 && r[1] == 1, "floppy: drive 1");
  r = f_simple({7, 1}); CHECK(r[0] == 0x71, "floppy: recalibrate drive 1");
  fw(4, 2); r = f_simple({0x46, 0, 5, 0, 1, 2, 1, 27, 0xff}); CHECK(r[0] == 0x40 && r[1] == 1, "floppy: wrong rate"); fw(4, 0);
  mount(2, FD, true);
  CHECK(fr(7) == 0x80, "floppy: change line");
  f_cyl = -1; f_seek(5); CHECK(fr(7) == 0, "floppy: change line stays");
  r = f_simple({0x45, 0, 5, 0, 1, 2, 1, 27, 0xff}); CHECK(r[0] == 0x40 && r[1] == 2, "floppy: protected");
  f_cmd({4, 0}); CHECK(fr(5) & 0x40, "floppy: protect bit");
  mount(2, 0, false);
  r = f_simple({0x46, 0, 5, 0, 1, 2, 1, 27, 0xff}); CHECK(r[0] == 0x40 && r[1] == 1, "floppy: no disk");
  // 720 KB
  mount(2, 1440, false);
  f_open(2); f_rw(false, 9 * 50 + 3, 4, 9); f_rw(true, 1439, 1, 9); f_rw(false, 1439, 1, 9);
  mount(2, FD, false);
  // a new image while a request is up and Main has not seen it: the command
  // fails, the new image gets nothing
  for (int i = 0; i < 4; i++) {
    bool w = i & 1; int lba = 5 * 36 + 18 * (i >> 1) + 3 + i, c = lba / 36, h = lba / 18 % 2, s = lba % 18 + 1;
    f_open(); f_seek(c);
    int before = n_pend[2];
    look = 1L << 40; pend.l = 2;
    Bytes d; if (w) d.assign(512, 0x77);
    r = f_run({u8(w ? 0x45 : 0x46), u8(h << 2), u8(c), u8(h), u8(s), 2, u8(s), 27, 0xff}, d, w);
    pend = {}; look = 0;
    CHECK(n_pend[2] == before + 1, "floppy: no new image while a request was up");
    CHECK(r.size() == 7 && (r[0] & 0xc0) == 0x40 && r[1] != 0x80, "floppy: new image under a request: %02x %02x",
          r.size() ? r[0] : 0xff, r.size() > 1 ? r[1] : 0xff);
    CHECK(w || d.empty(), "floppy: data after a new image");
    CHECK(!img[2].count(lba), "floppy: block %d written to the new image", lba);
    f_open(); f_rw(w, lba, 1);
  }
  // a new image while a sector comes from the processor: it gets nothing
  for (int i = 0; i < 4; i++) {
    int lba = 6 * 36 + 5 + i, c = lba / 36, h = lba / 18 % 2, s = lba % 18 + 1;
    f_open(); f_seek(c);
    Bytes d(512, 0x66);
    f_mount_at = 1 + rnd(510);
    r = f_run({0x45, u8(h << 2), u8(c), u8(h), u8(s), 2, u8(s), 27, 0xff}, d, true);
    f_mount_at = ~size_t(0); stop_l = -1;
    CHECK(r.size() == 7 && (r[0] & 0xc0) == 0x40 && r[1] == 4, "floppy: new image during a write: %02x %02x",
          r.size() ? r[0] : 0xff, r.size() > 1 ? r[1] : 0xff);
    CHECK(!img[2].count(lba), "floppy: block %d of the old disk written to the new image", lba);
    f_open(); f_rw(true, lba, 1);
  }
  // reset in the middle: the disk stays and works afterwards
  for (int i = 0; i < 4; i++) {
    f_open(); f_seek(7);
    d.assign(1024, 0x11);
    f_run({u8(i & 1 ? 0x45 : 0x46), 0, 7, 0, 1, 2, 2, 27, 0xff}, d, i & 1, 100 + rnd(300000));
    if (i & 2) fw(2, 0); else { t->rst_n = 0; ticks(5); t->rst_n = 1; mwait[0] = mwait[1] = -1; }
    ticks(5);
    CHECK(!t->fdrq && !t->firq, "floppy: request after reset");
    f_open(); f_rw(false, 900 + i, 2);
  }
}

// The core is loaded again: DDR3 still has the last request and its reply, the
// same as the first one now. Main acks without having served it.
// ------------------------------------------------------------ the CD-ROM
static const int CD = 6;
static u32 cd_bs = 512;
static u32 cd_units(u32 f) { return cd_bs > 2048 ? f : f * (2048 / cd_bs); }    // frames in blocks
static u32 cd_cap() { return cd_bs > 2048 ? blocks[3] / 4 : blocks[3] * 512 / cd_bs; }
static u8 cd_block(u32 lba, u32 i) {
  if (cd_bs > 2048) return cd_raw(lba, (cd_bs == 2336 ? 16 : 12) + i);
  u64 o = u64(lba) * cd_bs + i;
  return pat(3, o / 512, o % 512);
}
// a new disc of the kind; the first command after it has UNIT ATTENTION
static void cd_insert(int kind) {
  while (in_main) tick();
  cd_disc(kind); gen[3]++;
  u32 data = cd_trk.size() > 1 ? cd_trk[1].start : cd_lead;
  stop_lane(3); mount(3, u64(data) * 4, true);
}
static void cd_attention() {
  CHECK(simple(CD, {0, 0, 0, 0, 0, 0}, any_drv()) == 2, "CD-ROM: no unit attention after a new disc");
  sense(CD, 6, 0x28);
  CHECK(simple(CD, {0, 0, 0, 0, 0, 0}, any_drv()) == 0, "CD-ROM: not ready after the unit attention");
}
static Bytes c10(u8 op, u8 b1, u32 lba, u8 b6, uint16_t n) {
  return {op, b1, u8(lba >> 24), u8(lba >> 16), u8(lba >> 8), u8(lba), b6, u8(n >> 8), u8(n), 0};
}
static int cd_out(Bytes cdb, Bytes list) {
  Cmd k; k.id = CD; k.drv = any_drv(); k.cdb = cdb; k.count = list.size(); k.pages = {7}; k.off = 0;
  memcpy(mem + 7 * 4096, list.data(), list.size());
  run(ch0, k);
  CHECK(k.msgs == Bytes{0}, "CD-ROM: command %02x: message", cdb[0]);
  return k.status;
}
// NEWS-OS's list, or one without page 01
static void cd_mode(u32 bs, bool sony, int want = 0) {
  Bytes l = {0, 0, 0, 8, 0, 0, 0, 0, 0, u8(bs >> 16), u8(bs >> 8), u8(bs)};
  if (sony) l.insert(l.end(), {1, 6, u8(bs > 2048), 1, 0, 0, 0, 0});
  CHECK(cd_out({0x15, u8(sony ? 0 : 0x10), 0, 0, u8(l.size()), 0}, l) == want, "CD-ROM: MODE SELECT %u", bs);
  if (want == 0) cd_bs = bs;
  else sense(CD, 5, 0x26);
}
static int cd_rd_ops;
static void cd_read(u32 lba, u32 n, int want = 0) {
  Bytes cdb = lba + n < 0x200000 && n <= 255 && rnd(2) ? Bytes{8, u8(lba >> 16), u8(lba >> 8), u8(lba), u8(n), 0}
                                                     : c10(0x28, 0, lba, 0, n);
  int ops = sd_ops, fr = n_frames;
  Bytes r = data_in(CD, cdb, n * cd_bs, want);
  ops += n_frames - fr;                          // the player's
  if (want) { sense(CD, 5, 0x21); return; }
  int bad = 0;
  for (u32 i = 0; i < r.size(); i++) bad += r[i] != cd_block(lba + i / cd_bs, i % cd_bs);
  CHECK(r.size() == n * cd_bs && !bad, "CD-ROM: read %u+%u at %u: %zu bytes, %d wrong", lba, n, cd_bs, r.size(), bad);
  u32 per = cd_bs > 2048 ? 1 : 4096 / cd_bs, acc = (n + per - 1) / per;
  CHECK(u32(sd_ops - ops) == acc, "CD-ROM: read of %u blocks of %u in %d accesses", n, cd_bs, sd_ops - ops);
  cd_rd_ops += sd_ops - ops;
}
static void cd_capacity() {
  Bytes c = data_in(CD, {0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 8);
  u32 last = c[0] << 24 | c[1] << 16 | c[2] << 8 | c[3], bl = c[4] << 24 | c[5] << 16 | c[6] << 8 | c[7];
  CHECK(last == cd_cap() - 1 && bl == cd_bs, "CD-ROM: capacity %u of %u, not %u of %u", last, bl, cd_cap() - 1, cd_bs);
}
// the TOC as each form gives it
static Bytes cd_toc_want(bool sony, bool msf, int from) {
  Bytes r = {0, 0, 1, u8(cd_trk.size())};
  int n = cd_trk.size();
  for (int k = 1; k <= n + 1; k++) {
    int tk = k > n ? 0xAA : k;
    if (tk != 0xAA && tk < from) continue;
    if (from == 0xAA && tk != 0xAA) continue;
    u32 f = k > n ? cd_lead : cd_trk[k - 1].start, a = cd_units(f);
    u8 ctl = (k > n ? cd_trk.back().data : cd_trk[k - 1].data) ? 0x14 : 0x10;
    if (sony) r.insert(r.end(), {u8(tk), ctl, u8(a >> 24), u8(a >> 16), u8(a >> 8), u8(a)});
    else if (msf) r.insert(r.end(), {0, ctl, u8(tk), 0, 0, u8((f + 150) / 4500), u8((f + 150) / 75 % 60), u8((f + 150) % 75)});
    else r.insert(r.end(), {0, ctl, u8(tk), 0, u8(a >> 24), u8(a >> 16), u8(a >> 8), u8(a)});
  }
  r[0] = (r.size() - 2) >> 8; r[1] = r.size() - 2;
  return r;
}
static void dump(const char *w, const Bytes &a) { printf("%s:", w); for (u8 v : a) printf(" %02x", v); printf("\n"); }
static void cd_toc_check() {
  int n = cd_trk.size();
  for (int from : {0, 1, 2, n, 0xAA}) {
    Bytes w = cd_toc_want(true, false, from), g = data_in(CD, c10(0xC1, 0, from, 0, 804), 804);
    CHECK(g == w, "CD-ROM: C1 from %d: %zu bytes, not %zu", from, g.size(), w.size());
    if (g != w) { dump("got ", g); dump("want", w); }
    for (bool msf : {false, true}) {
      w = cd_toc_want(false, msf, from); g = data_in(CD, c10(0x43, msf ? 2 : 0, 0, from, 804), 804);
      CHECK(g == w, "CD-ROM: 43 from %d msf %d: %zu bytes, not %zu", from, msf, g.size(), w.size());
    }
  }
  Bytes g = data_in(CD, c10(0x43, 0, 0, 0, 12), 12);
  Bytes w0 = cd_toc_want(false, false, 0);
  CHECK(g == Bytes(w0.begin(), w0.begin() + 12), "CD-ROM: TOC cut short");
  data_in(CD, c10(0xC1, 0, n + 1, 0, 804), 0, 2); sense(CD, 5, 0x24);
  data_in(CD, c10(0x43, 0, 0, n + 1, 804), 0, 2); sense(CD, 5, 0x24);
}
// the heads and positions while no audio plays: at frame 0, or where it stopped
static void cd_position_check(u32 at, int sony_st, int scsi_st) {
  int k = cd_track_of(at); u32 rel = at - cd_trk[k].start, a = cd_units(at), r = cd_units(rel);
  u8 ctl = cd_trk[k].data ? 4 : 0;
  Bytes q = data_in(CD, c10(0xC2, 0, 0x40000000, 0, 9), 9);
  CHECK((q == Bytes{u8(0x10 | ctl), u8(k + 1), 1, u8(r >> 16), u8(r >> 8), u8(r), u8(a >> 16), u8(a >> 8), u8(a)}),
        "CD-ROM: C2 at %u", at);
  Bytes st = data_in(CD, c10(0xC4, 0, 0, 0, 18), 18);
  CHECK(st.size() == 18 && st[4] == sony_st && st[5] == (0x10 | ctl) && u32(st[6] << 24 | st[7] << 16 | st[8] << 8 | st[9]) == a,
        "CD-ROM: C4 at %u: status %d, not %d", at, st.size() == 18 ? st[4] : -1, sony_st);
  for (bool msf : {false, true}) {
    Bytes s2 = data_in(CD, c10(0x42, msf ? 2 : 0, 0x40010000, 0, 16), 16);
    u32 m = at + 150;
    Bytes w = {0, u8(scsi_st), 0, 12, 1, u8(0x10 | ctl), u8(k + 1), 1};
    if (msf) w.insert(w.end(), {0, u8(m / 4500), u8(m / 75 % 60), u8(m % 75), 0, u8(rel / 4500), u8(rel / 75 % 60), u8(rel % 75)});
    else w.insert(w.end(), {u8(a >> 24), u8(a >> 16), u8(a >> 8), u8(a), u8(r >> 24), u8(r >> 16), u8(r >> 8), u8(r)});
    CHECK(s2 == w, "CD-ROM: 42 at %u msf %d", at, msf);
    scsi_st = 0x15;   // completion is reported once
  }
}
static void cd_header_check() {
  for (u32 f : {0u, 100u, cd_trk.size() > 1 ? cd_trk[1].start + 7 : 5u}) {
    if (cd_units(f) >= cd_cap() && f >= cd_lead) continue;
    u32 m = f + 150, a = cd_units(f);
    bool data = cd_trk[cd_track_of(f)].data;
    u8 mode = data ? (cd_xa ? 2 : 1) : 0;
    if (a < cd_cap()) {
      Bytes h = data_in(CD, c10(0xC3, 0, a, 0, 4), 4);
      CHECK((h == Bytes{u8(m / 4500), u8(m / 75 % 60), u8(m % 75), mode}), "CD-ROM: C3 at %u", f);
      if (h != Bytes{u8(m / 4500), u8(m / 75 % 60), u8(m % 75), mode}) dump("C3", h);
      Bytes h2 = data_in(CD, c10(0x44, 2, a, 0, 8), 8);
      CHECK((h2 == Bytes{mode, 0, 0, 0, 0, u8(m / 4500), u8(m / 75 % 60), u8(m % 75)}), "CD-ROM: 44 at %u", f);
    }
  }
  u32 e = cd_cap();
  data_in(CD, c10(0xC3, 0, e, 0, 4), 0, 2); sense(CD, 5, 0x21);
}
static void cd_mode_sense_check() {
  Bytes m = data_in(CD, {0x1a, 0, 0x3f, 0, 255, 0}, 255);
  CHECK(m.size() == 36 && m[0] == 35 && m[3] == 8 && u32(m[9] << 16 | m[10] << 8 | m[11]) == cd_bs, "CD-ROM: MODE SENSE %zu bytes", m.size());
  CHECK(m.size() == 36 && m[12] == 1 && m[13] == 6 && m[20] == 0x0e && m[21] == 0x0e, "CD-ROM: mode pages");
  Bytes v = data_in(CD, {0x1a, 0, 0x0e, 0, 255, 0}, 255);
  CHECK(v.size() == 28 && v[20] == 1 && v[22] == 2 && v[24] == 0 && v[26] == 0, "CD-ROM: page 0E");
  data_in(CD, {0x1a, 0, 0x05, 0, 255, 0}, 0, 2); sense(CD, 5, 0x24);
}
static int n_cd_swaps;
// a new disc while a read goes on: the old disc's data, or UNIT ATTENTION
static void cd_swap_tests(int n) {
  for (int i = 0; i < n; i++) {
    sd_slow = i % 3 ? 400 : 60000;
    u32 len = cd_bs == 512 ? 20 + rnd(60) : 2 + rnd(12);
    Cmd k; k.drv = any_drv(); k.id = CD; k.cdb = c10(0x28, 0, 40, 0, len); k.count = len * cd_bs; k.swap = rnd(len * 4000);
    for (u32 p = 0; p <= k.count / 4096; p++) k.pages.push_back(0x100 + p);
    for (u32 j = 0; j < k.count; j++) mem[0x100000 + j] = 0xee;
    int g = gen[3];
    // the swap during the command is Main's: the next disc is of the same kind
    run(ch0, k);
    CHECK((k.status == 0 || k.status == 2) && k.msgs == Bytes{0}, "CD-ROM: new disc during a read: status %d", k.status);
    if (k.swap >= 0) { CHECK(k.status == 0, "CD-ROM: status %d without a new disc", k.status); new_image(3); }
    for (int t = 0; defer >= 0 && t < 1000000; t++) tick();
    u32 got = k.status == 0 ? k.count : k.resid == 0xffffffff ? 0 : k.count - k.resid, bad = 0;
    int keep = gen[3]; gen[3] = g;
    for (u32 j = 0; j < got; j++) bad += mem[0x100000 + j] != cd_block(40 + j / cd_bs, j % cd_bs);
    gen[3] = keep;
    CHECK(!bad, "CD-ROM: new disc during a read: %u of %u bytes not the old disc's", bad, got);
    if (k.status == 2) { sense(CD, 6, 0x28); n_cd_swaps++; }
    else cd_attention();
    cd_read(35, len, 0);
  }
  sd_slow = 400;
}
static void cd_tests(int n) {
  // no drive until a disc
  { Cmd q; q.id = CD; q.cdb = {0, 0, 0, 0, 0, 0}; run(ch0, q); CHECK(q.timeout, "CD-ROM answers without a disc"); }
  cd_insert(0); cd_bs = 512;
  Bytes q = data_in(CD, {0x12, 0, 0, 0, 36, 0}, 36);
  CHECK(q.size() == 36 && q[0] == 5 && q[1] == 0x80 && std::string(q.begin() + 8, q.end()) == "SONY    CD-ROM CDU-541  1.0a",
        "CD-ROM: INQUIRY");
  CHECK(data_in(CD, {0x12, 0, 0, 0, 255, 0}, 255).size() == 36, "CD-ROM: INQUIRY length");
  cd_attention();
  sense(CD, 0, 0);
  cd_capacity();
  cd_mode_sense_check();
  // writes and other commands are refused
  CHECK(simple(CD, c10(0x2a, 0, 10, 0, 1)) == 2, "CD-ROM: write"); sense(CD, 5, 0x20);
  CHECK(simple(CD, {0x04, 0, 0, 0, 0, 0}) == 2, "CD-ROM: format"); sense(CD, 5, 0x20);
  // NEWS-OS's 512-byte blocks, then the others
  for (int i = 0; i < n; i++) {
    u32 bs = i == 0 ? 512 : (u32[]){512, 1024, 2048, 2048, 512}[rnd(5)];
    cd_mode(bs, rnd(2));
    cd_capacity();
    u32 cap = cd_cap(), len = 1 + rnd(cd_bs == 512 ? 70 : 20), at = rnd(2) ? rnd(64) : rnd(cap - len);
    if (i % 5 == 4) at = cap - len;
    cd_read(at, len);
    cd_read(cap - 1, 2, 2);
    CHECK(simple(CD, c10(0x2b, 0, cap - 1, 0, 0)) == 0, "CD-ROM: seek"); CHECK(simple(CD, c10(0x2b, 0, cap, 0, 0)) == 2, "seek past the end");
    sense(CD, 5, 0x21);
    if (i % 4 == 0) { cd_toc_check(); cd_header_check(); }
    if (i % 4 == 1) cd_position_check(0, 5, 0x15);
    // the disks go on beside it
    if (i % 3 == 0) transfer(rnd(2) ? 4 : 0, rnd(2), 3000 + rnd(1000), 1 + rnd(40), 0);
  }
  for (u32 bs : {256u, 4096u, 2352u, 0u}) cd_mode(bs, true, 2);
  cd_mode(2048, false); cd_mode_sense_check(); cd_mode(512, true);
  // a reset gives back 512-byte blocks
  cd_mode(2048, true); machine_reset(); CHECK(simple(CD, {0, 0, 0, 0, 0, 0}) == 0, "CD-ROM: after a reset"); cd_bs = 512; cd_capacity();
  // another disc: unit attention, then its TOC
  cd_toc_check();                                // the TOC in the buffer, then another disc
  cd_insert(1); cd_attention(); cd_toc_check(); cd_read(5, 9);
  cd_insert(0); cd_attention(); cd_toc_check();
  // Main ejects: not ready, the drive stays
  mount(3, 0, true);
  CHECK(simple(CD, {0, 0, 0, 0, 0, 0}) == 2, "CD-ROM: ready without a disc"); sense(CD, 2, 0x3a);
  CHECK(simple(CD, c10(0x28, 0, 0, 0, 1)) == 2, "CD-ROM: read without a disc"); sense(CD, 2, 0x3a);
  CHECK(data_in(CD, {0x12, 0, 0, 0, 36, 0}, 36).size() == 36, "CD-ROM: INQUIRY without a disc");
  cd_insert(0); cd_attention();
  // the guest ejects: prevented, then allowed
  CHECK(simple(CD, {0x1e, 0, 0, 0, 1, 0}) == 0, "CD-ROM: prevent");
  CHECK(simple(CD, {0x1b, 0, 0, 0, 2, 0}) == 2, "CD-ROM: eject while prevented"); sense(CD, 5, 0x53);
  CHECK(simple(CD, c10(0xc0, 0, 0, 0, 0)) == 2, "CD-ROM: C0 while prevented"); sense(CD, 5, 0x53);
  CHECK(simple(CD, {0x1e, 0, 0, 0, 0, 0}) == 0, "CD-ROM: allow");
  CHECK(simple(CD, {0x1b, 0, 0, 0, 2, 0}) == 0, "CD-ROM: eject");
  CHECK(simple(CD, {0, 0, 0, 0, 0, 0}) == 2, "CD-ROM: ready after an eject"); sense(CD, 2, 0x3a);
  cd_insert(0); cd_attention();
  CHECK(simple(CD, c10(0xc0, 0, 0, 0, 0)) == 0, "CD-ROM: C0");
  CHECK(simple(CD, {0, 0, 0, 0, 0, 0}) == 2, "CD-ROM: ready after C0"); sense(CD, 2, 0x3a);
  cd_insert(0); cd_attention();
  // never held by the guard
  t->guard = 1; machine_reset();
  cd_read(10, 30); cd_insert(1); tick(); CHECK(!t->held, "CD-ROM: held by a new disc");
  cd_attention(); cd_read(10, 30);
  mount(3, 0, true); tick(); CHECK(!t->held, "CD-ROM: held by an eject");
  cd_insert(0); cd_attention();
  t->guard = 0;
  cd_swap_tests(n);
  for (int i = 0; i < n; i++) cd_read(rnd(5000), 1 + rnd(70));
}

// ------------------------------------------------------------ CD audio
// The output: peaks, zero crossings of the left channel, the right one where
// the left crosses upwards (a cosine is at its top there).
static struct { int lo_l, hi_l, lo_r, hi_r, ups, nz, mid; long r_at_up; int16_t last_l; u64 n; } au;
static void aud_reset() { au = {}; au.lo_l = au.lo_r = 99999; au.hi_l = au.hi_r = -99999; }
static void aud_step() {
  if (!t->clk) return;
  int16_t l = t->cd_l, r = t->cd_r;
  au.lo_l = std::min<int>(au.lo_l, l); au.hi_l = std::max<int>(au.hi_l, l);
  au.lo_r = std::min<int>(au.lo_r, r); au.hi_r = std::max<int>(au.hi_r, r);
  if (au.last_l < 0 && l >= 0) { au.ups++; au.r_at_up += r; }
  au.nz += l != 0;
  au.mid += l != 0 && abs(l) < 7000;
  au.last_l = l; au.n++;
}
static int cd_status() { Bytes s = data_in(CD, c10(0xC4, 0, 0, 0, 18), 18); return s.size() == 18 ? s[4] : -1; }
static int cd_status2() { Bytes s = data_in(CD, c10(0x42, 0, 0, 0, 4), 4); return s.size() == 4 ? s[1] : -1; }
static const int FRAME = 1333334;          // clocks of a frame at 75 a second
static void cd_vol(u8 s0, u8 v0, u8 s1, u8 v1) {
  Bytes l = {0, 0, 0, 0, 0x0e, 0x0e, 4, 0, 0, 0, 0, 0, s0, v0, s1, v1, 0, 0, 0, 0};
  CHECK(cd_out({0x15, 0x10, 0, 0, u8(l.size()), 0}, l) == 0, "CD-ROM: MODE SELECT page 0E");
}
// plays frames a..b-1 of an audio track to the end: what is heard, and the frames fetched
static void cd_play_whole(Bytes cdb, u32 a, u32 b, const char *what) {
  fr_log.clear(); aud_reset();
  CHECK(simple(CD, cdb, any_drv()) == 0, "CD-ROM: %s", what);
  aud_on = true;
  int st = cd_status();
  CHECK(st == 0, "CD-ROM: %s: status %d while it plays", what, st);
  if (b - a >= 8) {
    ticks(FRAME * (b - a) - FRAME * 3 / 10);
    CHECK(cd_status() == 0, "CD-ROM: %s: %u frames played too fast", what, b - a);
    ticks(FRAME * 3 + FRAME * 3 / 10);
  } else ticks(FRAME * (b - a) + FRAME * 3);
  aud_on = false;
  CHECK(cd_status() == 3, "CD-ROM: %s: not complete", what);
  CHECK(cd_status() == 5, "CD-ROM: %s: completion reported twice", what);
  bool order = fr_log.size() == b - a;
  for (u32 i = 0; order && i < fr_log.size(); i++) order = fr_log[i] == a + i;
  CHECK(order, "CD-ROM: %s: frames %zu fetched, %u wanted from %u", what, fr_log.size(), b - a, a);
}
static int n_cd_plays;
static void cd_audio_tests() {
  cd_insert(3); cd_attention(); cd_bs = 512;
  CHECK(cd_status() == 5 && cd_status2() == 0x15, "CD-ROM: status before a play");
  // C8 by blocks: 8 frames of track 2, a sine at 441 Hz, a cosine on the right
  u32 a = 300;
  cd_play_whole(c10(0xC8, 0, a * 4, 0, 8 * 4), a, a + 8, "C8");
  double secs = 8 / 75.0;
  int want = int(441 * secs);
  CHECK(au.ups >= want - 3 && au.ups <= want + 2, "CD-ROM: %d upward crossings, %d wanted", au.ups, want);
  int peak = int(30000 * 255 / 1024);
  CHECK(au.hi_l >= peak - 40 && au.hi_l <= peak + 2 && -au.lo_l >= peak - 40 && -au.lo_l <= peak + 2, "CD-ROM: left peaks %d %d, not %d", au.lo_l, au.hi_l, peak);
  CHECK(au.hi_r >= peak - 40 && au.hi_r <= peak + 2, "CD-ROM: right peak %d", au.hi_r);
  CHECK(au.ups && au.r_at_up / au.ups > peak * 9 / 10, "CD-ROM: right channel %ld where the left crosses up", au.ups ? au.r_at_up / au.ups : 0);
  printf("CD audio: peak %d of 32767 at volume FFh (%.1f dBFS), %d crossings in %.2f s\n", au.hi_l, 20 * log10(au.hi_l / 32767.0), au.ups, secs);
  n_cd_plays++;

  // a full-scale disc at full volume: at most a quarter of full scale
  cd_square = true;
  cd_play_whole(c10(0x45, 0, a * 4, 0, 5 * 4), a, a + 5, "45");
  CHECK(au.hi_l <= 8160 && -au.lo_l <= 8161 && au.hi_l >= 8100, "CD-ROM: full-scale disc peaks %d %d", au.lo_l, au.hi_l);
  CHECK(au.mid > 1000, "CD-ROM: a square not interpolated: %d levels between", au.mid);
  printf("CD audio: full-scale disc peaks at %d, %d (%.1f dBFS)\n", au.lo_l, au.hi_l, 20 * log10(-au.lo_l / 32767.0));
  cd_square = false;

  // volume and routing: both ports from the left at a quarter and an eighth, then mute
  cd_vol(1, 0x40, 1, 0x20);
  cd_play_whole(c10(0xC8, 0, a * 4, 0, 3 * 4), a, a + 3, "volume 40h");
  int q = 30000 * 0x40 / 1024;
  CHECK(au.hi_l >= q - 20 && au.hi_l <= q + 2 && au.hi_r >= q / 2 - 20 && au.hi_r <= q / 2 + 2 && au.ups && au.r_at_up / au.ups < q / 20,
        "CD-ROM: volumes 40h, 20h peak %d %d, not %d %d", au.hi_l, au.hi_r, q, q / 2);
  cd_vol(1, 0, 2, 0);
  cd_play_whole(c10(0xC8, 0, a * 4, 0, 3 * 4), a, a + 3, "muted");
  CHECK(!au.nz && au.hi_r == 0 && au.lo_r == 0, "CD-ROM: sound while muted");
  cd_vol(3, 0xff, 0, 0xff);
  cd_play_whole(c10(0xC8, 0, a * 4, 0, 3 * 4), a, a + 3, "mixed to the left");
  CHECK(au.hi_r == 0 && au.lo_r == 0 && au.hi_l > peak / 2, "CD-ROM: port 1 off: %d %d, port 0 %d", au.lo_r, au.hi_r, au.hi_l);
  cd_vol(1, 0xff, 2, 0xff);
  Bytes v = data_in(CD, c10(0xC4, 0, 0, 0, 18), 18);
  CHECK(v.size() == 18 && v[10] == 1 && v[11] == 0xff && v[12] == 2 && v[13] == 0xff, "CD-ROM: C4 ports");

  // C6 by tracks: track 3 only, to its end; MSF from track 3 into the data track ends there
  cd_play_whole(c10(0xC6, 0, 3 << 8, 0, 3), 308, 318, "C6 track 3");
  n_cd_plays++;
  u32 s = 313 + 150;
  cd_play_whole(c10(0xC7, 0, (s / 4500) << 16 | (s / 75 % 60) << 8 | (s % 75), 0, 0x2000), 313, 318, "C7 into data");
  // SCSI-2: 48 by tracks, 47 by MSF
  cd_play_whole(c10(0x48, 0, 2 << 8 | 1, 0, 2 << 8 | 1), 300, 308, "48 track 2");
  s = 302 + 150; u32 e = 306 + 150;
  cd_play_whole({0x47, 0, 0, u8(s / 4500), u8(s / 75 % 60), u8(s % 75), u8(e / 4500), u8(e / 75 % 60), u8(e % 75), 0}, 302, 306, "47");

  // a new play while the last one still fills: only the new play's frames, in order
  int old_slow = sd_slow;
  sd_slow = 300000;
  for (int i = 0; i < 2; i++) {
    CHECK(simple(CD, c10(0xC8, 0, 300 * 4, 0, 8 * 4)) == 0, "CD-ROM: C8 before a new play");
    ticks(rnd(FRAME / 2));
    fr_log.clear();
    CHECK(simple(CD, c10(0xC8, 0, 308 * 4, 0, 4 * 4)) == 0, "CD-ROM: C8 over a play");
    ticks(FRAME * 7);
    size_t k = 0;                        // the old play's frames, all before 308, until the command lands
    while (k < fr_log.size() && fr_log[k] < 308) k++;
    bool order = fr_log.size() == k + 4;
    for (u32 n = 0; order && n < 4; n++) order = fr_log[k + n] == 308 + n;
    CHECK(order, "CD-ROM: play over a play: %zu frames fetched, first new %u", fr_log.size() - k, fr_log.size() > k ? fr_log[k] : 0);
    CHECK(cd_status() == 3, "CD-ROM: play over a play not complete");
  }
  sd_slow = old_slow;

  // pause, the position, resume; a data read stops it
  fr_log.clear();
  CHECK(simple(CD, c10(0xC8, 0, 300 * 4, 0, 18 * 4)) == 0, "CD-ROM: C8 for a pause");
  ticks(FRAME * 4);
  CHECK(simple(CD, c10(0xC5, 0x10, 0, 0, 0)) == 0 && cd_status() == 1 && cd_status2() == 0x12, "CD-ROM: paused");
  size_t got = fr_log.size();
  aud_reset(); aud_on = true; ticks(FRAME * 2); aud_on = false;
  CHECK(!au.nz && fr_log.size() <= got + 3, "CD-ROM: sound or %zu fetches while paused", fr_log.size() - got);
  Bytes qd = data_in(CD, c10(0xC2, 0, 0x40000000, 0, 9), 9);
  u32 at = qd.size() == 9 ? u32(qd[6] << 16 | qd[7] << 8 | qd[8]) / 4 : 0;
  CHECK(qd.size() == 9 && qd[0] == 0x10 && qd[1] == 2 && at >= 301 && at <= 306, "CD-ROM: C2 while paused at %u", at);
  u32 rel = qd.size() == 9 ? u32(qd[3] << 16 | qd[4] << 8 | qd[5]) / 4 : 0;
  CHECK(rel == at - 300, "CD-ROM: C2 relative %u at %u", rel, at);
  CHECK(simple(CD, c10(0x4B, 0, 0, 0, 1)) == 0 && cd_status() == 0, "CD-ROM: resumed");
  aud_reset(); aud_on = true; ticks(FRAME * 2); aud_on = false;
  CHECK(au.nz > 1000, "CD-ROM: silence after resume");
  cd_read(100, 4);
  CHECK(cd_status() == 3 && cd_status() == 5, "CD-ROM: play not stopped by a read");
  // STOP UNIT
  CHECK(simple(CD, c10(0xC8, 0, 300 * 4, 0, 18 * 4)) == 0, "CD-ROM: C8 for a stop");
  ticks(FRAME * 3);
  CHECK(simple(CD, {0x1b, 0, 0, 0, 0, 0}) == 0 && cd_status() == 3, "CD-ROM: STOP UNIT");
  // refused
  CHECK(simple(CD, c10(0xC8, 0, 100 * 4, 0, 4)) == 2, "CD-ROM: data played"); sense(CD, 5, 0x64);
  CHECK(simple(CD, c10(0xC8, 0, 400 * 4, 0, 4)) == 2, "CD-ROM: lead-out played"); sense(CD, 5, 0x21);
  CHECK(simple(CD, c10(0xC6, 0, 9 << 8, 0, 9)) == 2, "CD-ROM: track 9 played"); sense(CD, 5, 0x24);
  CHECK(simple(CD, c10(0x48, 0, 1 << 8 | 1, 0, 1 << 8 | 1)) == 2, "CD-ROM: data track played"); sense(CD, 5, 0x64);
  CHECK(cd_status() == 5, "CD-ROM: status after refusals");
  // a new disc while it plays
  CHECK(simple(CD, c10(0xC8, 0, 300 * 4, 0, 18 * 4)) == 0, "CD-ROM: C8 for a new disc");
  ticks(FRAME * 2 + rnd(FRAME));
  cd_insert(0); cd_attention();
  int st = cd_status();
  CHECK(st == 3 || st == 4 || st == 5, "CD-ROM: status %d after a new disc", st);
}

// disk writes while the CD-ROM plays, its frames slow: no block lost to a fetch
static void cd_write_tests() {
  cd_insert(3); cd_attention();
  pl_slow = FRAME * 3 / 4;
  CHECK(simple(CD, c10(0xC8, 0, 300 * 4, 0, 18 * 4)) == 0, "CD-ROM: C8 for disk writes");
  int fr = n_frames;
  for (int i = 0; i < 12; i++) { transfer(rnd(2) ? 4 : 0, true, 5000 + 64 * i, 9 + rnd(24), 0); ticks(rnd(FRAME / 4)); }
  CHECK(n_frames - fr > 3, "CD-ROM: %d frames fetched during disk writes", n_frames - fr);
  CHECK(simple(CD, {0x1b, 0, 0, 0, 0, 0}) == 0, "CD-ROM: STOP UNIT after disk writes");
  pl_slow = 0;
  for (int i = 0; disk_busy(); i++) { tick(); if (i > 4 * FRAME) { FAIL("CD-ROM: a fetch stays after STOP UNIT"); exit(1); } }
}

// Mode 2: XA sectors at 2336 and 2340 bytes, the TOC's mode, the header's
static void cd_xa_tests() {
  cd_insert(2); cd_attention();
  for (int i = 0; i < 8; i++) {
    cd_mode(i % 2 ? 2340 : 2336, true);
    cd_capacity();
    u32 len = 1 + rnd(6), at = rnd(cd_cap() - len);
    cd_read(at, len);
    cd_read(cd_cap() - 1, 2, 2);
  }
  Bytes h = data_in(CD, c10(0xC3, 0, 20, 0, 4), 4);
  CHECK(h.size() == 4 && h[3] == 2, "CD-ROM: XA header mode %d", h.size() == 4 ? h[3] : -1);
  cd_mode(2048, true); cd_read(7, 9);
  cd_mode(512, true);
}

static void reload_test(int *pct) {
  int keep[4]; memcpy(keep, pct, sizeof keep);
  for (int i = 0; i < 3; i++) {
    pct[BYTES] = pct[MUTE] = pct[OLD] = 0; pct[DDR] = 100;
    for (int j = 0; j <= i; j++) transfer(0, false, 16 * j, 1 + i, 0);
    settle(true);
    CHECK(ddr[0] == ddr[1], "no reply in DDR3");
    errs += t->errors; delete t; power();
    for (int j = 0; j < i; j++) transfer(0, false, 16 * j, 1 + i, 0);
    pct[DDR] = 0; pct[MUTE] = 100; img[0].clear(); gen[0]++;
    transfer(0, false, 16 * i, 1 + i, 0);
  }
  memcpy(pct, keep, sizeof keep);
}

// Clocks of a block request, idle to idle, with a Main that takes no time. By
// bytes the time is Main's: 4 clocks a byte is what the board bench has.
static void time_test() {
  dk_lat = 30; dk_pct = 5; sd_slow = 1; mem_slow = 4;
  for (int d = 0; d < 2; d++) for (int w = 0; w < 2; w++) for (u32 n : {1u, 8u}) {
    memset(how_pct, 0, sizeof how_pct); how_pct[d ? DDR : BYTES] = 100;
    transfer(0, false, 0, 8, 0);
    u64 sum = 0, ask = 0, most = 0, at = 0; int cnt = 0; bool idle = true, asked = false;
    watch = [&] {
      if (idle && !t->sd_idle) { at = now; asked = false; }
      if (!asked && !t->sd_idle && (t->sd_rd | t->sd_wr)) { asked = true; ask += now - at; most = std::max(most, now - at); }
      if (!idle && t->sd_idle) { sum += now - at; cnt++; }
      idle = t->sd_idle;
    };
    for (int i = 0; i < 20; i++) transfer(0, w, 100 + 8 * i, n, 0);
    watch = nullptr;
    printf("%s, %s of %u blocks: %.0f clocks to the request (at most %llu), %.0f in all\n", d ? "DDR3" : "bytes", w ? "write" : "read ", n,
           ask / 10.0 / cnt, (unsigned long long)most / 10, sum / 10.0 / cnt);
  }
  // whole commands of 64 blocks: the SCSI side and the image side together
  for (int d = 0; d < 2; d++) for (int w = 0; w < 2; w++) {
    memset(how_pct, 0, sizeof how_pct); how_pct[d ? DDR : BYTES] = 100;
    transfer(0, false, 0, 8, 0);
    u64 t0 = now;
    for (int i = 0; i < 5; i++) transfer(0, w, 1000 + 64 * i, 64, 0);
    printf("%s, %s of 64 blocks: %.0f clocks a command\n", d ? "DDR3" : "bytes", w ? "write" : "read ", (now - t0) / 10.0 / 5);
  }
}

// Main could not read the image: CHECK CONDITION, MEDIUM ERROR, 11h, the
// sense valid with the first block of the failed access; the blocks before
// it are in memory. Main's error flag on a write is not the guest's: the
// write ends GOOD (a real Main never sends one; it keeps the write and tries
// again). The other disk does not see it; the next command is good.
static int n_err_cmds, n_err_mid, n_wr_flags;
static void error_tests(int n) {
  int save[4]; memcpy(save, how_pct, sizeof save);
  for (int c = 0; c < n; c++) {
    // the failing command through DDR3, the rest as the Main does
    how_pct[BYTES] = 0; how_pct[DDR] = 100; how_pct[MUTE] = 0; how_pct[OLD] = 0;
    int l = rnd(2), id = l ? 4 : 0, other = l ? 0 : 4;
    bool w = c & 1;
    u32 nb = 1 + rnd(40), lba = 1000 + rnd(50000);
    u32 bad = lba + rnd(nb);                  // a block of the failed access
    // two reads first: after them the core has a reply through DDR3 and sends a write's data with its request
    for (int i = 0; i < 2; i++) transfer(id, false, 60000 + rnd(1000), 1 + rnd(8), 0);
    while (disk_busy()) tick();
    if (!main_fails(l, w, bad, bad + 1)) continue;
    Cmd k;
    k.drv = any_drv(); k.id = id; k.cdb = rw_cdb(w, lba, nb); k.count = nb * 512; k.off = rnd(4096);
    u32 np = (k.off + k.count + 4095) / 4096;
    for (u32 i = 0; i < np; i++) k.pages.push_back(0x200 + i * 5);
    auto at = [&](u32 i) -> u8 & { u32 o = k.off + i; return mem[k.pages[o >> 12] * 4096 + (o & 4095)]; };
    std::vector<u8> src(k.count), old;
    for (u32 i = 0; i < k.count; i++) at(i) = src[i] = w ? rng() : 0xee;
    for (u32 i = 0; i < k.count; i++) old.push_back(img_byte(l, lba + i / 512, i % 512));
    if (w) { may.l = l; may.lo = lba; may.hi = lba + nb; }
    run(ch0, k);
    may.l = -1;
    while (disk_busy()) tick();
    memcpy(how_pct, save, sizeof save);
    u32 fa = fault_at.at, fn = fault_at.n;
    n_err_cmds++;
    int bad_b = 0;
    if (w) {
      CHECK(k.status == 0 && k.msgs == Bytes{0}, "write %d %u+%u, Main's flag at %u: status %d", id, lba, nb, bad, k.status);
#ifdef REAL_MAIN
      // Main keeps the refused write: reads see it, and the next write is good too
      main_wait(l, 2);
      transfer(id, false, lba, nb, 0);
      transfer(id, true, 60000 + rnd(1000), 1 + rnd(8), 0);
      main_fails_end(l);
      for (u32 i = 0; i < k.count; i++) bad_b += img_file(l, lba + i / 512, i % 512) != src[i];
#else
      // the bench's Main took none of the flagged access
      CHECK(fault_at.left == 0 && fa <= bad && bad < fa + fn && fa >= lba && fa + fn <= lba + nb,
            "flagged access %u+%u for %u+%u at %u", fa, fn, lba, nb, bad);
      main_fails_end(l);
      n_wr_flags++;
      for (u32 i = 0; i < k.count; i++) {
        u32 b = lba + i / 512;
        bad_b += img_byte(l, b, i % 512) != (b >= fa && b < fa + fn ? old[i] : src[i]);
      }
#endif
      CHECK(!bad_b, "write %u+%u flagged at %u+%u: %d bytes wrong", lba, nb, fa, fn, bad_b);
      sense(id, 0, 0);
    } else {
      main_fails_end(l);
      CHECK(k.status == 2 && k.msgs == Bytes{0}, "read %d %u+%u failing at %u: status %d", id, lba, nb, bad, k.status);
      // the failed access holds the block, those before it are in memory
      CHECK(fa <= bad && bad < fa + fn && fa >= lba && fa + fn <= lba + nb, "failed access %u+%u for %u+%u at %u", fa, fn, lba, nb, bad);
      for (u32 i = 0; i < (fa - lba) * 512; i++) bad_b += at(i) != old[i];
      CHECK(!bad_b, "read %u+%u failing at %u+%u: %d bytes wrong", lba, nb, fa, fn, bad_b);
      n_err_mid += fa > lba;
      // the other disk goes on and has no sense; then this one's, with the block
      if (rnd(2)) transfer(other, rnd(2), 2000 + rnd(1000), 1 + rnd(20), 0);
      if (rnd(2)) sense(other, 0, 0);
      sense(id, 3, 0x11, fa);
    }
    // and the same command again is good
    transfer(id, w, lba, nb, 0);
  }
}

int main(int argc, char **argv) {
  setvbuf(stdout, nullptr, _IOLBF, 0);
  Verilated::commandArgs(argc, argv);
  int seed = argc > 1 ? atoi(argv[1]) : 1;
  std::string what = argc > 2 ? argv[2] : "all";
  std::string with = argc > 3 ? argv[3] : "stock";        // the Main there
  if (with == "ddr")   { how_pct[BYTES] = 0;  how_pct[DDR] = 100; }
  if (with == "main") {
#ifdef REAL_MAIN
    real_main = true; img_hook = main_view;
#else
    printf("FAIL built without Main's code\n"); return 1;
#endif
  }
  if (with == "mixed") { how_pct[BYTES] = 8; how_pct[DDR] = 72; how_pct[MUTE] = 10; how_pct[OLD] = 10; }
  if (seed % 3 == 0) { dk_lat = 400; dk_pct = 60; dk_land = 3000; }
  rng.seed(seed);
  Verilated::randReset(2); Verilated::randSeed(seed);
  mem = (u8 *)calloc(1 << 27, 1);
  for (u64 &w : ddr) w = u64(rng()) << 32 | rng();
  power();
  if (what == "busy") {
    busy_error_tests(40);
    printf("%s seed %d busy error, %d errors\n", errs ? "FAIL" : "PASS", seed, errs);
    return errs != 0;
  }
  if (what == "time") { time_test(); return errs != 0; }
  if (what == "errors") {
    if (with == "stock") { printf("FAIL a stock Main has no error replies\n"); return 1; }
    error_tests(24);
    disk_transfers(20);
    errs += t->errors;
    // half of them reads; the bench's Main flags each write, a real Main none
    CHECK(n_err_cmds >= 20 && n_err_replies == (real_main ? n_err_cmds / 2 : n_err_cmds) &&
          n_wr_flags == (real_main ? 0 : n_err_cmds / 2) && n_err_mid > 0,
          "%d commands with an error, %d error replies, %d write flags, %d failing past their first block",
          n_err_cmds, n_err_replies, n_wr_flags, n_err_mid);
    printf("%s seed %d errors, %s Main: %llu clocks, %d commands with an error, %d error replies, %d write flags, %d mid, %d errors\n",
           errs ? "FAIL" : "PASS", seed, with.c_str(), (unsigned long long)now / 10, n_err_cmds, n_err_replies, n_wr_flags, n_err_mid, errs);
    return errs != 0;
  }
  if (what == "cd") {
    cd_tests(24);
    cd_xa_tests();
    cd_audio_tests();
    cd_write_tests();
    errs += t->errors;
    CHECK(n_cd_swaps > 0, "no CD-ROM command stopped by a new disc");
    printf("%s seed %d cd, %s Main: %llu clocks, %d image accesses (%d TOC), %d CD-ROM accesses for reads, %d errors\n",
           errs ? "FAIL" : "PASS", seed, with.c_str(), (unsigned long long)now / 10, sd_ops, n_tocs, cd_rd_ops, errs);
    return errs != 0;
  }
  if (what == "disk") {
    if (with != "stock" && with != "main") { reload_test(how_pct); repeat_tests(10); burst_reset_tests(16); }
    border_tests(40); long_reset_tests(30); abort_tests(16); asked_reset_tests(8); eject_tests(8); swap_tests(24); mo_ua_tests(9); if (!real_main) pending_tests(16); guard_tests(12);
    errs += t->errors;
    if (with != "stock") CHECK(n_how[DDR] > 100 && n_filled > 30, "%d requests through DDR3, %d of them writes", n_how[DDR], n_filled);
    CHECK(n_stopped > 2, "%d commands stopped by a new image", n_stopped);
    CHECK(n_pre_swap > 0, "no new image while a request is written");
    CHECK(n_at_swap == 8, "%d new images as a write's part is complete", n_at_swap);
    if (how_pct[DDR] && !real_main) CHECK(n_post_swap > 0, "no new image after an ack without a reply");
    CHECK(n_mo_ua == 9 && n_mo_gone == 3, "MO medium changes: %d, %d after a reset", n_mo_ua, n_mo_gone);
    if (!real_main) CHECK(n_pend[0] == 8 && n_pend[1] == 8, "new images under a request: %d %d", n_pend[0], n_pend[1]);
    if (with == "mixed") CHECK(n_how[BYTES] > 30 && n_how[MUTE] > 30 && n_how[OLD] > 30, "kinds of Main");
    printf("%s seed %d disk, %s Main: %llu clocks, %d image accesses, %d by bytes, %d through DDR3 (%d writes), %d without a reply, %d with an old one, %d commands stopped by a new image, %d disks held, %d errors\n",
           errs ? "FAIL" : "PASS", seed, with.c_str(), (unsigned long long)now / 10, sd_ops, n_how[BYTES], n_how[DDR], n_filled, n_how[MUTE], n_how[OLD], n_stopped, n_held, errs);
    return errs != 0;
  }
  if (what != "floppy") {
    busy_error_tests(6);
    scsi_tests();
    disk_transfers(60);
    reset_tests(12);
    abort_tests(6);
    restart_test();
    protect_tests();
    disk_transfers(10);
    // 512 KB at an odd offset: all 129 map entries
    if (seed % 2) { transfer(0, false, 1000, 1024, 0, 0, 0xabd); transfer(4, true, 2000, 1024, 0, 0, 0xfff); }
  }
  floppy_tests(what == "floppy" ? 4 : 24);
  ticks(100);
  errs += t->errors;
  if (what != "floppy") CHECK(t->n_sel[0] && t->n_sel[1], "both selection orders: %d %d", t->n_sel[0], t->n_sel[1]);
  printf("%s seed %d %s: %llu clocks, %d SCSI bytes, %d image accesses, selections %d + %d, %d errors\n", errs ? "FAIL" : "PASS", seed, what.c_str(),
         (unsigned long long)now / 10, t->n_bytes, sd_ops, t->n_sel[0], t->n_sel[1], errs);
  return errs != 0;
}
