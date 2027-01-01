# NWB-512 board against an independent pixel model.
#   make         lint, build, raster operations and scan-out, upright and turned
#                both ways (+rot=1, +rot=2), the turn changed while running;
#                the same in VESA 1280x1024 (+vesa=1)
#   make faults  the turned bench must fail on each planted fault of a change
#   make font    font ROM stand-in from the NWS-3260 ROMs, in obj/krom.bin
#   make image   obj/screen.png, a console screen drawn as the drivers do
# NWS_DATA: directory with roms/ and media/, needed by make font
ROOT  := $(abspath ../../..)
OBJ   := obj
RTL   := $(ROOT)/rtl/news/news_nwb512.sv $(ROOT)/rtl/news/news_rot512.sv $(ROOT)/rtl/news/news_sync.sv $(ROOT)/rtl/news/news_vtiming.sv
SEED  ?= 1
OPS   ?= 25000
VFLAGS := --cc --exe --build -j 2 -O3 --x-initial unique --x-assign unique --assert \
          --top-module tb_fb -CFLAGS "-O2" -Wno-fatal

all: lint run rot vesa

lint:
	verilator --lint-only -Wall --top-module news_nwb512 lint.vlt $(filter-out %news_vtiming.sv,$(RTL))

$(OBJ)/Vtb_fb: tb_fb.sv tb_main.cpp $(RTL)
	nice verilator $(VFLAGS) --Mdir $(OBJ) tb_fb.sv $(RTL) $(abspath tb_main.cpp) > $(OBJ).log 2>&1 \
	  || (tail -40 $(OBJ).log; false)

run: $(OBJ)/Vtb_fb
	nice $(OBJ)/Vtb_fb +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(OPS)

rot: $(OBJ)/Vtb_fb
	@nice $(OBJ)/Vtb_fb +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(OPS) +rot=1 > $(OBJ)/rot1.log & \
	 nice $(OBJ)/Vtb_fb +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(OPS) +rot=2 > $(OBJ)/rot2.log; wait
	@tail -n 6 $(OBJ)/rot1.log; tail -n 6 $(OBJ)/rot2.log; grep -q ^PASS $(OBJ)/rot1.log && grep -q ^PASS $(OBJ)/rot2.log

# VESA 1280x1024 at 108 MHz: upright, and turned both ways with the turn
# changed while running, on the same clock
vesa: $(OBJ)/Vtb_fb
	@nice $(OBJ)/Vtb_fb +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(OPS) +vesa=1 > $(OBJ)/vesa0.log; \
	 nice $(OBJ)/Vtb_fb +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(OPS) +vesa=1 +rot=1 > $(OBJ)/vesa1.log; \
	 nice $(OBJ)/Vtb_fb +verilator+rand+reset+2 +verilator+seed+$(SEED) +seed=$(SEED) +ops=$(OPS) +vesa=1 +rot=2 > $(OBJ)/vesa2.log
	@for f in 0 1 2; do tail -n 4 $(OBJ)/vesa$$f.log; done; \
	 grep -q ^PASS $(OBJ)/vesa0.log && grep -q ^PASS $(OBJ)/vesa1.log && grep -q ^PASS $(OBJ)/vesa2.log

faults:
	python3 -B faults.py

font:
	$(if $(NWS_DATA),,$(error set NWS_DATA to the directory with roms/ and media/))
	mkdir -p $(OBJ)
	python3 $(ROOT)/tools/mkfont.py $(NWS_DATA)/roms/nws3260 $(OBJ)/krom.bin

image: $(OBJ)/Vtb_fb font
	nice $(OBJ)/Vtb_fb +verilator+rand+reset+2 +font=$(OBJ)/krom.bin +image=$(OBJ)/screen.pgm
	python3 pgm2png.py $(OBJ)/screen.pgm $(OBJ)/screen.png

clean:
	rm -rf $(OBJ) $(OBJ).log obj_faults

.PHONY: all lint run rot faults font image clean
