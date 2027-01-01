# Build bare-metal R3000 tests:  make [CROSS=mipsel-linux-gnu-] [EB=1]
# EB=1 builds them big-endian, into out_eb.
XT     := $(abspath ../../tools/cache/xtools)
export PATH := $(XT)/usr/bin:$(PATH)
export LD_LIBRARY_PATH := $(XT)/usr/lib/x86_64-linux-gnu:$(LD_LIBRARY_PATH)
CROSS  ?= mipsel-linux-gnu-
CC      = $(CROSS)gcc-13
OBJDUMP = $(CROSS)objdump
EB     ?= 0
OUT    := $(if $(filter 1,$(EB)),out_eb,out)
ASFLAGS = -march=r3000 -mabi=32 -mno-abicalls -fno-pic -mfp32 $(if $(filter 1,$(EB)),-EB,-EL) -nostdlib -G0
TESTS   = $(basename $(notdir $(wildcard src/*.S)))
all: $(addprefix $(OUT)/,$(addsuffix .elf,$(TESTS)))
$(OUT)/%.elf: src/%.S crt0.S r3k_test.inc link.ld
	@mkdir -p $(OUT)
	$(CC) $(ASFLAGS) -T link.ld -Wl,--no-warn-rwx-segments,--build-id=none -o $@ crt0.S $<
	$(OBJDUMP) -d $@ > $(OUT)/$*.dis
clean:
	rm -rf out out_eb
$(OUT)/tlbtsf.elf $(OUT)/tlbtsd.elf: src/tlbts.S
