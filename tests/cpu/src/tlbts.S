# SR.TS (TLB shutdown) is set by a multiple match only in an access the
# program makes: a fetch ahead of a faulting load does not set it, TLBP
# does. TS_FETCH / TS_DATA: a fetch / load through a doubly mapped page.
#include "../r3k_test.inc"

	.macro	TSCHK val, n
	mfc0	$t1, $12
	nop
	li	$t2, 1 << 21
	and	$t1, $t1, $t2
	CHECK	$t1, \val, \n
	.endm

	.text
	.globl	test_main
test_main:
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

	# 0x00c00000 -> 0x44000; 0x00c01000 -> 0x45000 twice (entries 40, 9)
	.macro	TLBSET idx, vpn, lo
	li	$t0, \vpn
	mtc0	$t0, $10
	li	$t0, \lo
	mtc0	$t0, $2
	li	$t0, \idx << 8
	mtc0	$t0, $0
	nop
	tlbwi
	.endm
	TLBSET	5, 0x00c00000, 0x00044700
	TLBSET	40, 0x00c01000, 0x00045700
	TLBSET	9, 0x00c01000, 0x00045700

	# page 0x44000 ends with a faulting load; page 0x45000 returns
	la	$t0, tail
	li	$t1, 0xa0044ff4
	li	$t2, 3
1:	lw	$t3, 0($t0)
	addiu	$t2, -1
	sw	$t3, 0($t1)
	addiu	$t0, 4
	bnez	$t2, 1b
	addiu	$t1, 4
	la	$t0, ret
	lw	$t3, 0($t0)
	lw	$t4, 4($t0)
	sw	$t3, 0($t1)
	sw	$t4, 4($t1)
	TSCHK	0, 1

	# the load takes DBE while the next page is being fetched
	li	$s3, BERR
	li	$s2, 0x00c00ff4
	EXPECT_EXC 1f
	jr	$s2
	nop
	FAIL	2
1:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, 7 << 2, 3
	LDS	$t1, S_EPC
	CHECK	$t1, 0x00c00ff4, 4
	TSCHK	0, 5

#if defined(TS_FETCH)
	la	$s5, 1f
	li	$s2, 0x00c01000
	jr	$s2
	nop
	FAIL	10
1:	TSCHK	1 << 21, 11
#elif defined(TS_DATA)
	li	$s2, 0x00c01000
	lw	$t3, 0($s2)
	nop
	CHECK	$t3, 0x02a00008, 20
	TSCHK	1 << 21, 21
#else
	li	$t0, 0x00c01000
	mtc0	$t0, $10
	nop
	tlbp
	nop
	mfc0	$t1, $0
	nop
	CHECK	$t1, 9 << 8, 30		# lowest index
	TSCHK	1 << 21, 31
#endif
	li	$t0, SR_BEV
	mtc0	$t0, $12		# TS is read-only
	nop
	TSCHK	1 << 21, 40
	PASS

tail:	lw	$t3, 0($s3)
	nop
	nop
ret:	jr	$s5
	nop
