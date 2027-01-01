# KU/IE three-level stack, RFE, user mode via a TLB-mapped kuseg page,
# CpU for COP0 in user mode, AdEL for kseg access from user mode, SYSCALL.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	# push on exception: KUo/IEo are lost, others shift left by 2
	li	$t0, SR_BEV | 0x24		# KUo=1, IEp=1
	mtc0	$t0, $12
	nop
	EXPECT_EXC 1f
sc1:	syscall
	FAIL	1
1:	LDS	$t1, S_SR
	andi	$t1, 0x3f
	CHECK	$t1, 0x10, 2			# pushed (0x24<<2)&0x3c
	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (8<<2), 3
	LDS	$t1, S_EPC
	CHECKL	$t1, sc1, 4
	LDS	$t1, S_VEC
	CHECK	$t1, 0x180, 5
	mfc0	$t1, $12			# after RFE: old/prev unchanged, cur <- prev
	nop
	andi	$t1, 0x3f
	CHECK	$t1, 0x14, 6

	# copy user_code to RAM page 0x30000 and map virtual page 0x00400000 to it
	la	$t0, user_code
	li	$t1, 0xa0030000
	li	$t2, 10
1:	lw	$t3, 0($t0)
	addiu	$t0, 4
	sw	$t3, 0($t1)
	addiu	$t2, -1
	bnez	$t2, 1b
	addiu	$t1, 4
	li	$t2, 0x00030000 | 0x300	# V G, cached
	mtc0	$t2, $2
	li	$t3, 0x00400000
	mtc0	$t3, $10
	mtc0	$zero, $0
	nop
	tlbwi
	move	$s0, $t3			# s0 = user VA of user_code

	# 1: COP0 from user mode with CU0=0 -> CpU, CE=0
	EXPECT_EXC_K 2f
	li	$t0, SR_BEV | SR_KUp
	mtc0	$t0, $12
	nop
	jr	$s0
	rfe
2:	LDS	$t1, S_CAUSE
	li	$t2, 0x3000007c
	and	$t1, $t1, $t2
	CHECK	$t1, (11<<2), 10
	LDS	$t1, S_EPC
	bne	$t1, $s0, f11
	nop
	LDS	$t1, S_SR
	andi	$t1, 0x3f
	CHECK	$t1, 0x08, 12			# KUp=1 (came from user), KUc=0

	# 2: SYSCALL from user
	EXPECT_EXC_K 3f
	li	$t0, SR_BEV | SR_KUp
	mtc0	$t0, $12
	addiu	$t4, $s0, 8
	jr	$t4
	rfe
3:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (8<<2), 13

	# 3: user load from kseg0 -> AdEL, BadVAddr
	EXPECT_EXC_K 4f
	li	$t0, SR_BEV | SR_KUp
	mtc0	$t0, $12
	addiu	$t4, $s0, 16
	jr	$t4
	rfe
4:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (4<<2), 14
	LDS	$t1, S_BADVA
	CHECK	$t1, 0x80000000, 15
	PASS
f11:	FAIL	11

	.align	4
user_code:
	mfc0	$t0, $12		# +0  CpU
	nop
	syscall				# +8
	nop
	lui	$t0, 0x8000		# +16
	lw	$t0, 0($t0)		# AdEL
	nop
	syscall				# not reached
	nop
