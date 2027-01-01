# r3000_sdram and the vendored SDRAM controller against two timing-checking
# SDRAM models (the 128 MB module).
#   make            build and run
#   make lint       verilator -Wall on the adaptor and the clock bridge
#   make clean
# The controller is simulated from a patched copy (sdram_sim.patch): its
# procedurally driven inout becomes an output and an enable register, as
# Quartus builds it, and two initialised variables leave the always block.
ROOT  := $(abspath ../..)
OBJ   := obj
SIM   := $(OBJ)/sdram/sdram.sv
SRCS  := $(SIM) $(ROOT)/rtl/mem/r3000_sdram.sv $(ROOT)/tb/common/altddio_out.sv \
         $(ROOT)/tb/common/sdram_model.sv tb_sdram.sv
VFLAGS := --binary --timing --timescale 1ns/1ps -j 4 --top-module tb_sdram \
          --x-initial unique --x-assign unique -Wno-fatal -Wno-lint -Wno-style

all: run

$(SIM): $(ROOT)/rtl/vendor/sdram/sdram.sv $(ROOT)/tb/common/sdram_sim.patch
	mkdir -p $(dir $@)
	patch -s -o $(abspath $@).tmp $< $(ROOT)/tb/common/sdram_sim.patch
	mv $@.tmp $@

$(OBJ)/Vtb_sdram: $(SRCS)
	verilator $(VFLAGS) --Mdir $(OBJ) $(SRCS) > $(OBJ)/build.log 2>&1 || (tail -30 $(OBJ)/build.log; false)

run: $(OBJ)/Vtb_sdram
	./$(OBJ)/Vtb_sdram +verilator+rand+reset+2 +verilator+seed+7

lint: $(SIM)
	verilator --lint-only -Wall --top-module r3000_sdram lint.vlt $(ROOT)/rtl/mem/r3000_sdram.sv \
	  $(SIM) $(ROOT)/tb/common/altddio_out.sv
	verilator --lint-only -Wall --top-module r3000_bus_ce $(ROOT)/rtl/mem/r3000_bus_ce.sv

clean:
	rm -rf $(OBJ)

.PHONY: all run lint clean
