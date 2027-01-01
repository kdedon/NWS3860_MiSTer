# The NWB-512's quarter turn (news_rot512) against a reference turn.
#   make         lint, bench both ways round
#   make faults  the bench must fail on each planted fault
ROOT  := $(abspath ../../..)
RTL   ?= $(ROOT)/rtl
OBJ   ?= obj
SEED  ?= 1
V     := nice verilator --binary --timing --timescale 1ns/1ps -O3 -j 2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
         --x-initial unique --x-assign unique

all: lint run

lint:
	nice verilator --lint-only -Wall --top-module news_rot512 $(RTL)/news/news_rot512.sv
	@echo "PASS lint"

$(OBJ)/Vtb_rot: tb_rot.sv $(RTL)/news/news_rot512.sv
	mkdir -p $(OBJ)
	$(V) --top-module tb_rot --Mdir $(OBJ) $^ > $(OBJ).log 2>&1 || (grep -A3 -E "%Error|error:" $(OBJ).log | head -20; false)

run: $(OBJ)/Vtb_rot
	@nice $< +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) > $(OBJ)/cw.log & \
	 nice $< +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ccw > $(OBJ)/ccw.log; wait
	@cat $(OBJ)/cw.log $(OBJ)/ccw.log; grep -q ^PASS $(OBJ)/cw.log && grep -q ^PASS $(OBJ)/ccw.log

faults:
	python3 -B faults.py

clean:
	rm -rf obj obj.log obj_faults

.PHONY: all lint run faults clean
