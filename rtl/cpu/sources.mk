CPU_SRCS := $(addprefix $(dir $(lastword $(MAKEFILE_LIST))), \
	r3000_pkg.sv r3000_decode.sv r3000_regfile.sv r3000_alu.sv r3000_shift.sv \
	r3000_mem.sv r3000_muldiv.sv r3000_cp0.sv ce_ram.sv ce_lutram.sv r3000_mmu.sv r3000_cache.sv r3000_caches.sv r3000_wbuf.sv \
	r3000_biu.sv r3000_cpu.sv)
