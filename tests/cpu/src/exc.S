# Every non-TLB ExcCode, each with Cause, EPC and (where defined) BadVAddr,
# then again in a branch delay slot (BD set, EPC = branch), for taken and
# not-taken branches.
#include "../r3k_test.inc"

	# Cause (BD, CE, ExcCode) and EPC of the recorded exception
	.macro	XCHK cause, epc, n
	LDS	$t1, S_CAUSE
	li	$t2, 0xb000007c		# BD, CE, ExcCode
	and	$t1, $t1, $t2
	CHECK	$t1, \cause, \n
	LDS	$t1, S_EPC
	CHECKL	$t1, \epc, \n+100
	.endm

	# one exception-raising instruction, alone and in three delay slots
	.macro	XALL insn, cause, n, setup=nop
	EXPECT_EXC 1f
	\setup
2:	\insn
	FAIL	\n
1:	XCHK	\cause, 2b, \n
	EXPECT_EXC 1f
	\setup
2:	beq	$zero, $zero, 3f	# taken
	\insn
3:	FAIL	\n+1
1:	XCHK	(\cause)|0x80000000, 2b, \n+1
	EXPECT_EXC 1f
	\setup
2:	bne	$zero, $zero, 3f	# not taken
	\insn
3:	FAIL	\n+2
1:	XCHK	(\cause)|0x80000000, 2b, \n+2
	EXPECT_EXC 1f
	\setup
2:	jal	3f
	\insn
3:	FAIL	\n+3
1:	XCHK	(\cause)|0x80000000, 2b, \n+3
	.endm

	.text
	.globl	test_main
test_main:
	li	$s0, 0x7fffffff
	li	$s1, BERR
	XALL	syscall, 8<<2, 10
	XALL	break, 9<<2, 20
	XALL	".word 0xfc000000", 10<<2, 30			# RI: opcode 0x3f
	XALL	".word 0x44020000", (1<<28)|(11<<2), 40	# cfc1, CU1 = 0
	XALL	".word 0x48000000", (2<<28)|(11<<2), 50	# mfc2, CU2 = 0
	XALL	"add $t3, $s0, $s0", 12<<2, 60
	XALL	"addi $t3, $s0, 1", 12<<2, 70
	XALL	"lw $t3, 1($zero)", 4<<2, 80
	LDS	$t1, S_BADVA
	CHECK	$t1, 1, 89
	XALL	"lh $t3, 0x7fff($zero)", 4<<2, 90
	XALL	"sw $t3, 2($zero)", 5<<2, 100
	LDS	$t1, S_BADVA
	CHECK	$t1, 2, 109
	XALL	"sh $t3, 3($zero)", 5<<2, 110
	XALL	"lw $t3, 0($s1)", 7<<2, 120

	# fetch errors: EPC = BadVAddr = the bad PC
	EXPECT_EXC 1f
	la	$t0, 2f + 2
	jr	$t0
	nop
2:	FAIL	130
1:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, 4<<2, 131
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b + 2, 132
	LDS	$t1, S_BADVA
	CHECKL	$t1, 2b + 2, 133

	EXPECT_EXC 1f
	jr	$s1
	nop
	FAIL	140
1:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, 6<<2, 141
	LDS	$t1, S_EPC
	bne	$t1, $s1, f142
	nop

	# software interrupt, taken right after IEc is set; resume with IEc = 0
	EXPECT_EXC_K 1f
	li	$t0, 0x100
	mtc0	$t0, $13
	li	$t0, SR_BEV | 0x100 | SR_IEc
	mtc0	$t0, $12
2:	nop
	FAIL	150
1:	mtc0	$zero, $13
	li	$t0, SR_BEV
	mtc0	$t0, $12
	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, 0, 151
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b, 152
	PASS
f142:	FAIL	142
