# Three heads: the two color boards' memories interleaved for the scaler.
#   make         lint, then run: the NWB-225A and NWB-251 bench through
#                news_cmap and news_fbpal, every DDR3 address against the
#                layout and the 2560-pixel picture and its 512 colors against
#                both models at the end; then ascal: the scaler shows that
#                picture 1:1, each half through its own palette half
#   make faults  each bench must fail on each planted fault
ROOT  := $(abspath ../../..)
RTL   ?= $(ROOT)/rtl
SYS   ?= $(ROOT)/sys
OBJ   ?= obj
FB    := $(ROOT)/tb/news/fb225
Q     := $(ROOT)/tb/news/qpdm
SRC    = $(RTL)/news/news_nwb225.sv $(RTL)/news/news_qpdm.sv $(RTL)/news/news_fbscan.sv $(RTL)/news/news_ramdac.sv \
         $(RTL)/news/news_sync.sv $(RTL)/dec/ddr_arb.sv $(RTL)/news/news_cmap.sv $(RTL)/news/news_fbpal.sv
SEED  ?= 1
TOPS  ?= 1500
QOPS  ?= 300
PY    := python3 -I
VFLAGS := --cc --exe --build -j 2 -O3 --x-initial unique --x-assign unique --assert \
          --top-module tb_three --prefix Vnews_nwb225 -CFLAGS "-O2 -DINTER" -Wno-fatal
GHDL  := ghdl
GF    := --std=08 -fsynopsys -frelaxed

all: lint run ascal

lint:
	verilator --lint-only -Wall --top-module news_cmap $(RTL)/news/news_cmap.sv
	@echo "PASS lint"

$(OBJ)/Vnews_nwb225: $(FB)/tb_main.cpp tb_three.sv $(SRC)
	mkdir -p $(OBJ)
	nice verilator $(VFLAGS) --Mdir $(OBJ) $(abspath bench.vlt) $(SRC) $(abspath tb_three.sv) $(FB)/tb_main.cpp > $(OBJ).log 2>&1 || (tail -40 $(OBJ).log; false)

run: $(OBJ)/Vnews_nwb225
	mkdir -p $(OBJ)/two
	$(PY) $(Q)/gen.py $(SEED) $(QOPS) $(OBJ)/two/q.str $(OBJ)/two/q.init
	$(PY) $(Q)/qpdm_model.py $(OBJ)/two/q.str --init $(OBJ)/two/q.init --mem $(OBJ)/two/q.exp --outw $(OBJ)/two/q.outw > $(OBJ)/two/q.model
	nice $(OBJ)/Vnews_nwb225 +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(TOPS) \
	  +two=$(OBJ)/two/q.str +init2=$(OBJ)/two/q.init +expect2=$(OBJ)/two/q.exp +outw2=$(OBJ)/two/q.outw > $(OBJ)/two/run.log; \
	  r=$$?; tail -5 $(OBJ)/two/run.log; rm -f $(OBJ)/two/q.init $(OBJ)/two/q.exp; [ $$r = 0 ] && grep -q ^PASS $(OBJ)/two/run.log

$(OBJ)/ghdl/work-obj08.cf: tb_ascal_pal.vhd $(SYS)/ascal.vhd
	mkdir -p $(OBJ)/ghdl
	@# o_pshift takes o_off - 1, out of its range when o_off is 0 and then unused; in hardware it wraps
	sed 's/o_pshift<=o_off(0) -1;/o_pshift<=(o_off(0) + 15) MOD 16;/' $(SYS)/ascal.vhd > $(OBJ)/ghdl/ascal.vhd
	grep -q "o_pshift<=(o_off(0) + 15) MOD 16" $(OBJ)/ghdl/ascal.vhd
	cd $(OBJ)/ghdl && $(GHDL) -a $(GF) ascal.vhd > /dev/null 2>&1 && $(GHDL) -a $(GF) $(abspath tb_ascal_pal.vhd) && \
	  $(GHDL) -e $(GF) tb_ascal_pal

# OHRES as sys_top.v sets it
ascal: $(OBJ)/ghdl/work-obj08.cf
	o=$$(sed -n 's/.*\.OHRES(\([0-9]*\)).*/\1/p' $(SYS)/sys_top.v); \
	cd $(OBJ)/ghdl && nice $(GHDL) -r $(GF) tb_ascal_pal -gOHRES=$${o:-2304} --ieee-asserts=disable 2>&1 \
	  > run.log; grep -E "PASS|FAIL|warning|error" run.log | head -12; grep -q ^.*PASS run.log

faults:
	python3 -B faults.py

clean:
	rm -rf obj obj.log obj_faults

.PHONY: all lint run ascal faults clean
