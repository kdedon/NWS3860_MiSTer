# TLB: UTLB refill vector, Context/BadVAddr/EntryHi on miss, TLBWR/TLBP/TLBR,
# Mod exception, invalid entry via general vector, ASID match, kseg2 miss.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	mtc0	$zero, $12		# BEV=0: RAM vectors
	nop
	# invalidate all 64 entries: unique kseg0 VPNs never match a mapped access
	li	$t0, 0
	li	$t1, 0x80000000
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
	li	$t0, 0x80200000		# Context.PTEBase (bits 31:21)
	mtc0	$t0, $4
	li	$t0, (5 << 6)		# ASID 5
	mtc0	$t0, $10
	li	$t0, 0x13572468		# backing data at phys 0x20004
	li	$t1, 0xa0020004
	sw	$t0, 0($t1)

	# kuseg miss -> UTLB vector 0x80000000
	EXPECT_EXC 2f
	li	$t5, 0x00123004
miss1:	lw	$t6, 0($t5)
	FAIL	1
2:	LDS	$t1, S_VEC
	CHECK	$t1, 0x000, 2
	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (2<<2), 3
	LDS	$t1, S_BADVA
	CHECK	$t1, 0x00123004, 4
	LDS	$t1, S_EPC
	CHECKL	$t1, miss1, 5
	mfc0	$t1, $10
	nop
	CHECK	$t1, 0x00123000|(5<<6), 6
	mfc0	$t1, $4
	nop
	CHECK	$t1, 0x80200000|(0x123<<2), 7

	# refill with TLBWR (EntryHi already holds VPN|ASID), retry, probe
	li	$t1, 0x00020000 | 0x600	# pfn, D V (not global)
	mtc0	$t1, $2
	nop
	tlbwr
	lw	$t6, 0($t5)
	nop
	CHECK	$t6, 0x13572468, 8
	tlbp
	mfc0	$t1, $0
	nop
	bltz	$t1, f9			# P set = probe failed
	nop
	srl	$t1, 8
	sltiu	$t2, $t1, 8		# Random never selects wired entries 0..7
	bnez	$t2, f10
	nop
	mtc0	$zero, $2
	nop
	tlbr
	mfc0	$t1, $2
	nop
	CHECK	$t1, 0x00020600, 11

	# ASID 6 does not match the non-global entry -> UTLB miss again
	li	$t0, (6 << 6)
	mtc0	$t0, $10
	EXPECT_EXC 3f
	lw	$t6, 0($t5)
	FAIL	12
3:	LDS	$t1, S_VEC
	CHECK	$t1, 0x000, 13
	tlbp				# EntryHi = 0x00123000|asid6: miss
	mfc0	$t1, $0
	nop
	bgez	$t1, f14
	nop

	# V but not D: store -> Mod via general vector
	li	$t0, 0x00200000 | (6 << 6)
	mtc0	$t0, $10
	li	$t1, 0x00021000 | 0x200	# V only
	mtc0	$t1, $2
	li	$t1, (9 << 8)
	mtc0	$t1, $0
	nop
	tlbwi
	EXPECT_EXC 4f
	li	$t5, 0x00200010
	sw	$t0, 0($t5)
	FAIL	15
4:	LDS	$t1, S_VEC
	CHECK	$t1, 0x080, 16
	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (1<<2), 17
	LDS	$t1, S_BADVA
	CHECK	$t1, 0x00200010, 18
	lw	$t6, 0($t5)		# loads are fine
	nop

	# invalid (V=0) entry -> TLBL via general vector, not UTLB
	li	$t0, 0x00300000 | (6 << 6)
	mtc0	$t0, $10
	li	$t1, 0x00022000		# V=0
	mtc0	$t1, $2
	li	$t1, (10 << 8)
	mtc0	$t1, $0
	nop
	tlbwi
	EXPECT_EXC 5f
	li	$t5, 0x00300000
	lw	$t6, 0($t5)
	FAIL	19
5:	LDS	$t1, S_VEC
	CHECK	$t1, 0x080, 20
	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (2<<2), 21

	# kseg2 miss -> general vector, TLBS for a store
	EXPECT_EXC 6f
	li	$t5, 0xc0001000
	sw	$zero, 0($t5)
	FAIL	22
6:	LDS	$t1, S_VEC
	CHECK	$t1, 0x080, 23
	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (3<<2), 24
	PASS
f9:	FAIL	9
f10:	FAIL	10
f14:	FAIL	14
