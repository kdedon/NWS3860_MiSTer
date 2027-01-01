// Physical map shared by r3kiss and the Verilator testbench:
//   0x00000000  RAM
//   0x1f800000  1 MiB bus-error window: every access returns a bus error
//   0x1fa00008  2 words that return bus errors (inside a refill block)
//   0x1fc00000  256 KiB boot ROM (reset vector 0xbfc00000), read-only
//   0x1ff00000  test device:
//                 +0x0 TOHOST   w: 1 = PASS, (code<<1)|1 = FAIL code
//                 +0x4 PUTC     w: byte to stdout
//                 +0x8 IRQSET   w: OR into Int5..0 lines
//                 +0xc IRQCLR   w: clear Int5..0 lines
//                 +0x10 IRQDLY  w: OR [5:0] into the lines after [15:8] ticks
//                 +0x14 CACHES  r: I-cache KiB << 16 | D-cache KiB
//                 +0x18 WBERR   r: writes that got a bus error
//                 +0x1c MARK    w: counts writes (bench measurement windows)
//                 +0x20 REFILL  r: refill block, words
//                 +0x24 CPUCFG  r: bit 0 partial stores invalidate, bit 1
//                                  big-endian, bit 2 reads wait for every
//                                  queued write, [11:8] write-buffer depth
//                 +0x28 PRID    r: PRId the CPU should report
//                 +0x2c FCR0    r: FCR0 the FPU should report
//                 +0x30 RDPASS  r: reads that went ahead of a queued write
//                                  (counted by the bench; 0 in r3kiss)
// RAM and ROM hold each word with lane i (data bits 8i+7..8i) at byte i;
// a big-endian ELF's byte at address a is stored at a ^ 3.
#pragma once
#include "r3k_iss.h"
#include <cstddef>
#include <cstring>
#include <elf.h>
#include <vector>

namespace r3k {

struct SysBus : Bus {
	std::vector<u8> ram, rom;
	u8 lines = 0, dly_lines = 0;
	u32 dly = 0;
	u32 caches = 0, wberr = 0, marks = 0, refill = 1, cpucfg = 0, prid = 0, fcr0 = 0;
	u32 rdpass = 0, rdpass_rd = 0;   // RDPASS, and the value last read
	bool done = false; u32 tohost = 0;
	bool big_endian = false;   // the last ELF loaded was big-endian
	static constexpr u32 ROM_BASE = 0x1fc00000, ROM_SIZE = 256 * 1024;
	static constexpr u32 BERR_BASE = 0x1f800000, BERR_SIZE = 0x100000;
	static constexpr u32 BERR2 = 0x1fa00008, BERR2_SIZE = 8;
	static constexpr u32 TDEV = 0x1ff00000;

	explicit SysBus(u32 ram_bytes) : ram(ram_bytes, 0), rom(ROM_SIZE, 0xff) {}

	bool read32(u32 pa, u32 &d, bool) override {
		if (pa < ram.size()) { memcpy(&d, &ram[pa], 4); return true; }
		if (pa - ROM_BASE < ROM_SIZE) { memcpy(&d, &rom[pa - ROM_BASE], 4); return true; }
		if (pa - BERR_BASE < BERR_SIZE || pa - BERR2 < BERR2_SIZE) return false;
		if (pa - TDEV < 0x34) {
			if (pa == TDEV + 48) rdpass_rd = rdpass;
			d = pa == TDEV + 8 ? lines : pa == TDEV + 20 ? caches : pa == TDEV + 24 ? wberr : pa == TDEV + 32 ? refill :
			    pa == TDEV + 36 ? cpucfg : pa == TDEV + 40 ? prid : pa == TDEV + 44 ? fcr0 : pa == TDEV + 48 ? rdpass : 0;
			return true;
		}
		d = 0; return true;   // open bus reads zero
	}
	bool write32(u32 pa, u32 d, u8 be) override {
		if (pa < ram.size()) {
			for (int i = 0; i < 4; i++) if (be & (1 << i)) ram[pa + i] = u8(d >> (8 * i));
			return true;
		}
		if (pa - BERR_BASE < BERR_SIZE || pa - BERR2 < BERR2_SIZE) { wberr++; return false; }
		if (pa == TDEV && be == 0xf) { done = true; tohost = d; }
		else if (pa == TDEV + 4) { putchar(int(d & 0xff)); fflush(stdout); }
		else if (pa == TDEV + 8) lines |= d & 0x3f;
		else if (pa == TDEV + 12) lines &= ~d;
		else if (pa == TDEV + 28) marks++;
		else if (pa == TDEV + 16) { dly_lines = d & 0x3f; dly = (d >> 8) & 0xff; if (!dly) lines |= dly_lines; }
		return true;
	}
	// One tick: a cycle on the bench, an instruction in the ISS runner.
	void tick() { if (dly && !--dly) lines |= dly_lines; }
	u8 irq_lines() override { return lines; }

	bool load_elf(const char *path) {
		FILE *f = fopen(path, "rb");
		if (!f) { perror(path); return false; }
		std::vector<u8> b;
		u8 buf[65536]; size_t n;
		while ((n = fread(buf, 1, sizeof buf, f)) > 0) b.insert(b.end(), buf, buf + n);
		fclose(f);
		if (b.size() < sizeof(Elf32_Ehdr) || memcmp(b.data(), ELFMAG, SELFMAG)) { fprintf(stderr, "not ELF\n"); return false; }
		big_endian = b[EI_DATA] == ELFDATA2MSB;
		auto rd = [&](size_t off, int n) {
			u32 v = 0;
			for (int k = 0; k < n; k++) v |= u32(b[off + k]) << (8 * (big_endian ? n - 1 - k : k));
			return v;
		};
		if (rd(offsetof(Elf32_Ehdr, e_machine), 2) != EM_MIPS || (b[EI_DATA] != ELFDATA2LSB && !big_endian)) {
			fprintf(stderr, "need a 32-bit MIPS ELF\n"); return false;
		}
		u32 const phoff = rd(offsetof(Elf32_Ehdr, e_phoff), 4), phentsize = rd(offsetof(Elf32_Ehdr, e_phentsize), 2);
		u32 const phnum = rd(offsetof(Elf32_Ehdr, e_phnum), 2), sw = big_endian ? 3 : 0;
		for (u32 i = 0; i < phnum; i++) {
			size_t const ph = phoff + i * phentsize;
			if (rd(ph + offsetof(Elf32_Phdr, p_type), 4) != PT_LOAD) continue;
			u32 const pa = rd(ph + offsetof(Elf32_Phdr, p_paddr), 4) & 0x1fffffff;
			u32 const off = rd(ph + offsetof(Elf32_Phdr, p_offset), 4);
			u32 const filesz = rd(ph + offsetof(Elf32_Phdr, p_filesz), 4), memsz = rd(ph + offsetof(Elf32_Phdr, p_memsz), 4);
			for (u32 j = 0; j < memsz; j++) {
				u8 v = j < filesz ? b[off + j] : 0;
				u32 a = (pa + j) ^ sw;
				if (a < ram.size()) ram[a] = v;
				else if (a - ROM_BASE < ROM_SIZE) rom[a - ROM_BASE] = v;
				else { fprintf(stderr, "segment outside memory at %08x\n", a); return false; }
			}
		}
		return true;
	}
};

} // namespace r3k
