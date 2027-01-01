# The shell (n38_top, n38_mem, the loader and the SDRAM path) on timing-
# checking SDRAM models, with n38_core's stub.
#   make           lint, name checks, the bench on every module size
#   make lint-core  the same hierarchy with n38_core itself
#   make names-faults  the name checks must fail on planted faults
#   make bootn     where each of boot0-3.rom lands, made-up ones or ARGS=+boot=<dir>;
#                  bootn-faults: the bench must fail on planted faults
#   (names also checks that CLK_VIDEO is a PLL's output: clk_video.py)
#   make crossings  the clock crossing check of post_fit.py must fail on planted faults
#   make boot      n38_core itself: the 68030 runs the monitor (BOOTROM=)
#   make enables   distances between the clock enables, with and without faults
#   make rates     every rate made from the core clock against its nominal value
#   make lint      Verilator on n38_top, n38_mem and the emu hierarchy
#   make mutant    the bench must fail when a test-and-set is split
#   make apply     Apply and reset: the marker against what each status bit changes at reset
#   make boards    every Boards, HDMI shows and VGA shows value against the menu's table;
#                  boards-faults: the bench must fail on planted wrong mappings
#   make vout      the emu's video output: analog the board's own whatever the Border,
#                  HDMI's size with it; vout-faults: the bench must fail on planted faults
ROOT  := $(abspath ../../..)
OBJ   := obj
SIM   := $(OBJ)/sdram/sdram.sv
TOP   := $(ROOT)/rtl/news/news_sync.sv $(ROOT)/rtl/news/n38_mem.sv $(ROOT)/rtl/news/n38_top.sv \
         $(ROOT)/rtl/news/news_net.sv $(ROOT)/rtl/dec/ddr_arb.sv $(ROOT)/rtl/news/news_ddr_share.sv $(ROOT)/rtl/news/news_ddr_guard.sv
DEPS  := $(ROOT)/rtl/cpu/r3000_throttle.sv $(ROOT)/rtl/mem/r3000_bus_ce.sv $(ROOT)/rtl/mem/r3000_sdram.sv \
         $(ROOT)/tb/common/altddio_out.sv
CORE  ?= n38_core_stub.sv
# the real core, for lint-core
REAL  := $(addprefix $(ROOT)/,$(filter-out %NWS3860.sv %n38_mem.sv %n38_top.sv %news_net.sv %ddr_arb.sv %news_ddr_share.sv %news_ddr_guard.sv %news_pixclk.sv %news_fbsel.sv %news_border_pkg.sv %news_fbsize.sv %news_sync.sv %r3000_throttle.sv \
         %r3000_bus_ce.sv %r3000_sdram.sv %/sdram.sv,$(shell sed -n 's/.*SYSTEMVERILOG_FILE //p' $(ROOT)/files.qip)))
REALC := $(filter $(ROOT)/rtl/cpu/%,$(filter-out %/r3000_r3010.sv,$(REAL)))
REAL  := $(REALC) $(wildcard $(ROOT)/rtl/fpu/*.sv) $(filter-out $(REALC),$(REAL))
TB    := $(ROOT)/tb/common/sdram_model.sv tb_client.sv n38_core_stub.sv tb_shell.sv
VFLAGS := --binary --timing --timescale 1ns/1ps -O3 -j 2 --top-module tb_shell +define+TB_TRAFFIC \
          --x-initial unique --x-assign unique -Wno-fatal -Wno-lint -Wno-style
EMU   := $(ROOT)/sys/hps_io.sv $(ROOT)/sys/video_freak.sv $(ROOT)/sys/math.sv $(ROOT)/rtl/pll.v \
         $(ROOT)/rtl/pll/pll_0002.v $(ROOT)/rtl/news/news_pixclk.sv $(ROOT)/rtl/news/news_fbsel.sv \
         $(ROOT)/rtl/news/news_border_pkg.sv $(ROOT)/rtl/news/news_fbsize.sv emu_stubs.sv
RUN   := +verilator+rand+reset+2

all: lint lint-core names run

$(SIM): $(ROOT)/rtl/vendor/sdram/sdram.sv $(ROOT)/tb/common/sdram_sim.patch
	mkdir -p $(dir $@)
	patch -s -o $(abspath $@).tmp $< $(ROOT)/tb/common/sdram_sim.patch
	mv $@.tmp $@

$(OBJ)/Vtb_shell: $(SIM) $(TOP) $(DEPS) $(TB)
	nice verilator $(VFLAGS) --Mdir $(OBJ) $(SIM) $(TOP) $(DEPS) $(TB) > $(OBJ)/build.log 2>&1 || (tail -30 $(OBJ)/build.log; false)

# module, speed, memory asked for
CASES := 2_0_1 1_4_1 3_2_3 0_1_3 2_3_2 3_4_0 2_2_3 3_0_2
run: $(OBJ)/Vtb_shell
	$(MAKE) -s -j2 $(CASES:%=case_%)
case_%: $(OBJ)/Vtb_shell
	@s=$(word 1,$(subst _, ,$*)); v=$(word 2,$(subst _, ,$*)); m=$(word 3,$(subst _, ,$*)); \
	 nice ./$(OBJ)/Vtb_shell $(RUN) +verilator+seed+$$((s*8+v+1)) +sz=$$s +speed=$$v +mem=$$m $(ARGS) > $(OBJ)/run_$*.log 2>&1; \
	 grep -E "FAILED|^(PASS|FAIL)|rror" $(OBJ)/run_$*.log | head -20; grep -q "^PASS" $(OBJ)/run_$*.log

lint: $(SIM)
	echo '`define BUILD_DATE "000000"' > $(OBJ)/build_id.v
	nice verilator --lint-only -Wall --top-module n38_top lint.vlt $(SIM) $(TOP) $(DEPS) $(CORE)
	nice verilator --lint-only -Wall -Wno-PINCONNECTEMPTY -Wno-PINMISSING -Wno-UNUSEDSIGNAL -Wno-DECLFILENAME \
	  -Wno-TIMESCALEMOD -Wno-PROCASSWIRE -Wno-BLKANDNBLK -Wno-UNOPTFLAT --timescale 1ns/1ps --bbox-unsup \
	  --top-module emu -DMISTER_FB -DMISTER_FB_PALETTE -I$(ROOT) -I$(OBJ) lint.vlt $(EMU) $(SIM) $(TOP) $(DEPS) $(CORE) $(ROOT)/NWS3860.sv
	@echo "PASS lint"

# the emu hierarchy with n38_core itself: errors and widths at the ports
lint-core: $(SIM)
	echo '`define BUILD_DATE "000000"' > $(OBJ)/build_id.v
	nice verilator --lint-only -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-PROCASSWIRE -Wno-BLKANDNBLK \
	  -Wno-UNOPTFLAT -Wwarn-PINMISSING -Wwarn-WIDTH -Wwarn-IMPLICIT --timescale 1ns/1ps --bbox-unsup --top-module emu -DMISTER_FB -DMISTER_FB_PALETTE \
	  -I$(ROOT) -I$(OBJ) -I$(ROOT)/rtl/m68k lint.vlt $(EMU) $(SIM) $(TOP) $(DEPS) $(REAL) $(ROOT)/NWS3860.sv > $(OBJ)/core.log 2>&1 \
	  || (grep -A3 "^%Error" $(OBJ)/core.log | head -20; false)
	@! grep -E "^%Warning.*(n38_top|n38_mem|NWS3860)\.sv" $(OBJ)/core.log | grep -v "PINMISSING.*NWS3860.sv"
	@echo "PASS lint-core"

names:
	./check_ce.sh
	./clk_video.py
	./conf_check.py

# check_ce.sh on copies with a fault in the MLABs' write
names-faults:
	./check_ce_faults.sh
	./clk_video.py --faults
	./conf_check.py --faults

# each boot file where it lands, on a module with and one without the kanji ROM;
# BTOP: a changed n38_top.sv
BTOP ?= $(ROOT)/rtl/news/n38_top.sv
BOBJ ?= ./obj_bootn
$(BOBJ)/Vtb_shell: $(SIM) $(TOP) $(DEPS) $(TB) $(BTOP)
	mkdir -p $(BOBJ)
	nice verilator $(VFLAGS) --Mdir $(BOBJ) $(SIM) $(subst $(ROOT)/rtl/news/n38_top.sv,$(BTOP),$(TOP)) $(DEPS) $(TB) \
	  > $(BOBJ)/build.log 2>&1 || (tail -30 $(BOBJ)/build.log; false)
bootn: $(BOBJ)/Vtb_shell
	@for s in 2 3; do \
	  nice $(BOBJ)/Vtb_shell $(RUN) +verilator+seed+$$s +sz=$$s +bootn $(ARGS) > $(BOBJ)/run_$$s.log 2>&1; \
	  grep -E "FAILED|rror" $(BOBJ)/run_$$s.log | head -20; grep -E "^(PASS|FAIL)" $(BOBJ)/run_$$s.log; \
	  grep -q "^PASS" $(BOBJ)/run_$$s.log || exit 1; done
bootn-faults:
	@./bootn_faults.py

# n38_core itself, running the monitor of boot0-3.rom in BOOTDIR from the SDRAM model
BOOTDIR ?= $(ROOT)
BOOT := obj_boot
$(BOOT)/Vtb_boot: $(SIM) $(TOP) $(DEPS) $(REAL) $(ROOT)/tb/common/sdram_model.sv tb_boot.sv
	nice verilator --binary --timing --timescale 1ns/1ps -O3 -j 2 --top-module tb_boot --x-initial unique --x-assign unique \
	  -MAKEFLAGS OPT_FAST=-O2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -I$(ROOT)/rtl/m68k --Mdir $(BOOT) \
	  $(SIM) $(REAL) $(TOP) $(DEPS) $(ROOT)/tb/common/sdram_model.sv tb_boot.sv > $(OBJ)/boot_build.log 2>&1 \
	  || (grep -A3 -E "%Error|error:" $(OBJ)/boot_build.log | head -20; false)
boot: $(BOOT)/Vtb_boot
	@nice ./$(BOOT)/Vtb_boot $(RUN) +verilator+seed+1 +boot=$(BOOTDIR) $(ARGS) > $(OBJ)/boot.log 2>&1; \
	 cat $(OBJ)/boot.log | tail -30; grep -q "^PASS" $(OBJ)/boot.log && ! grep -q "Error" $(OBJ)/boot.log

# the second half of a test-and-set goes back through the arbiter
MUT := obj_mut
mutant: $(SIM)
	mkdir -p $(MUT)
	./mutate.py $(ROOT)/rtl/news/n38_mem.sv $(MUT)/n38_mem.sv
	nice verilator $(VFLAGS) --Mdir $(MUT) $(SIM) $(subst $(ROOT)/rtl/news/n38_mem.sv,$(MUT)/n38_mem.sv,$(TOP)) $(DEPS) $(TB) > $(MUT)/build.log 2>&1 || (tail -30 $(MUT)/build.log; false)
	@nice ./$(MUT)/Vtb_shell $(RUN) +verilator+seed+3 +sz=2 > $(MUT)/run.log 2>&1; \
	 grep -E "mailboxes|lock|split" $(MUT)/run.log; \
	 if grep -Eq "FAILED.*(mailboxes|lock)" $(MUT)/run.log; then echo "PASS mutant caught"; else echo "FAIL mutant not caught"; false; fi

# the distances between clock enables, then the same with faults planted
CE_SRC := $(SIM) $(REAL) $(TOP) $(DEPS)
CE_MUT := r3000_throttle.sv n38_iop_cpu.sv kmin_scc.sv r3000_bus_ce.sv n38_top.sv ap030_cache.v ce_lutram.sv
CE_TB  := $(ROOT)/tb/common/sdram_model.sv ce_watch.sv tb_ce.sv
CE_V   := nice -n 15 verilator --binary --timing --timescale 1ns/1ps -O3 -j 2 --top-module tb_ce --x-initial unique \
          --x-assign unique -MAKEFLAGS OPT_FAST=-O2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -I$(ROOT)/rtl/m68k
obj_ce/Vtb_ce: $(CE_SRC) $(CE_TB)
	mkdir -p obj_ce
	$(CE_V) --Mdir obj_ce $(CE_SRC) $(CE_TB) > obj_ce/build.log 2>&1 || (grep -A3 -E "%Error|error:" obj_ce/build.log | head -20; false)
obj_cem/Vtb_ce: $(CE_SRC) $(CE_TB) ce_mutate.py
	mkdir -p obj_cem/src
	./ce_mutate.py $(ROOT) obj_cem/src
	$(CE_V) --Mdir obj_cem $(filter-out $(addprefix %/,$(CE_MUT)),$(CE_SRC)) $(addprefix obj_cem/src/,$(CE_MUT)) $(CE_TB) \
	  > obj_cem/build.log 2>&1 || (grep -A3 -E "%Error|error:" obj_cem/build.log | head -20; false)
enables: obj_ce/Vtb_ce obj_cem/Vtb_ce
	@nice -n 15 obj_ce/Vtb_ce $(RUN) +verilator+seed+5 > obj_ce/run.log 2>&1; tail -30 obj_ce/run.log; grep -q "^PASS" obj_ce/run.log
	@nice -n 15 obj_cem/Vtb_ce $(RUN) +verilator+seed+6 +verilator+error+limit+100000000 +fault > obj_cem/run.log 2>&1; grep -E "^(PASS|FAIL)" obj_cem/run.log; \
	 grep -q "^PASS" obj_cem/run.log

# the clock is the one rtl/pll/pll_0002.v asks for
RMHZ ?= $(shell sed -n 's/.*output_clock_frequency0("\([0-9.]*\) MHz").*/\1/p' $(ROOT)/rtl/pll/pll_0002.v)
obj_rates/Vtb_rates: $(CE_SRC) tb_rates.sv $(ROOT)/rtl/pll/pll_0002.v
	mkdir -p obj_rates
	$(subst tb_ce,tb_rates,$(CE_V)) -GMHZ=$(RMHZ) --Mdir obj_rates $(CE_SRC) tb_rates.sv > obj_rates/build.log 2>&1 || (grep -A3 -E "%Error|error:" obj_rates/build.log | head -20; false)
rates: obj_rates/Vtb_rates
	@nice -n 15 obj_rates/Vtb_rates $(RUN) +verilator+seed+7 > obj_rates/run.log 2>&1; cat obj_rates/run.log; grep -q "^PASS" obj_rates/run.log

crossings:
	@./crossings.py

# register bits behind each pattern of NWS3860.sdc; POST=.../NWS3860.post_fit.txt checks what Quartus
# found, with NWS3860.fit.rpt beside it
sdc_regs: $(SIM)
	echo '`define BUILD_DATE "000000"' > $(OBJ)/build_id.v
	nice verilator --xml-only --xml-output $(OBJ)/core.xml -DSYNTHESIS -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
	  -Wno-PROCASSWIRE -Wno-BLKANDNBLK --timescale 1ns/1ps --bbox-unsup --top-module emu -DMISTER_FB -DMISTER_FB_PALETTE -I$(ROOT) -I$(OBJ) \
	  -I$(ROOT)/rtl/m68k lint.vlt $(EMU) $(SIM) $(TOP) $(DEPS) $(REAL) $(ROOT)/NWS3860.sv > $(OBJ)/xml.log 2>&1
	@./sdc_regs.py $(OBJ)/core.xml $(POST) $(POST:.post_fit.txt=.fit.rpt)

# the emu with n38_core's stub: VGA_* against Border and Scale
NWS  ?= $(ROOT)/NWS3860.sv
VOUT ?= ./obj_vout
$(VOUT)/Vtb_vout: $(SIM) $(EMU) $(TOP) $(DEPS) $(CORE) $(NWS) tb_vout.sv
	mkdir -p $(VOUT)
	echo '`define BUILD_DATE "000000"' > $(VOUT)/build_id.v
	nice verilator --binary --timing --timescale 1ns/1ps -O2 -j 2 --top-module tb_vout -DMISTER_FB -DMISTER_FB_PALETTE \
	  -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-PROCASSWIRE -Wno-BLKANDNBLK -I$(ROOT) -I$(VOUT) --Mdir $(VOUT) \
	  $(EMU) $(SIM) $(TOP) $(DEPS) $(CORE) $(NWS) tb_vout.sv > $(VOUT)/build.log 2>&1 \
	  || (grep -A3 -E "%Error|error:" $(VOUT)/build.log | head -20; false)
vout: $(VOUT)/Vtb_vout
	@nice $(VOUT)/Vtb_vout > $(VOUT)/run.log 2>&1; cat $(VOUT)/run.log; grep -q "^PASS" $(VOUT)/run.log
vout-faults:
	@./vout_faults.py

# Apply and reset: the marker against what each status bit changes at reset
APPLY ?= ./obj_apply
$(APPLY)/Vtb_apply: $(SIM) $(EMU) $(TOP) $(DEPS) $(CORE) $(NWS) tb_apply.sv
	mkdir -p $(APPLY)
	echo '`define BUILD_DATE "000000"' > $(APPLY)/build_id.v
	nice verilator --binary --timing --timescale 1ns/1ps -O2 -j 2 --top-module tb_apply -DMISTER_FB -DMISTER_FB_PALETTE \
	  -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-PROCASSWIRE -Wno-BLKANDNBLK -I$(ROOT) -I$(APPLY) --Mdir $(APPLY) \
	  $(EMU) $(SIM) $(TOP) $(DEPS) $(CORE) $(NWS) tb_apply.sv > $(APPLY)/build.log 2>&1 \
	  || (grep -A3 -E "%Error|error:" $(APPLY)/build.log | head -20; false)
apply: $(APPLY)/Vtb_apply
	@nice $(APPLY)/Vtb_apply > $(APPLY)/run.log 2>&1; grep -v "^  " $(APPLY)/run.log; grep -q "^PASS" $(APPLY)/run.log
apply-faults:
	@./apply_faults.py

# Boards x HDMI shows x VGA shows x direct_video: the boards taken, on HDMI and VGA, SW1 and the greying
BOARDS ?= ./obj_boards
$(BOARDS)/Vtb_boards: $(SIM) $(EMU) $(TOP) $(DEPS) $(CORE) $(NWS) tb_boards.sv
	mkdir -p $(BOARDS)
	echo '`define BUILD_DATE "000000"' > $(BOARDS)/build_id.v
	nice verilator --binary --timing --timescale 1ns/1ps -O2 -j 2 --top-module tb_boards -DMISTER_FB -DMISTER_FB_PALETTE \
	  -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-PROCASSWIRE -Wno-BLKANDNBLK -I$(ROOT) -I$(BOARDS) --Mdir $(BOARDS) \
	  $(EMU) $(SIM) $(TOP) $(DEPS) $(CORE) $(NWS) tb_boards.sv > $(BOARDS)/build.log 2>&1 \
	  || (grep -A3 -E "%Error|error:" $(BOARDS)/build.log | head -20; false)
boards: $(BOARDS)/Vtb_boards
	@nice $(BOARDS)/Vtb_boards > $(BOARDS)/run.log 2>&1; grep -E "^(PASS|FAIL) " $(BOARDS)/run.log; grep "^FAILED" $(BOARDS)/run.log | head -20; grep -q "^PASS" $(BOARDS)/run.log
boards-faults:
	@./boards_faults.py

clean:
	rm -rf $(OBJ) $(MUT) $(BOOT) $(BOBJ) obj_bootnf obj_ce obj_cem obj_rates obj_vout obj_voutf obj_apply obj_boards obj_boardsf


.PHONY: all run lint lint-core names names-faults bootn bootn-faults crossings boot enables rates sdc_regs mutant vout vout-faults apply apply-faults boards boards-faults clean
