# news_fbsize: the size on HDMI of a board at Original aspect, with the border
#   make faults  the bench must fail on planted faults
ROOT   := ../../..
SZ     := $(ROOT)/rtl/news/news_border_pkg.sv $(ROOT)/rtl/news/news_fbsize.sv $(ROOT)/sys/math.sv
OBJ_SZ := obj_sz
LOG    := .

all: lint size
lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME --top-module news_fbsize lint.vlt $(SZ)
	@echo PASS lint
$(OBJ_SZ)/Vtb_fbsize: tb_fbsize.sv $(SZ)
	verilator --binary -j 2 --timing -Wno-fatal -Wno-lint -Wno-style --top-module tb_fbsize --Mdir $(OBJ_SZ) tb_fbsize.sv $(SZ) > $(LOG)/obj_sz.log 2>&1 || (tail -30 $(LOG)/obj_sz.log; false)
size: $(OBJ_SZ)/Vtb_fbsize
	$(OBJ_SZ)/Vtb_fbsize | tee $(OBJ_SZ)/size.log | tail -12
	@grep -q "^PASS" $(OBJ_SZ)/size.log
faults:
	nice python3 -B faults.py
clean:
	rm -rf obj_sz obj_sz.log size.log obj_faults
.PHONY: all lint size faults clean
