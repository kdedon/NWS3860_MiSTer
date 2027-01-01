# news_tape: the tape drive against a model
#   make          lint, then the bench with three seeds
#   make faults   the bench must fail on planted faults
ROOT := ../../..
RTL  := $(ROOT)/rtl/news/news_tape.sv
OBJ  := obj_tape
SEEDS ?= 1 2 3 4
CMDS  ?= 3000
# faults.py builds at -O0: much quicker to build, quick enough to fail
VOPT  ?=

all: lint test
lint:
	verilator --lint-only -Wall --top-module news_tape $(RTL)
	@echo PASS lint
$(OBJ)/Vtb_tape: tb_tape.sv $(RTL)
	verilator --binary -j 4 $(VOPT) --timing -Wno-fatal -Wno-lint -Wno-style --top-module tb_tape --Mdir $(OBJ) tb_tape.sv $(RTL) > $(OBJ).log 2>&1 || (tail -30 $(OBJ).log; false)
test: $(OBJ)/Vtb_tape
	@for s in $(SEEDS); do $(OBJ)/Vtb_tape +seed=$$s +cmds=$(CMDS) > $(OBJ)/seed$$s.log 2>&1; grep "^FAIL" $(OBJ)/seed$$s.log | head -5; tail -3 $(OBJ)/seed$$s.log; grep -q "^PASS" $(OBJ)/seed$$s.log || exit 1; done
faults:
	nice -n 15 python3 -B faults.py
clean:
	rm -rf $(OBJ) $(OBJ).log obj_faults
.PHONY: all lint test faults clean
