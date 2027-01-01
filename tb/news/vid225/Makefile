# Picture path of the NWB-225A, from DDR3 to the RAMDAC, with a test picture.
#   make         lint, whole frames with random waits, long stalls, the raster held, the pixel PLL's setting
#   make faults  the bench must fail on each planted fault
#   make image   obj/picture.png
ROOT := $(abspath ../../..)
OBJ  ?= obj
RTL  ?= $(ROOT)/rtl
SRC   = $(RTL)/news/news_sync.sv $(RTL)/dec/ddr_arb.sv $(RTL)/news/news_fbscan.sv $(RTL)/news/news_ramdac.sv \
        vid225_test.sv
VFLAGS := --binary --timing -O3 -j 2 --x-initial unique --x-assign unique --assert -Wno-fatal -Wno-lint -Wno-style

all: lint run pixclk

lint:
	python3 check_pll.py $(RTL)/pll/pll_vid.v $(ROOT)/sys/pll_hdmi/pll_hdmi_0002.v $(RTL)/news/news_fbscan.sv
	verilator --lint-only -Wall --top-module vid225_test lint.vlt $(SRC)
	verilator --lint-only -Wall --top-module news_pixclk lint.vlt $(RTL)/news/news_sync.sv $(RTL)/news/news_pixclk.sv
	mkdir -p $(OBJ); echo '`define BUILD_DATE "000000"' > $(OBJ)/build_id.v
	verilator --lint-only -Wall -Wno-PINCONNECTEMPTY -Wno-PINMISSING -Wno-UNUSEDSIGNAL -Wno-DECLFILENAME -Wno-TIMESCALEMOD \
	  -Wno-PROCASSWIRE -Wno-BLKANDNBLK -Wno-UNOPTFLAT --timescale 1ns/1ps --bbox-unsup --top-module emu -I$(ROOT) -I$(OBJ) \
	  $(ROOT)/tb/news/shell/lint.vlt $(ROOT)/sys/hps_io.sv $(ROOT)/sys/video_freak.sv $(ROOT)/sys/math.sv emu_stubs.sv \
	  $(SRC) $(RTL)/news/news_pixclk.sv emu_top.sv
	@echo "PASS lint"

$(OBJ)/Vtb_vid225: tb_vid225.sv $(SRC)
	mkdir -p $(OBJ)
	nice verilator $(VFLAGS) --top-module tb_vid225 --Mdir $(OBJ) $(SRC) tb_vid225.sv > $(OBJ)/build.log 2>&1 || (tail -30 $(OBJ)/build.log; false)

run: $(OBJ)/Vtb_vid225
	nice $(OBJ)/Vtb_vid225 +verilator+rand+reset+2 +seed=1 +frames=3 | tee $(OBJ)/run1.log; grep -q ^PASS $(OBJ)/run1.log
	nice $(OBJ)/Vtb_vid225 +verilator+rand+reset+2 +seed=2 +frames=3 +stall=1 | tee $(OBJ)/run2.log; grep -q ^PASS $(OBJ)/run2.log
	nice $(OBJ)/Vtb_vid225 +verilator+rand+reset+2 +seed=3 +frames=2 +park=6 | tee $(OBJ)/run3.log; grep -q ^PASS $(OBJ)/run3.log

image: $(OBJ)/Vtb_vid225
	nice $(OBJ)/Vtb_vid225 +verilator+rand+reset+2 +frames=1 +image=$(OBJ)/picture.ppm | grep ^PASS
	python3 ppm2png.py $(OBJ)/picture.ppm $(OBJ)/picture.png

pixclk:
	mkdir -p $(OBJ)
	nice verilator $(VFLAGS) --top-module tb_pixclk --Mdir $(OBJ)/pixclk $(RTL)/news/news_sync.sv $(RTL)/news/news_pixclk.sv tb_pixclk.sv \
	  > $(OBJ)/pixclk.log 2>&1 || (tail -30 $(OBJ)/pixclk.log; false)
	$(OBJ)/pixclk/Vtb_pixclk | tee $(OBJ)/pixclk.run; grep -q ^PASS $(OBJ)/pixclk.run

faults:
	python3 -B faults.py

clean:
	rm -rf $(OBJ) obj_faults

.PHONY: all lint run image pixclk faults clean
