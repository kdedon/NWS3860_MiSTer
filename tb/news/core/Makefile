# make lint | unit | boot (builds the machine bench) | run
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../../..)
H := $(ROOT)/tb/news/core
include $(H)/sources.mk
# NWS_DATA: directory with roms/ and media/, needed by the machine bench
INC := -I$(ROOT)/rtl/m68k -I$(ROOT)/rtl/m68k/core
MEM := $(ROOT)/rtl/news/n38_mem.sv $(ROOT)/rtl/mem/r3000_bus_ce.sv
V := nice verilator -Wno-fatal -Wno-TIMESCALEMOD $(INC)

lint:
	nice verilator --lint-only -Wall $(INC) --top-module n38_core $(H)/waive.vlt $(NEWS_SRCS)

# Built twice in one directory: the profile of a short run makes the second
# build faster, and is found by the path of its objects.
BOOT_SRCS := $(NEWS_SRCS) $(MEM) $(N)/news_net.sv $(ROOT)/rtl/dec/ddr_arb.sv $(H)/tb_n38.sv $(H)/tb_n38.cpp
# 25 for 80 MB of main memory
MEM_AW ?= 24
VJOBS ?= 2
BOOTFLAGS := -GMEM_AW=$(MEM_AW) --savable --cc --exe --build -j $(VJOBS) -O3 --x-assign fast --x-initial fast --noassert -Wno-WIDTH -Wno-lint \
	-MAKEFLAGS OPT_FAST=-O3 -MAKEFLAGS OPT_SLOW=-O1 -CFLAGS -march=native -LDFLAGS -lz --Mdir $(H)/obj_boot --top-module tb_n38 $(BOOT_SRCS)
GCDA := $(H)/out/gcda
ERRS := grep -E "%Error-|%Error: [^CMm]|: error:"
$(H)/obj_boot/Vtb_n38: $(BOOT_SRCS) $(H)/dmacheck.h $(H)/netpeer.h $(H)/Makefile
	$(if $(NWS_DATA),,$(error set NWS_DATA to the directory with roms/ and media/))
	mkdir -p $(H)/out
	rm -rf $(H)/obj_boot $(GCDA)
	@$(V) -CFLAGS -fprofile-generate=$(GCDA) -LDFLAGS -fprofile-generate \
	  $(BOOTFLAGS) >$(H)/out/prof.log 2>&1 || { $(ERRS) $(H)/out/prof.log; false; }
	cd $(ROOT) && nice $(H)/obj_boot/Vtb_n38 +data=$(NWS_DATA) +fast +clks=2000000 >/dev/null
	rm -rf $(H)/obj_boot
	@$(V) -CFLAGS -fprofile-use=$(GCDA) -CFLAGS -fprofile-correction \
	  $(BOOTFLAGS) >$(H)/out/boot.log 2>&1 || { $(ERRS) $(H)/out/boot.log; false; }
boot: $(H)/obj_boot/Vtb_n38

.PHONY: lint boot

# ---- core with a bus-functional IOP
XT := $(ROOT)/tools/cache/xtools
MIPS := PATH=$(XT)/usr/bin:$$PATH LD_LIBRARY_PATH=$(XT)/usr/lib/x86_64-linux-gnu
BFM_SRCS := $(filter-out %/n38_iop_cpu.sv $(ROOT)/rtl/m68k/%,$(NEWS_SRCS)) $(MEM) $(H)/iop_bfm.sv $(H)/tb_core.sv

$(H)/out/boot.bin: $(H)/boot.S
	mkdir -p $(H)/out
	$(MIPS) mipsel-linux-gnu-gcc-13 -EB -march=r3000 -mabi=32 -mfp32 -mno-abicalls -fno-pic -nostdlib -G0 \
	  -Wl,-Ttext=0xa0c00000,--build-id=none,-z,noexecstack,--no-warn-rwx-segments -o $(H)/out/boot.elf $<
	$(MIPS) mipsel-linux-gnu-objcopy -O binary -j .text $(H)/out/boot.elf $@

$(H)/obj_core/Vtb_core: $(BFM_SRCS) $(H)/swap_checks.svh $(H)/swap_seq.svh
	mkdir -p $(H)/out
	$(V) --binary --timing -j 2 -O3 -Wno-WIDTH -Wno-lint -I$(H) --Mdir $(H)/obj_core --top-module tb_core $(BFM_SRCS) \
	  >$(H)/out/core.log 2>&1 || (grep -E "%Error|error:" $(H)/out/core.log; false)
core: $(H)/obj_core/Vtb_core $(H)/out/boot.bin
	nice $< +prog=$(H)/out/boot.bin
.PHONY: core

$(H)/obj_units/Vtb_units: $(N)/news_hid.sv $(N)/news_rtc62421.sv $(H)/tb_units.sv $(H)/news_hid_keys_tb.svh
	mkdir -p $(H)/out
	$(V) --binary --timing -j 2 -Wno-WIDTH -Wno-lint --Mdir $(H)/obj_units -I$(H) --top-module tb_units $(filter %.sv,$^) \
	  >$(H)/out/units.log 2>&1 || (grep -E "%Error|error:" $(H)/out/units.log; false)
units: $(H)/obj_units/Vtb_units
	$<

# the monitor to its prompt, with the serial text checked
prompt:
	$(H)/prompt.sh
.PHONY: units prompt
