# kmin_scc and its two channels: register landing, resets, async
# transmit and receive, interrupts
ROOT := ../../..
SRC  := $(ROOT)/rtl/dec/kmin_scc.sv $(ROOT)/rtl/vendor/k8000/z8030_scc_channel.sv
OBJ  := obj

all: lint run
lint:
	verilator --lint-only -Wall --top-module kmin_scc $(SRC)
	verilator --lint-only -Wall -GASYNC_ONLY=0 --top-module kmin_scc $(SRC)
	@echo PASS lint
$(OBJ)/Vtb_scc: tb_scc.sv $(SRC)
	verilator --binary -j 2 --timing -Wno-fatal -Wno-lint -Wno-style --top-module tb_scc --Mdir $(OBJ) tb_scc.sv $(SRC) > $(OBJ).log 2>&1 || (tail -30 $(OBJ).log; false)
run: $(OBJ)/Vtb_scc
	$(OBJ)/Vtb_scc | tee $(OBJ)/run.log | tail -30
	@grep -q "^PASS" $(OBJ)/run.log
# one PCLK short of TrC: the bench must fail
faults:
	rm -rf obj_f; mkdir -p obj_f
	sed "s/c_rec <= 3'd7;/c_rec <= 3'd6;/" $(ROOT)/rtl/dec/kmin_scc.sv > obj_f/kmin_scc.sv
	! cmp -s obj_f/kmin_scc.sv $(ROOT)/rtl/dec/kmin_scc.sv
	verilator --binary -j 2 --timing -Wno-fatal -Wno-lint -Wno-style --top-module tb_scc --Mdir obj_f tb_scc.sv \
	  obj_f/kmin_scc.sv $(ROOT)/rtl/vendor/k8000/z8030_scc_channel.sv > obj_f.log 2>&1 || (tail -30 obj_f.log; false)
	obj_f/Vtb_scc > obj_f/run.log; grep -m1 "PCLK rises after" obj_f/run.log
	@! grep -q "^PASS" obj_f/run.log && echo "PASS faults: one PCLK short of TrC caught"
	rm -rf obj_f obj_f.log
clean:
	rm -rf $(OBJ) $(OBJ).log obj_f obj_f.log
.PHONY: all lint run faults clean
