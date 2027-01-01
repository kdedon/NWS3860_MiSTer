# NWB-225A with NWB-280 against an independent pixel model.
#   make         lint, build, raster operations and scan-out, then two
#   make two     the NWB-225A and the NWB-251 at once: a QPDM stream against
#                the QPDM model beside the NWB-225A's operations, the picture
#                of one board then the other
#   make faults  the bench must fail on each planted fault
ROOT  := $(abspath ../../..)
RTL   ?= $(ROOT)/rtl
OBJ   ?= obj
SRC    = $(RTL)/news/news_nwb225.sv $(RTL)/news/news_qpdm.sv $(RTL)/news/news_fbscan.sv $(RTL)/news/news_ramdac.sv $(RTL)/news/news_sync.sv \
         $(RTL)/dec/ddr_arb.sv
SEED  ?= 1
OPS   ?= 6000
TOPS  ?= 1500
QOPS  ?= 300
PY    := python3 -I
Q     := $(ROOT)/tb/news/qpdm
VFLAGS := --cc --exe --build -j 2 -O3 --x-initial unique --x-assign unique --assert \
          --top-module news_nwb225 -CFLAGS "-O2" -Wno-fatal

all: lint run two

lint:
	verilator --lint-only -Wall --top-module news_nwb225 lint.vlt $(SRC)

$(OBJ)/Vnews_nwb225: tb_main.cpp $(SRC)
	mkdir -p $(OBJ)
	nice verilator $(VFLAGS) --Mdir $(OBJ) $(abspath bench.vlt) $(SRC) $(abspath tb_main.cpp) > $(OBJ).log 2>&1 || (tail -40 $(OBJ).log; false)

run: $(OBJ)/Vnews_nwb225
	nice $(OBJ)/Vnews_nwb225 +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(OPS)

two: $(OBJ)/Vnews_nwb225
	mkdir -p $(OBJ)/two
	$(PY) $(Q)/gen.py $(SEED) $(QOPS) $(OBJ)/two/q.str $(OBJ)/two/q.init
	$(PY) $(Q)/qpdm_model.py $(OBJ)/two/q.str --init $(OBJ)/two/q.init --mem $(OBJ)/two/q.exp --outw $(OBJ)/two/q.outw > $(OBJ)/two/q.model
	nice $(OBJ)/Vnews_nwb225 +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(TOPS) \
	  +two=$(OBJ)/two/q.str +init2=$(OBJ)/two/q.init +expect2=$(OBJ)/two/q.exp +outw2=$(OBJ)/two/q.outw > $(OBJ)/two/run.log; \
	  r=$$?; tail -4 $(OBJ)/two/run.log; rm -f $(OBJ)/two/q.init $(OBJ)/two/q.exp; [ $$r = 0 ] && grep -q ^PASS $(OBJ)/two/run.log

faults:
	python3 -B faults.py

clean:
	rm -rf obj obj.log obj_faults

.PHONY: all lint run two faults clean
