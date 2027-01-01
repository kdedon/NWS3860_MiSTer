RTL  := ../../../rtl/news
SRC  := $(RTL)/news_dmac0266.sv $(RTL)/news_cxd1180.sv $(RTL)/news_disk.sv $(RTL)/news_cdda.sv $(RTL)/news_fdc.sv $(RTL)/../dec/kmin_scsi_ddr.sv
VF   := --cc --exe --build -j 1 -O3 -Wall --assert --x-assign unique --x-initial unique -CFLAGS -O2 waive.vlt
SEEDS ?= 1 2 3 4

all: test

obj/Vtb_scsi: tb_scsi.sv tb_scsi.cpp waive.vlt $(SRC)
	nice verilator $(VF) --Mdir obj --top-module tb_scsi tb_scsi.sv $(SRC) tb_scsi.cpp

# real floppy timing
obj_slow/Vtb_scsi: tb_scsi.sv tb_scsi.cpp waive.vlt $(SRC)
	nice verilator $(VF) --Mdir obj_slow -GBYTE_US=14 -GRES_US=64 -GSTEP_US=1000 -GPOLL_US=1000 \
	  --top-module tb_scsi tb_scsi.sv $(SRC) tb_scsi.cpp

# Main's own support/news/news_disk.cpp as the bench's Main: Vtb_scsi seed disk main
# MAIN: a Main_MiSTer tree with support/news
MAIN_DISK = $(if $(MAIN),$(MAIN)/support/news/news_disk.cpp,need-main)
need-main:
	@echo "set MAIN to a Main_MiSTer tree with support/news" >&2; false

obj_main/Vtb_scsi: tb_scsi.sv tb_scsi.cpp main_shim.h waive.vlt $(SRC) $(MAIN_DISK)
	nice verilator $(VF) --Mdir obj_main -CFLAGS "-DREAL_MAIN -I$(MAIN) -std=gnu++17" -LDFLAGS -lpthread \
	  --top-module tb_scsi tb_scsi.sv $(SRC) tb_scsi.cpp

lint:
	for m in news_dmac0266 news_cxd1180 news_disk news_cdda news_fdc; do \
	  verilator --lint-only -Wall --top-module $$m waive.vlt $(RTL)/$$m.sv $$([ $$m = news_disk ] && echo $(RTL)/news_cdda.sv $(RTL)/../dec/kmin_scsi_ddr.sv) || exit 1; done

# every seed with a stock Main first, then Mains that use DDR3, then Main's own code
test: lint obj/Vtb_scsi obj_slow/Vtb_scsi obj_main/Vtb_scsi
	{ for s in $(SEEDS); do echo "obj/Vtb_scsi $$s all stock"; echo "obj/Vtb_scsi $$s disk stock"; done; \
	  for s in $(SEEDS); do echo "obj/Vtb_scsi $$s all ddr"; echo "obj/Vtb_scsi $$s disk ddr"; echo "obj/Vtb_scsi $$s disk mixed"; done; \
	  for s in $(SEEDS); do echo "obj/Vtb_scsi $$s errors ddr"; echo "obj/Vtb_scsi $$s errors mixed"; done; \
	  for s in 1 2; do echo "obj_main/Vtb_scsi $$s all main"; echo "obj_main/Vtb_scsi $$s disk main"; echo "obj_main/Vtb_scsi $$s errors main"; done; \
	  echo "obj/Vtb_scsi 1 cd stock"; echo "obj/Vtb_scsi 2 cd ddr"; echo "obj/Vtb_scsi 3 cd mixed"; \
	  echo "obj_slow/Vtb_scsi 9 floppy"; } | xargs -P 1 -I{} sh -c 'nice {} | tail -1 | tee /dev/stderr | grep -q ^PASS' 2>&1

faults:
	./busy_faults.sh
	./disk_faults.sh

clean:
	rm -rf obj obj_slow obj_main

.PHONY: all lint test faults clean need-main
