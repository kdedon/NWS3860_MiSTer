# NWB-251 QPDM engine against the reference model (qpdm_model.py).
#   make             lint, build, random streams SEEDS, logged streams in LOGS
#   make faults      the bench must fail on each planted fault
ROOT  := $(abspath ../../..)
RTL   ?= $(ROOT)/rtl
OBJ   ?= obj
SRC    = $(RTL)/news/news_qpdm.sv
SEEDS ?= 1 2 3 4 5 6 7 8
OPS   ?= 300
LOGS  ?=
PY    := python3 -I
VFLAGS := --cc --exe --build -j 1 -O2 --x-initial unique --x-assign unique --assert \
          --top-module news_qpdm -CFLAGS "-O2" -Wno-fatal

all: lint run

lint:
	verilator --lint-only -Wall --top-module news_qpdm $(SRC)

$(OBJ)/Vnews_qpdm: tb_main.cpp $(SRC)
	mkdir -p $(OBJ)
	nice verilator $(VFLAGS) --Mdir $(OBJ) $(SRC) $(abspath tb_main.cpp) > $(OBJ).log 2>&1 || (tail -40 $(OBJ).log; false)

run: $(OBJ)/Vnews_qpdm
	OBJ=$(OBJ) ./run.sh "$(SEEDS)" $(OPS) $(LOGS)

faults:
	$(PY) faults.py

clean:
	rm -rf obj obj.log obj_faults out

.PHONY: all lint run faults clean
