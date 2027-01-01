# Write buffer: stores retire into it, CpCond0 is "empty" (BC0F loops until
# it drains), reads wait for it so they see earlier stores (also to a
# device), partial stores keep their byte lanes, a full buffer stalls, and
# a write bus error is no exception but counted by the test device.
#include "../r3k_test.inc"
	.equ	WBERR, 0x18

	.text
	.globl	test_main
test_main:
	lui	$s7, %hi(TESTDEV)
	li	$s0, 0xa0040000		# uncached RAM
	li	$s1, 0x80040000		# its cached view

	# wbflush: BC0F spins while stores are buffered
	li	$t0, 0x11111111
	sw	$t0, 0($s0)
	sw	$t0, 4($s0)
	sw	$t0, 8($s0)
	sw	$t0, 12($s0)
	li	$s2, 0
1:	bc0f	1b
	addiu	$s2, 1
	bc0t	2f
	nop
	FAIL	1
2:	lw	$t1, 12($s0)
	nop
	CHECK	$t1, 0x11111111, 2

	# read after write to a device register: the read sees the write
	li	$t0, 0x20
	sw	$t0, IRQSET($s7)
	lw	$t1, IRQSET($s7)
	nop
	andi	$t1, 0x3f
	CHECK	$t1, 0x20, 3
	sw	$t0, IRQCLR($s7)
	lw	$t1, IRQSET($s7)
	nop
	andi	$t1, 0x3f
	CHECK	$t1, 0, 4

	# a full buffer stalls stores: 16 in a row, then read them back
	move	$t2, $s0
	li	$t0, 0
3:	sw	$t0, 0x100($t2)
	addiu	$t0, 1
	sltiu	$t1, $t0, 16
	bnez	$t1, 3b
	addiu	$t2, 4
	li	$t0, 0
	move	$t2, $s0
4:	lw	$t1, 0x100($t2)
	nop
	bne	$t1, $t0, f5
	addiu	$t0, 1
	sltiu	$t1, $t0, 16
	bnez	$t1, 4b
	addiu	$t2, 4

	# partial stores through the buffer, read back cached and uncached
	li	$t0, 0x44332211
	sw	$t0, 0x200($s0)
	li	$t0, 0xaa
	sb	$t0, 0x201^BX($s0)
	li	$t0, 0xbbcc
	sh	$t0, 0x202^HX($s0)
	li	$t0, 0xdd
	sb	$t0, 0x200^BX($s0)
	lw	$t1, 0x200($s0)
	nop
	CHECK	$t1, 0xbbccaadd, 6
	lw	$t1, 0x200($s1)
	nop
	CHECK	$t1, 0xbbccaadd, 7
	sh	$zero, 0x200^HX($s1)	# cached hit: line and memory merge
	lw	$t1, 0x200($s0)
	nop
	CHECK	$t1, 0xbbcc0000, 8
	lw	$t1, 0x200($s1)
	nop
	CHECK	$t1, 0xbbcc0000, 9

	# write bus errors: no exception, counted once each
	lw	$s3, WBERR($s7)
	li	$t0, BERR
	sw	$zero, 0($t0)
	sb	$zero, 5($t0)
	sw	$zero, 0x10($s0)	# a good write behind them
5:	bc0f	5b
	nop
	lw	$t1, WBERR($s7)
	nop
	subu	$t1, $s3
	CHECK	$t1, 2, 10
	PASS
f5:	FAIL	5
