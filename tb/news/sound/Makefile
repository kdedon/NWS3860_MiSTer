# make lint | test | slow (the real clock) | faults
RTL  := ../../../rtl/news/news_sound.sv
DUT  ?= $(RTL)
OBJ  ?= obj
HZ   ?= 10000000
VF   := --cc --exe --build -j 2 -O3 -Wall $(WARN) --assert --x-assign unique --x-initial unique -CFLAGS -O2 \
  -GCLK_HZ=$(HZ) -CFLAGS -DCLK_HZ=$(HZ)
SEEDS ?= 1 2 3

all: test faults

$(OBJ)/Vnews_sound: $(DUT) tb_sound.cpp
	nice verilator $(VF) --Mdir $(OBJ) --top-module news_sound $(DUT) $(abspath tb_sound.cpp) >$(OBJ).log 2>&1 || { cat $(OBJ).log; false; }

obj_mix/Vnews_mix: ../../../rtl/news/news_mix.sv tb_mix.cpp
	nice verilator --cc --exe --build -j 1 -Wall --Mdir obj_mix --top-module news_mix ../../../rtl/news/news_mix.sv $(abspath tb_mix.cpp) >obj_mix.log 2>&1 || { cat obj_mix.log; false; }

lint:
	nice verilator --lint-only -Wall --top-module news_sound $(RTL)
	nice verilator --lint-only -Wall --top-module news_mix ../../../rtl/news/news_mix.sv

test: lint $(OBJ)/Vnews_sound obj_mix/Vnews_mix
	nice obj_mix/Vnews_mix
	for s in $(SEEDS); do nice $(OBJ)/Vnews_sound $$s || exit 1; done

slow:
	$(MAKE) HZ=100000000 OBJ=obj_slow SEEDS=4 test

faults: mix_faults
	nice python3 faults.py

# the CD attenuation ignored: the mix test must fail
mix_faults:
	rm -rf obj_mixf && mkdir -p obj_mixf
	sed 's/c >>> cd_att/c/' ../../../rtl/news/news_mix.sv > obj_mixf/news_mix.sv
	! cmp -s obj_mixf/news_mix.sv ../../../rtl/news/news_mix.sv
	nice verilator --cc --exe --build -j 1 -Wno-fatal -Wno-lint --Mdir obj_mixf/obj --top-module news_mix obj_mixf/news_mix.sv $(abspath tb_mix.cpp) >obj_mixf.log 2>&1
	if nice obj_mixf/obj/Vnews_mix > obj_mixf/out; then echo "MISSED mix: attenuation ignored"; false; else echo "found  mix: attenuation ignored: $$(grep -m1 FAIL obj_mixf/out)"; fi

clean:
	rm -rf obj obj.log obj_slow obj_slow.log obj_mix obj_mix.log obj_mixf obj_mixf.log out

.PHONY: all lint test slow faults mix_faults clean
