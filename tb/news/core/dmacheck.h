// Checks the data of every SCSI read and write of disk 0, from end to end.
// Read:  the memory at the programmed addresses, shortly after the last
//        byte, against the image with the blocks written so far.
// Write: the blocks that reached the disk against the memory as fetched.
// Every memory access of the DMAC must be at the next programmed address.
// One line for each command in +dma=FILE:
//   time_us op lba blocks bytes crc32 first_address ok|BAD|-
#pragma once
#include "Vtb_n38___024root.h"
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>
#include <zlib.h>

class DmaCheck {
#define SC(x) r.tb_n38__DOT__u_core__DOT__g_scsi__BRA__0__KET____DOT__u_scsi__DOT__##x
#define DM(x) r.tb_n38__DOT__u_core__DOT__g_scsi__BRA__0__KET____DOT__u_dmac__DOT__##x
#define DO(x) r.tb_n38__DOT__u_core__DOT____Vcellout__g_scsi__BRA__0__KET____DOT__u_dmac__##x
#define DI(x) r.tb_n38__DOT__u_core__DOT____Vcellinp__g_scsi__BRA__0__KET____DOT__u_dmac__##x
  Vtb_n38___024root& r;
  FILE *log, *img[2];                  // disks at SCSI ID 0 and 4
  bool ack_q = true, en_q = true, in_cdb = false, known = false;
  std::vector<uint8_t> cdb, sent;      // sent: fetched from memory
  std::vector<uint32_t> at;            // programmed address of every byte
  unsigned sel = 1, id = 0;            // ID bit on the bus at the last selection
  uint32_t lba = 0, blocks = 0, base = 0;
  uint64_t t0 = 0, due = 0;

  uint8_t ram(uint32_t a) { return r.tb_n38__DOT__mem[(a >> 2) & 0xffffff] >> (8 * (3 - (a & 3))); }
  uint8_t disk(uint64_t a) {
    const unsigned k = id == 4;
    const uint64_t key = uint64_t(k) << 34 | a;
    if (r.tb_n38__DOT__wrote.exists(key)) return r.tb_n38__DOT__wrote.at(key);
    return !img[k] || fseek(img[k], (long)a, SEEK_SET) ? 0 : (uint8_t)fgetc(img[k]);
  }
  void bad(const char* what, uint64_t a, unsigned got, unsigned want, uint64_t n) {
    if (errors++ < 20)
      printf("FAIL dma [%lu us] id %u op %02x lba %u x %u: %s %lx is %x, expected %x\n",
             (unsigned long)(n / 100), id, cdb.empty() ? 0 : cdb[0], lba, blocks, what, (unsigned long)a, got, want);
  }
  bool rd() const { return known && (cdb[0] == 0x28 || cdb[0] == 0x08); }
  bool wr() const { return known && (cdb[0] == 0x2A || cdb[0] == 0x0A); }

  void finish(uint64_t n) {
    due = 0;
    if (!known) return;
    const size_t len = size_t(blocks) * 512;
    const unsigned before = errors;
    std::vector<uint8_t> d;
    if (rd() || wr()) {
      const std::vector<uint32_t>& a = at;
      // the last block may be programmed short: zeros fill it on the disk, its rest is not stored
      const size_t end = rd() ? a.size() : sent.size();
      if (end != a.size() || end + 511 < len) bad("byte count", 0, end, len, n);
      else for (size_t i = 0; i < len && (i < end || wr()); i++) {
        const uint8_t got = rd() ? ram(a[i]) : disk(uint64_t(lba) * 512 + i);
        const uint8_t want = rd() ? disk(uint64_t(lba) * 512 + i) : i < end ? sent[i] : 0;
        d.push_back(got);
        if (got != want) { bad(rd() ? "memory" : "disk byte", rd() ? a[i] : uint64_t(lba) * 512 + i, got, want, n); break; }
      }
      (rd() ? reads : writes)++; bytes += len;
    }
    if (log) {
      fprintf(log, "%lu %02x %u %u %zu %08lx %07x %s id%u\n", (unsigned long)(t0 / 100), cdb[0], lba, blocks, d.size(),
              crc32(0, d.data(), d.size()), at.empty() ? 0 : at[0], errors != before ? "BAD" : rd() || wr() ? "ok" : "-", id);
      fflush(log);
    }
    known = false;
  }

 public:
  unsigned errors = 0, reads = 0, writes = 0; uint64_t bytes = 0;
  DmaCheck(Vtb_n38___024root& root, const std::string& hd, const std::string& mo, const std::string& out)
      : r(root), log(fopen(out.c_str(), "w")), img{fopen(hd.c_str(), "rb"), fopen(mo.c_str(), "rb")} {
    if (!img[0]) { printf("FAIL dma: no image %s\n", hd.c_str()); errors++; }
  }
  // before every rising clock edge
  void clock(uint64_t n) {
    if (due && n >= due) finish(n);
    if (SC(c_sel) && (SC(odr) & 0x7F)) sel = SC(odr) & 0x7F;
    const bool ack = SC(c_ack);
    if (ack && !ack_q && (SC(tcr) & 7) == 2) {                 // a command byte
      if (!in_cdb) { finish(n); cdb.clear(); at.clear(); sent.clear(); base = 0; t0 = n; in_cdb = true; id = __builtin_ctz(sel); }
      cdb.push_back(SC(odr));
      const size_t size = cdb[0] < 0x20 ? 6 : cdb[0] < 0x60 ? 10 : 12;
      if (cdb.size() == size) {
        in_cdb = false; known = true;
        if (size == 6) { lba = (cdb[1] & 31) << 16 | cdb[2] << 8 | cdb[3]; blocks = cdb[4] ? cdb[4] : 256; }
        else { lba = uint32_t(cdb[2]) << 24 | cdb[3] << 16 | cdb[4] << 8 | cdb[5]; blocks = cdb[7] << 8 | cdb[8]; }
      }
    }
    ack_q = ack;

    const bool en = DM(en);
    if (en && !en_q && known) {                                // programmed and started
      at.resize(base);
      for (uint32_t k = 0; k < DM(count); k++) {
        const uint32_t o = DM(offs) + k;
        at.push_back(uint32_t(DM(map)[(DM(tag) + (o >> 12)) & 255]) << 12 | (o & 4095));
      }
      if (wr()) base = sent.size();
    }
    en_q = en;

    if (known && DO(m_req) && DI(m_ack)) {
      const uint32_t a = uint32_t(DO(m_addr)) << 2;
      if (DO(m_we)) {
        for (int i = 0; i < 4; i++) if (DM(have) >> (3 - i) & 1) {
          if (base >= at.size() || at[base] != a + i) bad("address", base, a + i, base < at.size() ? at[base] : 0, n);
          base++;
        }
        if (rd() && base == at.size() && base + 511 >= blocks * 512) due = n + 1500;
      } else if (wr()) {
        while (sent.size() < at.size() && (at[sent.size()] & ~3u) == a) sent.push_back(ram(at[sent.size()]));
      }
    }
  }
  bool done(uint64_t n) {
    const size_t len = size_t(blocks) * 512;                   // the last command may be cut off
    if (!in_cdb && !(rd() && (due || base + 511 < len)) && !(wr() && sent.size() + 511 < len)) finish(n);
    if (reads + writes == 0) { printf("FAIL dma: no transfer seen\n"); errors++; }
    else printf("%s dma: %u reads, %u writes, %lu bytes, %u errors\n", errors ? "FAIL" : "PASS", reads, writes,
                (unsigned long)bytes, errors);
    return errors == 0;
  }
#undef SC
#undef DM
#undef DO
#undef DI
};
