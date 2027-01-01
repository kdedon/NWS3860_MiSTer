# The second display's parts: the NWB-512's copy into DDR3, the raster in
# core clocks, the boards' memory port, the scaler's settings, the DDR3
# masters with the copy, the scaler's palette, the change of board.
#   make         lint, bench
#   make faults  the bench must fail on each planted fault
ROOT  := $(abspath ../../..)
RTL   ?= $(ROOT)/rtl
OBJ   ?= obj
SRC    = $(addprefix $(RTL)/news/,news_monofb.sv news_vtiming.sv news_fgshare.sv news_fbsel.sv news_ddr_share.sv news_swap.sv news_fbpal.sv news_cswap.sv)
SEED  ?= 1
V     := nice verilator --binary --timing --timescale 1ns/1ps -O3 -j 2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
         --x-initial unique --x-assign unique

all: lint run

lint:
	nice verilator --lint-only -Wall --top-module news_monofb $(RTL)/news/news_monofb.sv
	nice verilator --lint-only -Wall --top-module news_vtiming $(RTL)/news/news_vtiming.sv
	nice verilator --lint-only -Wall --top-module news_fgshare $(RTL)/news/news_fgshare.sv
	nice verilator --lint-only -Wall --top-module news_fbsel $(RTL)/news/news_fbsel.sv
	nice verilator --lint-only -Wall --top-module news_swap $(RTL)/news/news_swap.sv
	nice verilator --lint-only -Wall --top-module news_fbpal $(RTL)/news/news_fbpal.sv
	nice verilator --lint-only -Wall --top-module news_cswap $(RTL)/news/news_cswap.sv
	@echo "PASS lint"

$(OBJ)/Vtb_dual: tb_dual.sv $(SRC)
	mkdir -p $(OBJ)
	$(V) --top-module tb_dual --Mdir $(OBJ) $^ > $(OBJ).log 2>&1 || (grep -A3 -E "%Error|error:" $(OBJ).log | head -20; false)

run: $(OBJ)/Vtb_dual
	@nice $< +verilator+rand+reset+2 +verilator+seed+$(SEED) | tee $(OBJ)/run.log | grep -vE "^\s+.*pixel" | tail -30; grep -q ^PASS $(OBJ)/run.log

faults:
	python3 -B faults.py

clean:
	rm -rf obj obj.log obj_faults

.PHONY: all lint run faults clean
