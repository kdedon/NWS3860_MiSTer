# R3010 FPU bench.
#   make lint     Verilator -Wall on rtl/fpu
#   make          build both models (compare NaN policy 1 and 0)
#   make test     TestFloat vectors, every op and rounding mode, PASS/FAIL ladder
#   make quick    a short subset of the ladder

ROOT    := $(abspath ../..)
include $(ROOT)/rtl/fpu/sources.mk
OBJ     := obj_dir
BERK    := $(ROOT)/tools/cache/berkeley
SFLIB   := $(BERK)/softfloat/build/Linux-x86_64-GCC/softfloat.a
SFINC   := $(BERK)/softfloat/source/include
TFGEN   := $(BERK)/testfloat/build/Linux-x86_64-GCC/testfloat_gen

SV      := $(ROOT)/rtl/cpu/ce_lutram.sv $(FPU_SV)

VFLAGS  := -Wall --x-assign unique --x-initial unique -O3 --top-module r3010_fpu \
           $(abspath lint.vlt)
CFLAGS  := -O2 -I$(abspath .) -I$(SFINC)

.PHONY: all lint test quick clean berkeley
all: $(OBJ)/nan1/Vr3010_fpu $(OBJ)/nan0/Vr3010_fpu

berkeley: $(SFLIB) $(TFGEN)
$(SFLIB) $(TFGEN):
	./fetch_berkeley.sh

$(OBJ)/nan%/Vr3010_fpu: $(SV) tb_main.cpp r3010_ref.c r3010_ref.h lint.vlt $(SFLIB)
	@mkdir -p $(OBJ)/nan$*
	verilator $(VFLAGS) -GCMP_NAN_TRAPS="1'b$*" --cc --exe --build -j 8 \
	  --Mdir $(OBJ)/nan$* -CFLAGS "$(CFLAGS)" -LDFLAGS "$(SFLIB)" \
	  $(SV) $(abspath tb_main.cpp) $(abspath r3010_ref.c) -o Vr3010_fpu

lint:
	verilator --lint-only $(VFLAGS) $(SV)
	@echo "lint clean"

test: all $(TFGEN)
	./ladder.sh full

quick: all $(TFGEN)
	./ladder.sh quick

clean:
	rm -rf $(OBJ)
