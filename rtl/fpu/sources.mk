FPU_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
FPU_SV  := $(addprefix $(FPU_DIR), r3010_early.sv r3010_mul.sv r3010_div.sv r3010_main.sv r3010_fgr.sv r3010_fpu.sv)
