# Verilator bench for the R3000 with the R3010 (top r3000_r3010).
#   make            build obj/Vr3000_cpu (lockstep bench, links r3kiss)
#   make ICB=12 DCB=12 WB=6   4 KiB caches, 6-deep write buffer, in obj_12_12_6
#   make RF=4       4-word block refill, in obj_16_16_4_r4
#   make DCB=17 DCMIN=16   D-cache 128 KiB built, 64 KiB selectable (--dcache-bits), in obj_16_17_4_m16_16
#   make BE=1       big-endian CPU (tests from tests/cpu/out_eb), in obj*_be
#   make FPI=3      the FPU on Int3, in obj*_fpi3
#   make sys        the same CPU with RAM on the SDRAM path (top tb_sys), in obj_sys*
#   make lint       verilator -Wall on rtl/cpu and rtl/fpu
#   make gate       phase gate (gate.sh)
ROOT  := $(abspath ../..)
include $(ROOT)/rtl/cpu/sources.mk
include $(ROOT)/rtl/fpu/sources.mk
SRCS  := $(CPU_SRCS) $(FPU_SV) $(ROOT)/rtl/cpu/r3000_r3010.sv
ISS   := $(ROOT)/tools/iss
SF    := $(ROOT)/tools/cache/softfloat
SFLIB := $(SF)/build/Linux-x86_64-GCC/softfloat.a
ICB   ?= 16
DCB   ?= 16
WB    ?= 4
RF    ?= 1
ICMIN ?= $(ICB)
DCMIN ?= $(DCB)
BE    ?= 0
FPI   ?= 5
MSUF  := $(if $(filter $(ICB)_$(DCB),$(ICMIN)_$(DCMIN)),,_m$(ICMIN)_$(DCMIN))$(if $(filter 1,$(BE)),_be)$(if $(filter-out 5,$(FPI)),_fpi$(FPI))
OBJ   := $(if $(filter 16_16_4_1,$(ICB)_$(DCB)_$(WB)_$(RF)),obj,obj_$(ICB)_$(DCB)_$(WB)$(if $(filter-out 1,$(RF)),_r$(RF)))$(MSUF)
MODEF := -GICACHE_MIN_BITS=$(ICMIN) -GDCACHE_MIN_BITS=$(DCMIN) -GBIG_ENDIAN=1\'b$(BE) -GFPU_INT=$(FPI)
VFLAGS := -Wall --x-assign unique --x-initial unique -O3 --top-module r3000_r3010 --prefix Vr3000_cpu \
	-GICACHE_BITS=$(ICB) -GDCACHE_BITS=$(DCB) -GWB_DEPTH=$(WB) -GIREFILL=$(RF) -GDREFILL=$(RF) $(MODEF) \
	-CFLAGS "-O2 -std=c++17 -I$(ISS) -I$(SF)/source/include -DICACHE_BITS=$(ICB) -DDCACHE_BITS=$(DCB) -DREFILL_WORDS=$(RF) \
	  -DWB_DEPTH=$(WB) -DICACHE_MIN_BITS=$(ICMIN) -DDCACHE_MIN_BITS=$(DCMIN) -DTB_BIG_ENDIAN=$(BE) -DTB_FPU_INT=$(FPI)" \
	-LDFLAGS "$(SFLIB)"
TB    := tb_main.cpp aorand.cpp $(ISS)/r3k_iss.cpp

$(OBJ)/Vr3000_cpu: $(SRCS) $(TB) lint.vlt aorand.h $(ISS)/r3k_iss.h $(ISS)/sysbus.h
	verilator --cc --exe --build -j 4 $(VFLAGS) lint.vlt --Mdir $(OBJ) -o Vr3000_cpu $(SRCS) $(TB) >$(OBJ).log 2>&1 || (tail -30 $(OBJ).log; false)

# SDRAM path: clock-enable port, adaptor, controller (patched for simulation), models
SDRAM_SIM := $(abspath obj_gen)/sdram.sv
SYS_SRCS := $(SRCS) $(ROOT)/rtl/cpu/r3000_throttle.sv $(ROOT)/rtl/mem/r3000_bus_ce.sv $(ROOT)/rtl/mem/r3000_sdram.sv \
	$(SDRAM_SIM) $(ROOT)/tb/common/altddio_out.sv $(ROOT)/tb/common/sdram_model.sv tb_sys.sv
SYS_OBJ := obj_sys$(if $(filter-out 1,$(RF)),_r$(RF))
SYS_VFLAGS := --timing --timescale 1ns/1ps -Wno-fatal -Wno-lint -Wno-style --x-assign unique --x-initial unique -O3 \
	--top-module tb_sys --prefix Vr3000_cpu -GIREFILL=$(RF) -GDREFILL=$(RF) +define+SDRAM_MODEL_DPI \
	-CFLAGS "-O2 -std=c++17 -I$(ISS) -I$(SF)/source/include -DREFILL_WORDS=$(RF) -DTB_SYS" \
	-LDFLAGS "$(SFLIB)"

$(SDRAM_SIM): $(ROOT)/rtl/vendor/sdram/sdram.sv $(ROOT)/tb/common/sdram_sim.patch
	mkdir -p $(dir $@)
	patch -s -o $@.tmp $< $(ROOT)/tb/common/sdram_sim.patch
	mv $@.tmp $@

sys: $(SYS_OBJ)/Vr3000_cpu

$(SYS_OBJ)/Vr3000_cpu: $(SYS_SRCS) $(TB) aorand.h $(ISS)/r3k_iss.h $(ISS)/sysbus.h
	verilator --cc --exe --build -j 4 $(SYS_VFLAGS) --Mdir $(SYS_OBJ) -o Vr3000_cpu $(SYS_SRCS) $(TB) >$(SYS_OBJ).log 2>&1 || (tail -30 $(SYS_OBJ).log; false)

lint:
	verilator --lint-only -Wall --top-module r3000_r3010 -GICACHE_BITS=$(ICB) -GDCACHE_BITS=$(DCB) -GWB_DEPTH=$(WB) \
	  -GIREFILL=$(RF) -GDREFILL=$(RF) $(MODEF) lint.vlt $(SRCS)

gate: $(OBJ)/Vr3000_cpu
	./gate.sh

clean:
	rm -rf obj obj.log obj_* out

.PHONY: lint gate clean sys
