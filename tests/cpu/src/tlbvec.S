# TLB exception vectors and causes: UTLB refill vs general vector with BEV
# clear and set, data and fetch misses, misses and Mod in delay slots, a
# fetch miss on a delay slot across a page boundary.
#include "../r3k_test.inc"

	# exception code, vector, EPC: check the recorded exception
	.macro	TCHK cause, vec, n
	LDS	$t1, S_CAUSE
	li	$t2, 0x8000007c
	and	$t1, $t1, $t2
	CHECK	$t1, \cause, \n
	LDS	$t1, S_VEC
	CHECK	$t1, \vec, \n+1
	.endm

	.text
	.globl	test_main
test_main:
	mtc0	$zero, $12		# BEV = 0
	li	$t0, 0
	li	$t1, 0x80000000		# unique kseg0 VPNs never match
1:	mtc0	$t1, $10
	mtc0	$zero, $2
	sll	$t2, $t0, 8
	mtc0	$t2, $0
	nop
	tlbwi
	addiu	$t0, 1
	addiu	$t1, 0x1000
	sltiu	$t2, $t0, 64
	bnez	$t2, 1b
	nop
	li	$t0, 0x80200000
	mtc0	$t0, $4			# Context.PTEBase
	li	$t0, 3 << 6
	mtc0	$t0, $10		# ASID 3

	# load miss with BEV set: UTLB vector 0xbfc00100
	li	$t0, SR_BEV
	mtc0	$t0, $12
	li	$s0, 0x00500004
	EXPECT_EXC 1f
2:	lw	$t3, 0($s0)
	FAIL	1
1:	TCHK	2<<2, 0x100, 2
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b, 4
	LDS	$t1, S_BADVA
	bne	$t1, $s0, f5
	mfc0	$t1, $4
	nop
	CHECK	$t1, 0x80201400, 6
	mfc0	$t1, $10
	nop
	CHECK	$t1, 0x005000c0, 7	# VPN of the miss, ASID kept
	mtc0	$zero, $12

	# store miss: UTLB vector 0x80000000, TLBS
	EXPECT_EXC 1f
	sw	$t3, 0($s0)
	FAIL	10
1:	TCHK	3<<2, 0x000, 11

	# load miss in a delay slot
	EXPECT_EXC 1f
2:	beq	$zero, $zero, 3f
	lw	$t3, 0($s0)
3:	FAIL	20
1:	TCHK	0x80000000|(2<<2), 0x000, 21
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b, 23

	# V, not D: stores raise Mod via the general vector, loads work
	li	$t0, 0x00600000 | (3 << 6)
	mtc0	$t0, $10
	li	$t0, 0x00040000 | 0x200	# V
	mtc0	$t0, $2
	li	$t0, 5 << 8
	mtc0	$t0, $0
	nop
	tlbwi
	li	$s1, 0x00600010
	lw	$t3, 0($s1)
	EXPECT_EXC 1f
	sb	$t3, 1($s1)
	FAIL	30
1:	TCHK	1<<2, 0x080, 31
	LDS	$t1, S_BADVA
	addiu	$t2, $s1, 1
	bne	$t1, $t2, f33
	EXPECT_EXC 1f
2:	bne	$zero, $zero, 3f
	swl	$t3, 0($s1)
3:	FAIL	34
1:	TCHK	0x80000000|(1<<2), 0x080, 35
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b, 37

	# fetch miss: EPC = BadVAddr = target
	li	$s2, 0x00800000
	EXPECT_EXC 1f
	jr	$s2
	nop
	FAIL	40
1:	TCHK	2<<2, 0x000, 41
	LDS	$t1, S_EPC
	bne	$t1, $s2, f43
	LDS	$t1, S_BADVA
	bne	$t1, $s2, f43

	# kseg2 fetch miss: general vector
	li	$s2, 0xc0800000
	EXPECT_EXC 1f
	jr	$s2
	nop
	FAIL	44
1:	TCHK	2<<2, 0x080, 45

	# jr at the end of a mapped page; its delay slot is on an unmapped page
	li	$t0, 0x02a00008		# jr s5
	li	$t1, 0xa0041ffc
	sw	$t0, 0($t1)
	li	$t0, 0x00900000 | (3 << 6)
	mtc0	$t0, $10
	li	$t0, 0x00041000 | 0x200
	mtc0	$t0, $2
	li	$t0, 6 << 8
	mtc0	$t0, $0
	nop
	tlbwi
	la	$s5, f50
	li	$s2, 0x00900ffc
	EXPECT_EXC 1f
	jr	$s2
	nop
	FAIL	51
1:	TCHK	0x80000000|(2<<2), 0x000, 52
	LDS	$t1, S_EPC
	bne	$t1, $s2, f54
	LDS	$t1, S_BADVA
	addiu	$s2, 4
	bne	$t1, $s2, f54

	PASS
f5:	FAIL	5
f33:	FAIL	33
f43:	FAIL	43
f50:	FAIL	50
f54:	FAIL	54
