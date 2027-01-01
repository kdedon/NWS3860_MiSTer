# Ethernet: the frame ring (news_net, ddr_arb) and the whole path from the
# LANCE through n38_top, against a DDR3 port and Main's bridge (net_host.sv).
#   make          lint, chip, ring, color, lance, peer, faults
#   make chip     the LANCE alone: ring used up, chain cut, babble, STOP mid-frame
#   make ring     news_net alone, three seeds
#   make color   news_net and the NWB-225A on one DDR3 port
#   make lance    n38_top, its 68030 replaced by NEWS-OS's LANCE driver as bus cycles
#   make peer     the computer model of the NEWS-OS run (../core/netpeer.h) against a second one
#   make faults   both benches must fail on planted faults
ROOT  := $(abspath ../../..)
SHELL := /bin/bash
OBJ   := obj
# the files in which faults are planted
NET_SV  := $(ROOT)/rtl/news/news_net.sv
ARB_SV  := $(ROOT)/rtl/dec/ddr_arb.sv
LAN_SV  := $(ROOT)/rtl/dec/kmin_lance.sv
TOP_SV  := $(ROOT)/rtl/news/n38_top.sv
CORE_SV := $(ROOT)/rtl/news/n38_core.sv
SHR_SV  := $(ROOT)/rtl/news/news_ddr_share.sv
DSK_SV  := $(ROOT)/rtl/news/news_disk.sv
NET   := $(NET_SV) $(ARB_SV) $(SHR_SV)
V     := nice verilator --binary --timing --timescale 1ns/1ps -O3 -j 2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
         --x-initial unique --x-assign unique
RUN   := +verilator+rand+reset+2
SDR   := $(OBJ)/sdram/sdram.sv
QIP   := $(addprefix $(ROOT)/,$(shell sed -n 's/.*SYSTEMVERILOG_FILE //p' $(ROOT)/files.qip))
MACH  := $(ROOT)/rtl/news/n38_pkg.sv $(filter %/r3000_pkg.sv,$(QIP)) $(wildcard $(ROOT)/rtl/fpu/*.sv) \
         $(filter-out %/NWS3860.sv %/n38_pkg.sv %/r3000_pkg.sv %/n38_iop_cpu.sv %/news_net.sv %/ddr_arb.sv %/news_ddr_share.sv %/news_cxd1180.sv %/news_disk.sv %/n38_top.sv %/n38_core.sv $(ROOT)/rtl/m68k/% %/vendor/sdram/sdram.sv,$(QIP)) \
         $(NET) $(DSK_SV) $(TOP_SV) $(CORE_SV) $(ROOT)/tb/news/core/iop_bfm.sv scsi_bfm.sv $(ROOT)/tb/common/altddio_out.sv $(ROOT)/tb/common/sdram_model.sv $(SDR)

all: lint chip ring color lance peer faults

lint:
	nice verilator --lint-only -Wall --top-module news_net $(ROOT)/rtl/news/news_net.sv
	nice verilator --lint-only -Wall --top-module ddr_arb $(ROOT)/rtl/dec/ddr_arb.sv
	nice verilator --lint-only -Wall --top-module news_ddr_share $(SHR_SV)
	nice verilator --lint-only -Wall --top-module kmin_lance $(LAN_SV)
	@echo "PASS lint"

$(OBJ)/chip/Vtb_lance_chip: $(LAN_SV) tb_lance_chip.sv
	mkdir -p $(OBJ)/chip
	$(V) --top-module tb_lance_chip --Mdir $(OBJ)/chip $^ > $(OBJ)/chip.log 2>&1 || (grep -A3 -E "%Error|error:" $(OBJ)/chip.log | head -20; false)
chip: $(OBJ)/chip/Vtb_lance_chip
	@nice $< $(RUN) > $(OBJ)/chip_1.log; grep -E "FAILED|^(PASS|FAIL)|rror:" $(OBJ)/chip_1.log; grep -q ^PASS $(OBJ)/chip_1.log

$(SDR): $(ROOT)/rtl/vendor/sdram/sdram.sv $(ROOT)/tb/common/sdram_sim.patch
	mkdir -p $(dir $@)
	patch -s -o $(abspath $@) $< $(ROOT)/tb/common/sdram_sim.patch

$(OBJ)/ring/Vtb_ring: $(NET) net_host.sv tb_ring.sv
	mkdir -p $(OBJ)/ring
	$(V) --top-module tb_ring --Mdir $(OBJ)/ring $^ > $(OBJ)/ring.log 2>&1 || (grep -A3 -E "%Error|error:" $(OBJ)/ring.log | head -20; false)
ring: $(OBJ)/ring/Vtb_ring
	@for s in 1 2 3; do nice $< $(RUN) +verilator+seed+$$s +seed=$$s $(ARGS) > $(OBJ)/ring_$$s.log; \
	  grep -E "FAILED|^(PASS|FAIL)|rror:" $(OBJ)/ring_$$s.log; grep -q ^PASS $(OBJ)/ring_$$s.log || exit 1; done

DDK   := $(ROOT)/rtl/dec/kmin_scsi_ddr.sv
COL   := $(DDK) $(addprefix $(ROOT)/rtl/news/,news_sync.sv news_fbscan.sv news_ramdac.sv news_nwb225.sv news_qpdm.sv)
$(OBJ)/color/Vtb_color: $(NET) $(COL) net_host.sv tb_color.sv
	mkdir -p $(OBJ)/color
	$(V) --top-module tb_color --Mdir $(OBJ)/color $^ > $(OBJ)/color.log 2>&1 || (grep -A3 -E "%Error|error:" $(OBJ)/color.log | head -20; false)
color: $(OBJ)/color/Vtb_color
	@for s in 1 2; do nice $< $(RUN) +verilator+seed+$$s +seed=$$s $(ARGS) > $(OBJ)/color_$$s.log; \
	  grep -E "FAILED|late lines|^(PASS|FAIL)|rror:" $(OBJ)/color_$$s.log; grep -q ^PASS $(OBJ)/color_$$s.log || exit 1; done

$(OBJ)/lance/Vtb_lance: $(MACH) net_host.sv tb_lance.sv
	mkdir -p $(OBJ)/lance
	$(V) --top-module tb_lance --Mdir $(OBJ)/lance $^ > $(OBJ)/lance.log 2>&1 || (grep -A3 -E "%Error|error:" $(OBJ)/lance.log | head -20; false)
lance: $(OBJ)/lance/Vtb_lance
	@for s in 1 2; do c=; [ $$s = 2 ] && c=+color; nice $< $(RUN) +verilator+seed+$$s +seed=$$s +repo=$(ROOT) $$c > $(OBJ)/lance_$$s.log; \
	  grep -E "FAILED|^(PASS|FAIL)|rror:" $(OBJ)/lance_$$s.log; grep -q ^PASS $(OBJ)/lance_$$s.log || exit 1; done

$(OBJ)/peer/Vtb_peer: $(NET) tb_peer.sv tb_peer.cpp ../core/netpeer.h
	mkdir -p $(OBJ)/peer
	nice verilator --cc --exe --build -j 2 -O3 -Wno-fatal -Wno-lint -Wno-style --top-module tb_peer --Mdir $(OBJ)/peer -CFLAGS "-O2 -I$(CURDIR)" \
	  $(NET) tb_peer.sv $(CURDIR)/tb_peer.cpp > $(OBJ)/peer.log 2>&1 || (grep -A3 -E "%Error|error:" $(OBJ)/peer.log | head -20; false)
peer: $(OBJ)/peer/Vtb_peer
	@for s in 1 2 3; do nice $< $$s 0 $(OBJ)/peer_$$s.pcap > $(OBJ)/peer_$$s.log || { grep -E "FAIL" $(OBJ)/peer_$$s.log; exit 1; }; tail -1 $(OBJ)/peer_$$s.log; done
	@for f in 1 2 3 4 5 6; do ! nice $< 1 $$f > $(OBJ)/peer_f$$f.log && grep -m1 "peer FAILED" $(OBJ)/peer_f$$f.log || { echo "FAIL fault $$f not caught"; exit 1; }; done

faults:
	@./faults.py $(ROOT) $(OBJ)/faults

clean:
	rm -rf $(OBJ)
.PHONY: all lint chip ring color lance peer faults clean
