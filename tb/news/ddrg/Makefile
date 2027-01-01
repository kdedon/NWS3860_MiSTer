# A framework RESET while the DDRAM port is busy, with the real terminator.
#   make        the guard: every client goes on, with the right data
#   make old    no guard: must fail
#   make faults the bench must fail on each planted fault in the guard
ROOT := $(abspath ../../..)
O    ?= obj
SEEDS ?= 1 2 3
N    ?= 300
SRC  = $(ROOT)/sys/f2sdram_safe_terminator.sv $(ROOT)/rtl/news/news_fbscan.sv $(ROOT)/rtl/news/news_sync.sv \
       $(ROOT)/rtl/dec/ddr_arb.sv $(ROOT)/rtl/news/news_ddr_share.sv
GRD ?= $(ROOT)/rtl/news/news_ddr_guard.sv
VF   = --binary --timing -j 2 --timescale 1ns/1ps -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-PROCASSWIRE -Wno-BLKANDNBLK --top-module tb_ddrg

test: $(O)/new/Vtb_ddrg
	@for s in $(SEEDS); do timeout 1200 $< +seed=$$s +n=$(N) > $(O)/log; tail -2 $(O)/log; grep -q '^PASS' $(O)/log || exit 1; done

old: $(O)/old/Vtb_ddrg
	@timeout 1200 $< +seed=1 +n=$(N) > $(O)/log; tail -3 $(O)/log; ! grep -q '^PASS' $(O)/log && grep -q 'stands still' $(O)/log

faults:
	python3 -I mutants.py

lint:
	verilator --lint-only -Wall $(GRD)

$(O)/new/Vtb_ddrg: $(SRC) $(GRD) tb_ddrg.sv
	mkdir -p $(@D); nice verilator $(VF) -DGUARD -Mdir $(@D) $^ > $(@D).log 2>&1 || (tail -30 $(@D).log; false)
$(O)/old/Vtb_ddrg: $(SRC) tb_ddrg.sv
	mkdir -p $(@D); nice verilator $(VF) -Mdir $(@D) $^ > $(@D).log 2>&1 || (tail -30 $(@D).log; false)

clean:
	rm -rf $(O)
.PHONY: test old faults lint clean
