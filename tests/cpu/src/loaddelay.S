# R3000 load delay slot: no interlock, delay-slot write wins, LWL/LWR merge
# with the in-flight load, MFC0 delay, back-to-back loads to one register.
#include "../r3k_test.inc"
	.data
d:	.word	0x44332211, 0x88776655
	.text
	.globl	test_main
test_main:
	la	$t0, d
	li	$t1, 0xaaaa
	lw	$t1, 0($t0)
	move	$t2, $t1		# sees the old value
	nop
	CHECK	$t2, 0xaaaa, 1
	CHECK	$t1, 0x44332211, 2

	li	$t1, 5
	lw	$t1, 0($t0)
	li	$t1, 7			# delay-slot write wins over the load
	nop
	CHECK	$t1, 7, 3

	li	$t1, 0xdeadbeef		# unaligned word at d+1 without a nop: LWL sees LWR's result
	lwr	$t1, 1^BX($t0)
	lwl	$t1, 4^BX($t0)
	nop
	CHECK	$t1, 0x55443322, 4

	li	$t1, 0xdeadbeef
	lwl	$t1, 2^BX($t0)		# bytes 0..2 -> high three
	nop
	CHECK	$t1, 0x332211ef, 5
	li	$t1, 0xdeadbeef
	lwr	$t1, 2^BX($t0)		# bytes 2..3 -> low two
	nop
	CHECK	$t1, 0xdead4433, 6

	li	$t3, 0x01020304		# SWL/SWR
	la	$t4, 0xa0020000
	sw	$zero, 0($t4)
	sw	$zero, 4($t4)
	swr	$t3, 1^BX($t4)
	swl	$t3, 4^BX($t4)
	lw	$t5, 0($t4)
	lw	$t6, 4($t4)
	nop
	CHECK	$t5, 0x02030400, 7
	CHECK	$t6, 0x00000001, 8

	lb	$t5, 7^BX($t0)		# sign extension
	lbu	$t6, 7^BX($t0)
	lh	$t7, 6^HX($t0)
	lhu	$t3, 6^HX($t0)
	nop
	CHECK	$t5, 0xffffff88, 9
	CHECK	$t6, 0x88, 10
	CHECK	$t7, 0xffff8877, 11
	CHECK	$t3, 0x8877, 12

	li	$t1, 0x55
	mfc0	$t1, $15		# PRId; MFC0 has a delay slot
	move	$t2, $t1
	nop
	CHECK	$t2, 0x55, 13

	EXPECT_EXC 1f			# unaligned LW -> AdEL with BadVAddr
lw_bad:	lw	$t1, 2($t0)
	FAIL	14
1:	LDS	$t3, S_CAUSE
	andi	$t3, 0x7c
	CHECK	$t3, (4<<2), 15
	LDS	$t3, S_BADVA
	la	$t4, d+2
	bne	$t3, $t4, 2f
	nop
	EXPECT_EXC 3f			# unaligned SH -> AdES
	sh	$t1, 1($t0)
	FAIL	16
2:	FAIL	17
3:	LDS	$t3, S_CAUSE
	andi	$t3, 0x7c
	CHECK	$t3, (5<<2), 18

	la	$t0, d			# load in a branch delay slot keeps its load delay
	li	$t4, 0
	b	1f
	lw	$t4, 0($t0)
1:	move	$t5, $t4
	CHECK	$t5, 0, 19
	CHECK	$t4, 0x44332211, 20

	li	$t4, 1			# back-to-back loads to one register: the second wins
	lw	$t4, 0($t0)
	lw	$t4, 4($t0)
	nop
	CHECK	$t4, 0x88776655, 21

	li	$t4, 1			# the first load is not cancelled by the second
	lw	$t4, 0($t0)
	lw	$t4, 4($t0)
	move	$t5, $t4		# second instruction after the first load
	move	$t6, $t4
	CHECK	$t5, 0x44332211, 22
	CHECK	$t6, 0x88776655, 23
	PASS
