OUTPUT_ARCH(mips)
ENTRY(_start)
SECTIONS
{
	. = 0xbfc00000;
	.text : { *(.reset) *(.text*) *(.rodata*) }
	. = 0xa0010000;              /* data preloaded into RAM by the loader (uncached alias) */
	.data : AT(0x00010000) { *(.data*) *(.sdata*) *(.bss*) *(.sbss*) }
	/DISCARD/ : { *(.note*) *(.MIPS.abiflags) *(.reginfo) *(.pdr) *(.comment) *(.gnu.attributes) }
}
