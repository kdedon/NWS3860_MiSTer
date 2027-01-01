// r3kiss: run a bare-metal R3000 test ELF on the reference model and emit a trace.
// Physical map: sysbus.h. RAM size --ram MiB, default 16. A big-endian ELF
// runs the model big-endian.
#include "sysbus.h"
#include <cstdlib>

using namespace r3k;

int main(int argc, char **argv)
{
	const char *elf = nullptr, *trace = nullptr;
	u64 max = 10'000'000; u32 ram_mb = 16;
	Config cfg;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-t") && i + 1 < argc) trace = argv[++i];
		else if (!strcmp(argv[i], "-n") && i + 1 < argc) max = strtoull(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--ram") && i + 1 < argc) ram_mb = strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--cache") && i + 1 < argc) cfg.icache_bytes = cfg.dcache_bytes = strtoul(argv[++i], nullptr, 0) * 1024;
		else if (!strcmp(argv[i], "--icache") && i + 1 < argc) cfg.icache_bytes = strtoul(argv[++i], nullptr, 0) * 1024;
		else if (!strcmp(argv[i], "--dcache") && i + 1 < argc) cfg.dcache_bytes = strtoul(argv[++i], nullptr, 0) * 1024;
		else if (!strcmp(argv[i], "--refill") && i + 1 < argc) cfg.irefill = cfg.drefill = strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--no-load-delay")) cfg.load_delay = false;
		else if (!strcmp(argv[i], "--no-fpu")) cfg.fpu = false;
		else if (!strcmp(argv[i], "--prid") && i + 1 < argc) cfg.prid = strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--fcr0") && i + 1 < argc) cfg.fcr0 = strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "--pws-inval")) cfg.pws_invalidate = true;
		else if (argv[i][0] != '-') elf = argv[i];
		else { fprintf(stderr, "unknown option %s\n", argv[i]); return 3; }
	}
	if (!elf) {
		fprintf(stderr, "usage: r3kiss [-t trace.txt|-] [-n maxsteps] [--ram MiB] [--cache|--icache|--dcache KiB] [--refill words] [--no-load-delay] [--no-fpu] [--prid N] [--fcr0 N] [--pws-inval] test.elf\n");
		return 3;
	}
	SysBus bus(ram_mb << 20);
	if (!bus.load_elf(elf)) return 3;
	bus.caches = (cfg.icache_bytes >> 10) << 16 | (cfg.dcache_bytes >> 10);
	bus.refill = cfg.drefill;
	cfg.big_endian = bus.big_endian;
	bus.cpucfg = u32(cfg.pws_invalidate) | u32(cfg.big_endian) << 1 | 1u << 2 | 4u << 8;   // no read passes a write
	bus.prid = cfg.prid;
	bus.fcr0 = cfg.fcr0;
	Cpu cpu(bus, cfg);
	FILE *tf = trace ? (strcmp(trace, "-") ? fopen(trace, "w") : stdout) : nullptr;
	while (!bus.done && cpu.steps() < max) {
		Retire r = cpu.step();
		bus.tick();
		if (tf) fprintf(tf, "%s\n", r.str().c_str());
	}
	if (tf && tf != stdout) fclose(tf);
	if (!bus.done) { printf("TIMEOUT after %llu steps pc=%08x\n", (unsigned long long)cpu.steps(), cpu.pc()); return 2; }
	if (bus.tohost == 1) { printf("PASS %s (%llu steps)\n", elf, (unsigned long long)cpu.steps()); return 0; }
	printf("FAIL %s code=%u (%llu steps) pc=%08x\n", elf, bus.tohost >> 1, (unsigned long long)cpu.steps(), cpu.pc());
	return 1;
}
