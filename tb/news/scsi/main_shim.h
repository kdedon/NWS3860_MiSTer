// Main's support/news/news_disk.cpp (MAIN= its tree, the bench built with REAL_MAIN) as the bench's Main: its
// SPI and DDR3 calls clock the bench, its file is the bench's image model.
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <time.h>
#include <unistd.h>
#include <dirent.h>
#include <inttypes.h>
#include <mutex>
#include <atomic>
#include <condition_variable>
#include <thread>

// Main runs in a thread of its own, in turns with the bench: it says how many
// clocks to wait, the bench clocks and hands back.
namespace turns {
static std::mutex m;
static std::condition_variable cv;
static bool mains;         // Main's turn
static int wait;
static void clocks(int n) {           // in Main's thread
  std::unique_lock<std::mutex> g(m);
  wait = n > 0 ? n : 1; mains = false; cv.notify_all();
  cv.wait(g, [] { return mains; });
}
static void step() {                  // in the bench's tick, while Main runs
  std::unique_lock<std::mutex> g(m);
  if (--wait > 0) return;
  mains = true; cv.notify_all();
  cv.wait(g, [] { return !mains; });
}
static void start(std::function<void()> job) {
  in_main = true;
  std::unique_lock<std::mutex> g(m);
  mains = true;
  std::thread([job] { job(); std::lock_guard<std::mutex> h(m); in_main = false; mains = false; wait = 1; cv.notify_all(); }).detach();
  cv.wait(g, [] { return !mains; });
}
}

namespace main_io {
static std::recursive_mutex mx;            // the image model: Main's writer thread and the bench
static std::atomic<int> fail_lane(-1);    // its reads of blocks fail_lo-fail_hi fail, or all its writes
static std::atomic<bool> fail_wr;
static std::atomic<u32> fail_lo, fail_hi;
static ssize_t pread_(int fd, void *p, size_t n, off64_t off);
static ssize_t pwrite_(int fd, const void *p, size_t n, off64_t off);
}
#define pread64 main_io::pread_
#define pwrite64 main_io::pwrite_
#define fdatasync(fd) 0
#define posix_fadvise64(a, b, c, d) 0
namespace mainsrc {
#include "support/news/news_disk.cpp"
}
#undef pread64
#undef pwrite64
#undef fdatasync
#undef posix_fadvise64

mainsrc::fileTYPE::fileTYPE() { memset((void *)this, 0, sizeof(*this)); }
mainsrc::fileTYPE::~fileTYPE() {}
namespace mainsrc {
unsigned long GetTimer(unsigned long offset) {
  struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000 + ts.tv_nsec / 1000000 + offset;
}
int menu_present() { return 0; }
void Info(const char *, int, int, int, int) {}
void diskled_on() {}
int user_io_get_width() { return 0; }
uint32_t news_disk_ddr() { return 0x30A00000; }
int news_disk_errors() { return 1; }
int news_cd_slot() { return -1; }          // no CD-ROM slot in the bench
uint64_t news_cdrom_size() { return 0; }
void news_cdrom_read(uint64_t, uint8_t *buf, int sz) { memset(buf, 0, sz); }
void *shmem_map(uint32_t base, uint32_t size) { return base == 0x30A00000 && size == 0x2000 ? (void *)ddr_area() : nullptr; }
static int lane, cmd, words, sd_stat;
void EnableIO() { cmd = -1; words = 0; sd_stat = 0; settle(true); }
void DisableIO() {
  if ((cmd & 0xff) == UIO_SECTOR_RD || (cmd & 0xff) == UIO_SECTOR_WR) {
    if (!words) main_served_ddr(lane, (cmd & 0xff) == UIO_SECTOR_WR);
    turns::clocks(2); t->sd_ack = 0; turns::clocks(3);
  }
  cmd = -1;
}
uint16_t fpga_spi(uint16_t w) {
  if (cmd == -1) {
    cmd = w;
    if ((w & 0xff) == UIO_SECTOR_RD || (w & 0xff) == UIO_SECTOR_WR) {
      lane = w >> 8 & 15; t->sd_ack = 1 << lane; t->sd_buff_addr = 0; turns::clocks(3);
    }
    return 0;
  }
  if ((cmd & 0xff) == UIO_GET_SDSTAT && sd_stat) {
    int l = sd_stat - 1; u32 lba = lanes(t->sd_lba, l);
    if (++words == 2) return lba;
    if (words == 3) return lba >> 16;
  }
  return 0;
}
// as hps_io: the first disk with a request, its block in the next two words
uint16_t spi_uio_cmd_cont(uint16_t c) {
  static int rr;
  EnableIO(); cmd = c; sd_stat = 0;
  for (int k = 0; k < 4; k++) if (int l = (rr + k) % 4; (t->sd_rd | t->sd_wr) >> l & 1) {
    rr = l + 1;
    sd_stat = l + 1;
    return 0x8000 | (t->sd_blk_cnt >> (6 * l) & 63) << 9 | 2 << 6 | l << 2 | (t->sd_wr >> l & 1) << 1 | (t->sd_rd >> l & 1);
  }
  return 0x8000 | 2 << 6;
}
void spi_block_write(const uint8_t *a, int, int n) {
  words = 1;
  for (int i = 0; i < n; i++) {
    t->sd_buff_addr = i; t->sd_buff_dout = a[i]; t->sd_buff_wr = 1; turns::clocks(1); t->sd_buff_wr = 0; if (int k = rnd(3)) turns::clocks(k);
  }
}
void spi_block_read(uint8_t *a, int, int n) {
  words = 1;
  for (int i = 0; i < n; i++) { t->sd_buff_addr = i; turns::clocks(2 + rnd(2)); a[i] = t->sd_buff_din >> (8 * lane); }
}
}

namespace main_io {
static int lane_of(int fd) { for (int l = 0; l < 2; l++) if (mainsrc::slots[l] && mainsrc::slots[l]->fd == fd) return l; return -1; }
static ssize_t pread_(int fd, void *p, size_t n, off64_t off) {
  std::lock_guard<std::recursive_mutex> g(mx);
  int l = lane_of(fd);
  if (l >= 0 && l == fail_lane && !fail_wr && off / 512 < fail_hi && (off + n + 511) / 512 > fail_lo) { errno = EIO; return -1; }
  for (size_t i = 0; i < n; i++) ((u8 *)p)[i] = l < 0 ? 0 : img_file(l, (off + i) / 512, (off + i) % 512);
  return n;
}
static ssize_t pwrite_(int fd, const void *p, size_t n, off64_t off) {
  std::lock_guard<std::recursive_mutex> g(mx);
  int l = lane_of(fd);
  if (l < 0) { printf("Main writes to an unknown file\n"); errs++; return n; }
  if (l == fail_lane && fail_wr) { errno = EIO; return -1; }
  for (size_t i = 0; i < n; i++) img_put(l, (off + i) / 512, (off + i) % 512, ((const u8 *)p)[i]);
  return n;
}
}

// What the guest sees: Main's buffered blocks, then the file.
static u8 main_view(int l, u32 lba, int i) {
  using namespace mainsrc;
  pthread_mutex_lock(&mainsrc::lock);
  slot *s = slots[l];
  u64 o = u64(lba) * 512;
  // the newest run that has the block: a refused run and a later one may share a window
  run *best = nullptr;
  if (s && s->fd >= 0)
    for (int k = 0; k < RUNS; k++) {
      run &r = s->runs[k];
      if (r.state != RUN_FREE && r.window == o / RUN_SIZE && r.used[(o % RUN_SIZE) / BLKSZ] &&
          (!best || (int32_t)(r.seq - best->seq) > 0)) best = &r;
    }
  if (best) {
    u8 v = best->data[o % RUN_SIZE + i];
    pthread_mutex_unlock(&mainsrc::lock);
    return v;
  }
  pthread_mutex_unlock(&mainsrc::lock);
  std::lock_guard<std::recursive_mutex> g(main_io::mx);
  return img_file(l, lba, i);
}

static FILE *main_f[2];
// the image of a disk, or none, as user_io_file_mount gives it to Main
static void main_mount(int l, u64 n) {
  mainsrc::fileTYPE f;
  if (n) { f.filp = fopen("/dev/null", "r+"); f.mode = O_RDWR; f.size = n * 512; strcpy(f.name, l ? "mo" : "hd"); }
  turns::start([&f, l] { mainsrc::news_disk_mount(l, &f); });
  while (in_main) tick();
  if (main_f[l]) fclose(main_f[l]);
  main_f[l] = f.filp;
  f.filp = nullptr;
}
// Main's answer comes while the bench goes on; then sd.st is 0 again
static bool main_service(int l, bool wr, u32 lba, int n) {
  turns::start([=] {
    main_ret = mainsrc::news_disk_service(l, wr ? 2 : 1, lba, n, l << 8);
    CHECK(!(wr && ddr[0] >> 56 == 0xe5), "Main: an error reply to a write at %u", lba);
    if (fault_at.left > 0 && l == fault_at.l && ddr[0] >> 56 == 0xe5) {
      fault_at.left--; fault_at.at = lba; fault_at.n = n / 512; n_err_replies++;
    }
  });
  return true;
}

// Main's refused writes, or its buffered ones, are there; bounded
static int main_held(int l) {
  pthread_mutex_lock(&mainsrc::lock);
  int h = mainsrc::slots[l] ? mainsrc::slots[l]->held ? 2 : mainsrc::slots[l]->pending ? 1 : 0 : -1;
  pthread_mutex_unlock(&mainsrc::lock);
  return h;
}
static void main_wait(int l, int want) {
  int h = 0;
  for (int i = 0; i < 4000 && (h = main_held(l)) != want; i++) { usleep(1000); tick(); }
  CHECK(h == want, "lane %d: Main %d, not %d (refused 2, buffered 1)", l, h, want);
}
// a read fails until main_fails_end; so do all of Main's writes to the image
static bool main_fails(int l, bool wr, u32 lo, u32 hi) {
  main_wait(l, 0);
  // a write gets no error reply
  fault_at.l = l; fault_at.wr = wr; fault_at.left = !wr; fault_at.at = fault_at.n = 0;
  main_io::fail_lo = lo; main_io::fail_hi = hi; main_io::fail_wr = wr; main_io::fail_lane = l;
  return true;
}
static void main_fails_end(int l) {
  CHECK(fault_at.left == 0, "the error was not asked for");
  main_io::fail_lane = -1;
  fault_at.l = -1; fault_at.left = 0;
  main_wait(l, 0);
}
