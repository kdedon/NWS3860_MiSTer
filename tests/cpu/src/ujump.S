# User-mode jumps to kernel space: AdEL at the target, BadVAddr = EPC =
# target, and no bus cycle for the fetch (the bench fails any instruction
# fetch from the test device). Targets in kseg1 and kseg0 (both the test
# device page), kseg2, and a kernel jump whose delay-slot RFE returns to
# user mode. Uncached LB/LH/LWL/LWR/LW read only their bytes (the bench
# checks the bus byte enables).
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	# user page at 0x00400000: jr a1; nop
	la	$t0, user_code
	li	$t1, 0xa0030000
	li	$t2, 4
1:	lw	$t3, 0($t0)
	addiu	$t0, 4
	sw	$t3, 0($t1)
	addiu	$t2, -1
	bnez	$t2, 1b
	addiu	$t1, 4
	li	$t2, 0x00030000 | 0x300		# V D, cached
	mtc0	$t2, $2
	li	$t3, 0x00400000
	mtc0	$t3, $10
	mtc0	$zero, $0
	nop
	tlbwi
	move	$s0, $t3

	li	$a1, 0xbff00008			# kseg1
	jal	ujump
	li	$s1, 10
	li	$a1, 0x9ff00008			# kseg0
	jal	ujump
	li	$s1, 20
	li	$a1, 0xc0000010			# kseg2
	jal	ujump
	li	$s1, 30

	# kernel jr to kseg1 with RFE in the delay slot: the target runs in user mode
	li	$a1, 0xbff00010
	li	$s1, 40
	EXPECT_EXC_K 2f
	li	$t0, SR_BEV | SR_KUp
	mtc0	$t0, $12
	nop
	jr	$a1
	rfe
2:	jal	check
	nop

	# uncached partial loads from the test device and from RAM
	li	$t0, TESTDEV
	lb	$t1, 8($t0)
	lbu	$t1, 9($t0)
	lh	$t1, 10($t0)
	lhu	$t1, 8($t0)
	lw	$t1, 8($t0)
	li	$t0, 0xa0030000
	lwl	$t1, 1($t0)
	lwr	$t1, 1($t0)
	lwl	$t1, 6($t0)
	lwr	$t1, 7($t0)
	lb	$t1, 3($t0)
	lh	$t1, 2($t0)
	nop
	PASS

	# run the user page with a1 as the target; s1 = failure code base
ujump:	move	$s2, $ra
	EXPECT_EXC_K 1f
	li	$t0, SR_BEV | SR_KUp
	mtc0	$t0, $12
	nop
	jr	$s0
	rfe
1:	jal	check
	nop
	jr	$s2
	nop

	# AdEL with EPC = BadVAddr = a1
check:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	li	$t2, 4 << 2
	bne	$t1, $t2, 9f
	nop
	LDS	$t1, S_EPC
	bne	$t1, $a1, 8f
	nop
	LDS	$t1, S_BADVA
	bne	$t1, $a1, 7f
	nop
	jr	$ra
	nop
9:	j	test_fail
	move	$a0, $s1
8:	j	test_fail
	addiu	$a0, $s1, 1
7:	j	test_fail
	addiu	$a0, $s1, 2

user_code:
	jr	$a1
	nop
	nop
	nop
