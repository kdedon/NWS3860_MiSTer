derive_pll_clocks
derive_clock_uncertainty

# The core and the framework side of hps_io run on one 100 MHz clock; the
# raster runs on pll_pix. Every path has one clock except the groups
# below. tb/news/shell/check_ce.sh checks the sources against this file.

# The block RAMs of these groups load their ports only with the enable
# (ce_ram), which comes straight from its register: one clock. An MLAB has no
# enable for write address and data; a violation there may corrupt it, so all
# its pins have one clock too, the write enable included: the R3000's come
# from registers (ce_lutram), the 68030's have few levels. What a RAM reads
# stays until the next enabled clock, so paths from it keep the exception.
# scripts/post_fit.py fails if a pattern finds nothing or a pin is missing.
set ram_in [get_registers { \
	*|r3000_r3010:u_r3000|*altsyncram:*|*ram_block*~CLOCK*_ENABLE* *|r3000_r3010:u_r3000|*ce_lutram:*|altdpram:*|*lutrama* \
	*|ap030_top:u_cpu|*altsyncram:*|*ram_block*~CLOCK*_ENABLE* *|ap030_top:u_cpu|*altdpram:*|*lutrama*}]

# 1. R3000 side: registers that load only with ce (n38_top, r3000_throttle),
# which is never high on two clocks running:
#   - everything in r3000_r3010:u_r3000
#   - the registers named ce_* of n38_cpu_io, r3000_bus_ce and n38_top
# A path between two of them has two clocks. So does a path into them from
# r3000_bus_ce's pr_*, the word shown to the processor: it never loads on the
# clock before ce.
set ce_all [get_registers {*|n38_core:u_core|r3000_r3010:u_r3000|* *|n38_core:u_core|n38_cpu_io:u_cpu_io|ce_* *|n38_top:u_top|r3000_bus_ce:u_bce|ce_* *|n38_top:u_top|ce_*}]
set ce_regs [remove_from_collection $ce_all $ram_in]
set ce_src [add_to_collection $ce_all [get_registers {*|n38_top:u_top|r3000_bus_ce:u_bce|pr_*}]]
set_multicycle_path -setup -end 2 -from $ce_src -to $ce_regs
set_multicycle_path -hold  -end 1 -from $ce_src -to $ce_regs

# 2. 68030: its registers load on ce, or on ce_f two clocks later. ce comes
# every four clocks at the soonest, so a path between ce registers has four
# clocks, and one from or to a ce_f register (iop_f) has two. The cache's few registers without an enable
# serve its snoop port, tied off here, and its reset, which is held.
set iop_all [get_registers {*|n38_iop_cpu:u_iop|ap030_top:u_cpu|*}]
set iop_f [get_registers { \
	*|ap030_top:u_cpu|*|dsack_l* *|ap030_top:u_cpu|*|berr_l* *|ap030_top:u_cpu|*|halt_l* *|ap030_top:u_cpu|*|avec_l* \
	*|ap030_top:u_cpu|*|br_l* *|ap030_top:u_cpu|*|bgack_l* *|ap030_top:u_cpu|*|as_n_r* *|ap030_top:u_cpu|*|ds_n_r* \
	*|ap030_top:u_cpu|*|cbreq_n_r* *|ap030_top:u_cpu|*|bg_n_r* *|ap030_top:u_cpu|*|ecs_tog_n* *|ap030_top:u_cpu|*|din_l* \
	*|ap030_top:u_cpu|*|dben_rd_tn* *|ap030_top:u_cpu|*|dben_wr_tn* *|ap030_top:u_cpu|*|ipl_s1* *|ap030_top:u_cpu|*|ipl_s2* \
	*|ap030_top:u_cpu|*|status_n_r* *|ap030_top:u_cpu|*|refill_n_r*}]
set iop_r [remove_from_collection $iop_all $iop_f]
set iop_to [remove_from_collection $iop_all $ram_in]
set iop_rto [remove_from_collection $iop_r $ram_in]
set_multicycle_path -setup -end 2 -from $iop_f -to $iop_to
set_multicycle_path -hold  -end 1 -from $iop_f -to $iop_to
set_multicycle_path -setup -end 2 -from $iop_r -to $iop_f
set_multicycle_path -hold  -end 1 -from $iop_r -to $iop_f
set_multicycle_path -setup -end 4 -from $iop_r -to $iop_rto
set_multicycle_path -hold  -end 3 -from $iop_r -to $iop_rto

# 3. SCC: the channels and the registers named c_* load only on the chip's
# own enable, high on every second clock. The channels, pointer, vector, WR9
# and read result load only from those: two clocks. The other c_* registers
# load from the bus and the pins: one.
set scc_src [get_registers {*|kmin_scc:u_scc|c_* *|kmin_scc:u_scc|z8030_scc_channel:*|*}]
set scc_dst [get_registers {*|kmin_scc:u_scc|z8030_scc_channel:*|* *|kmin_scc:u_scc|c_ptr* *|kmin_scc:u_scc|c_vec* *|kmin_scc:u_scc|c_wr9* *|kmin_scc:u_scc|c_rdata*}]
set_multicycle_path -setup -end 2 -from $scc_src -to $scc_dst
set_multicycle_path -hold  -end 1 -from $scc_src -to $scc_dst

# 4. Pixel clock: from its own PLL, asynchronous to every other clock. Every
# path between it and the core clock is one of
#   - a level into a two-flop synchroniser (news_sync): the Gray line numbers,
#     the dimmer, the read mask, vsync, which board is fitted
#   - the line RAMs and the palette, which have a clock on each side
#   - the framework's own measuring of the video signals in hps_io
# and is bounded at 9 ns, under one period of either clock at its fastest, with no hold
# check. The bound includes the difference between the two clocks' delays.
set core_clk [get_clocks {*|pll|pll_inst|altera_pll_i|*[0].*|divclk}]
set pix_clk  [get_clocks -nowarn {*|pll_pix|altera_pll_i|*divclk}]
if {[get_collection_size $pix_clk] != 1} {
	post_message -type error "NWS3860.sdc: pixel clock not found"
}
set_clock_groups -asynchronous -group $pix_clk \
	-group [remove_from_collection [all_clocks] [add_to_collection $pix_clk $core_clk]]
set_max_delay -from $core_clk -to $pix_clk 9.0
set_max_delay -from $pix_clk -to $core_clk 9.0
set_false_path -hold -from $core_clk -to $pix_clk
set_false_path -hold -from $pix_clk -to $core_clk

# The PLL is built at 86.748 MHz, but news_pixclk also sets 108 MHz for VESA
# 1280x1024: the pixel clock's own paths are held to that period.
set_max_delay -from $pix_clk -to $pix_clk 9.259

# Framework and OSD settings that are steady while a frame is drawn, used in
# the pixel clock as they are (sys_top.sdc cuts their neighbours).
set_false_path -from [get_registers {cfg_done* LFB_EN* LFB_FLT* HDMI_PR* FREESCALE* lowlat* subcarrier}] -to $pix_clk
set_false_path -from [get_registers {*vga_osd|info* *vga_osd|osd_enable* *vga_osd|osd_h[*] *vga_osd|osd_w[*]}] -to $pix_clk
