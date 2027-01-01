include $(ROOT)/rtl/cpu/sources.mk
include $(ROOT)/rtl/fpu/sources.mk
N := $(ROOT)/rtl/news
NEWS_SRCS := $(N)/n38_pkg.sv $(N)/n38_core.sv $(ROOT)/rtl/cpu/r3000_r3010.sv $(ROOT)/rtl/cpu/r3000_throttle.sv $(CPU_SRCS) $(FPU_SV) $(N)/n38_cpu_io.sv $(N)/n38_iop_io.sv $(N)/news_hid.sv $(N)/news_sound.sv \
	$(N)/news_rtc62421.sv $(N)/news_dpram8.sv $(N)/news_nwb512.sv $(N)/news_rot512.sv $(N)/news_nwb225.sv $(N)/news_qpdm.sv $(N)/news_fbscan.sv $(N)/news_ramdac.sv $(N)/news_vtiming.sv $(N)/news_swap.sv $(N)/news_cswap.sv $(N)/news_cmap.sv $(N)/news_fbpal.sv $(N)/news_monofb.sv $(N)/news_fgshare.sv $(ROOT)/rtl/dec/ddr_arb.sv $(N)/news_sync.sv $(N)/news_cxd1180.sv $(N)/news_dmac0266.sv $(N)/news_disk.sv $(N)/news_tape.sv $(N)/news_cdda.sv $(N)/news_mix.sv $(ROOT)/rtl/dec/kmin_scsi_ddr.sv $(N)/news_fdc.sv $(N)/n38_iop_cpu.sv $(wildcard $(ROOT)/rtl/m68k/*.v) \
	$(ROOT)/rtl/dec/kmin_scc.sv $(ROOT)/rtl/dec/kmin_lance.sv $(ROOT)/rtl/vendor/k8000/z8030_scc_channel.sv
