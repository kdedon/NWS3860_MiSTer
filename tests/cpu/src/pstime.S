# Partial-store timing, measured by the bench between MARK writes (run at
# --lat 0, checked by pstime.py). Each window pair runs a store followed by
# seven NOPs 4 and 12 times; the difference over 8 is the cycles per item.
# A cached SB/SH/SWL/SWR reads the cache word, then writes it merged: one
# cycle more than SW, hit or miss. With partial stores invalidating
# (CPUCFG bit 0, R2000) it takes one cycle, as does an uncached one.
# The windows run twice from kseg0; the second pass is measured.
#include "../r3k_test.inc"
	.equ	MARK, 0x1c
	.text
	.globl	test_main
test_main:
	lui	$t7, %hi(TESTDEV)
	li	$s1, 0x80040000		# hit
	li	$s2, 0x80040100		# miss
	li	$s3, 0xa0040200		# uncached
	la	$s0, windows
	li	$t1, 0x20000000
	subu	$s0, $s0, $t1
	jalr	$s0
	nop
	jalr	$s0
	nop
	PASS

	.macro	WIN n, insn:vararg
1:	bc0f	1b
	nop
	sw	$zero, MARK($t7)
	.rept	\n
	\insn
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	.endr
	.endm

	.macro	PAIR insn:vararg
	WIN	4, \insn
	WIN	12, \insn
	.endm

	.balign	32
windows:
	lw	$t0, 0($s1)
	li	$t0, 0x5a
	PAIR	sb $t0, 1($s1)
	PAIR	sh $t0, 2($s1)
	PAIR	swl $t0, 1($s1)
	PAIR	swr $t0, 2($s1)
	PAIR	sw $t0, 0($s1)
	PAIR	sb $t0, 1($s2)
	PAIR	sb $t0, 1($s3)
	WIN	4, nop			# unmeasured: the return follows it
1:	bc0f	1b
	nop
	sw	$zero, MARK($t7)
	jr	$ra
	nop
