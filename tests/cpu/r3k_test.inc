# Bare-metal R3000 test conventions (shared by the ISS and the Verilator TB).
# t8/t9 are reserved for the macros; k0/k1 for exception entry.
#   k1 on entry to the hook = vector offset (0x000 UTLB, 0x080 general,
#   0x100 BEV UTLB, 0x180 BEV general).
	.set	noreorder
	.set	noat

# Built with -EB: byte offsets ^ BX and halfword offsets ^ HX address the
# same lane as the little-endian build, so register results are the same.
#ifdef __MIPSEB__
#define BX 3
#define HX 2
#define LEBE(le, be) be
#else
#define BX 0
#define HX 0
#define LEBE(le, be) le
#endif

#ifndef TESTDEV_PA
#define TESTDEV_PA 0x1ff00000
#endif
	.equ	TESTDEV,  0xa0000000 + TESTDEV_PA
	.equ	TOHOST,   0
	.equ	PUTC,     4
	.equ	IRQSET,   8
	.equ	IRQCLR,   12
	.equ	IRQDLY,   16
	.equ	BERR,     0xbf800000        # bus-error window (kseg1)
	.equ	EXC_HOOK, 0xa0000f00        # word: handler address, 0 = unexpected exception -> FAIL 0xeee
	.equ	SCRATCH,  0xa0000f10        # handler -> test mailbox (8 words)

	.equ	SR_IEc,0x1
	.equ	SR_KUc,0x2
	.equ	SR_IEp,0x4
	.equ	SR_KUp,0x8
	.equ	SR_IsC,0x10000
	.equ	SR_SwC,0x20000
	.equ	SR_CM, 0x80000
	.equ	SR_BEV,0x400000
	.equ	SR_CU1,0x20000000

	.macro	PASS
	lui	$t9, %hi(TESTDEV)
	li	$t8, 1
	sw	$t8, TOHOST($t9)
99:	b	99b
	nop
	.endm

	.macro	FAIL code
	li	$a0, \code
	j	test_fail
	nop
	.endm

	# CHECK reg, value, code: fail with code unless reg == value
	.macro	CHECK reg, val, code
	li	$t8, \val
	beq	\reg, $t8, 98f
	nop
	FAIL	\code
98:
	.endm

	# SET_HOOK label: route the next exception to label
	.macro	SET_HOOK lbl
	la	$t8, \lbl
	lui	$t9, %hi(EXC_HOOK)
	sw	$t8, %lo(EXC_HOOK)($t9)
	.endm

	# CHECKL reg, label, code: fail unless reg == address of label
	.macro	CHECKL reg, lbl, code
	la	$t8, \lbl
	beq	\reg, $t8, 98f
	nop
	FAIL	\code
98:
	.endm

	# EXPECT_EXC resume: next exception is recorded by exc_record
	# (cause, epc, badvaddr, sr, vector -> SCRATCH+0,4,8,12,20) and
	# execution resumes at label via jr/rfe.  EXPECT_EXC_K resumes without
	# rfe (stays in kernel mode; use when the faulting code ran in user mode).
	.macro	EXPECT_EXC lbl
	SET_HOOK exc_record
	la	$t8, \lbl
	lui	$t9, %hi(SCRATCH)
	sw	$t8, %lo(SCRATCH+16)($t9)
	.endm
	.macro	EXPECT_EXC_K lbl
	SET_HOOK exc_record_k
	la	$t8, \lbl
	lui	$t9, %hi(SCRATCH)
	sw	$t8, %lo(SCRATCH+16)($t9)
	.endm

	# LDS reg, off: reg = SCRATCH[off]
	.macro	LDS reg, off
	lui	$t9, %hi(SCRATCH)
	lw	\reg, %lo(SCRATCH+\off)($t9)
	nop
	.endm

	.equ	S_CAUSE, 0
	.equ	S_EPC,   4
	.equ	S_BADVA, 8
	.equ	S_SR,    12
	.equ	S_VEC,   20
