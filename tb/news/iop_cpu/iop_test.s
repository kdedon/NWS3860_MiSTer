; n38_iop_cpu test program. The bench holds RAM at 0-FFFFF, the same RAM as
; test-and-set at 08000000, a bus error at 30000000-3FFFFFFF (switchable) and
; its registers at 22000000. Build: vasmm68k_mot -Fbin -m68030 -m68851 -no-opt

RES	equ	$22000000	; long write: $600D0000 pass, else test number
IRQ	equ	$22000004	; long write: level<<8 | vector (0 autovector)
BEOFF	equ	$22000008	; long write: 1 makes 3xxxxxxx RAM
RMWS	equ	$2200000C	; long read: locked cycles so far
RSTS	equ	$22000010	; long read: RESET pulses so far
BYTES	equ	$22000014	; read/write: four byte lanes
BAD	equ	$30000000
TAS1	equ	$08020000
ROOT	equ	$10000		; tables
TABB	equ	$11000
TABL	equ	$11800
TABC	equ	$12000

vecs	equ	$20000
hits	equ	$2000		; exceptions taken
ssw	equ	$2004
fadr	equ	$2008
vofs	equ	$200C
mode	equ	$2010		; 0 clear DF, 1 rerun, 2 map the page

tfail	macro
	move.l	#\1,RES
	bra	*
	endm
eq	macro			; value, expected, test
	cmp.l	#\2,\1
	beq.s	ok\@
	tfail	\3
ok\@:
	endm

	org	0
	dc.l	$8000,start
	dcb.l	254,other
	org	$400
start:
	lea	vecs,a0
	move.w	#255,d0
vl:	move.l	#other,(a0)+
	dbf	d0,vl
	lea	vecs,a0
	movec	a0,vbr
	move.l	#berr,8(a0)
	move.l	#fline,44(a0)
	move.l	#irq,27*4(a0)
	move.l	#irq,$50*4(a0)
	move.l	#$0809,d0
	movec	d0,cacr

; 1-9 integer and byte lanes
	moveq	#0,d0
	move.w	#99,d1
	ext.l	d1
s1:	add.l	d1,d0
	dbf	d1,s1
	eq	d0,4950,1
	move.l	#-123456,d0
	muls.l	#1000,d0
	divs.l	#777,d0
	eq	d0,-158888,2
	move.l	#$11223344,$3000
	move.l	#$55667788,$3004
	move.l	$3001,d0
	eq	d0,$22334455,3
	move.w	$3003,d0
	and.l	#$ffff,d0
	eq	d0,$4455,4
	move.l	#$A1B2C3D4,$3002
	move.l	$3000,d0
	eq	d0,$1122A1B2,5
	move.l	$3004,d0
	eq	d0,$C3D47788,6
	move.b	#$12,BYTES+1
	move.b	#$34,BYTES+2
	move.b	#$56,BYTES+3
	move.b	#$01,BYTES
	move.l	BYTES,d0
	eq	d0,$01123456,7
	move.w	#$beef,BYTES+1
	move.l	BYTES,d0
	eq	d0,$01beef56,8
	bfextu	$3001{4:12},d0
	eq	d0,$2A1,9

; 10-14 bus error on a read, completed by the handler with DF clear
	clr.l	hits
	clr.l	vofs
	clr.l	mode
	moveq	#0,d0
	move.l	BAD,d1
	eq	d0,1,10
	move.l	hits,d2
	eq	d2,1,11
	move.l	fadr,d2
	eq	d2,BAD,12
	move.l	vofs,d2
	and.l	#$fff,d2
	eq	d2,8,13
	move.w	BAD+6,d1
	move.l	hits,d2
	eq	d2,2,14

; 15-18 bus error rerun: the handler lifts the cause
	move.l	#1,mode
	move.l	#$CAFE1234,$5000
	move.l	BAD+$5000,d1
	move.l	hits,d2
	eq	d2,3,15
	eq	d1,$CAFE1234,16
	clr.l	BEOFF
	move.l	#$0BADF00D,BAD+$5004
	nop
	move.l	hits,d2
	eq	d2,4,17
	move.l	$5004,d1
	eq	d1,$0BADF00D,18
	clr.l	BEOFF

; 20-39 the mrx translation setup: 4 KB pages, A 2, B 8, C 10 bits, both
; descriptor sizes, upper and lower limits
	lea	ROOT,a0
	move.l	#$0000fc02,(a0)+	; 00000000: short table, B index 0 only
	move.l	#TABB,(a0)+
	move.l	#$8001fc02,(a0)+	; 40000000: B index 1 and up
	move.l	#TABB,(a0)+
	move.l	#$7ffffc03,(a0)+	; 80000000: long table
	move.l	#TABL,(a0)+
	move.l	#$0000fc02,(a0)+	; C0000000: as 00000000
	move.l	#TABB,(a0)+
	lea	TABB,a0
	move.w	#255,d0
t1:	clr.l	(a0)+
	dbf	d0,t1
	move.l	#TABC+2,TABB
	move.l	#TABC+2,TABB+4
	move.l	#$0004fc02,TABL		; long, short table, C index 0-4
	move.l	#TABC,TABL+4
	lea	TABC,a0
	move.l	#1,d1
	move.w	#255,d0
t2:	move.l	d1,(a0)+		; identity for the first megabyte
	add.l	#$1000,d1
	dbf	d0,t2
	clr.l	TABC+$60*4		; 00060000 not mapped
	move.l	#$00070005,TABC+$61*4	; 00061000 -> 00070000, read only
	move.l	#$77777777,$60010
	move.l	#$70707070,$70010
	lea	crpv,a0
	pmove	(a0),crp
	lea	tt0v,a0
	pmove	(a0),tt0
	lea	tcv,a0
	pmove	(a0),tc
	move.l	$C0003000,d0
	eq	d0,$1122A1B2,20
	move.l	$61010,d0
	eq	d0,$70707070,21
	clr.l	hits
	move.l	#2,mode
	move.l	$60010,d0		; not mapped: handler maps it, rerun
	move.l	hits,d2
	eq	d2,1,22
	eq	d0,$77777777,23
	clr.l	mode
	move.l	#0,$61010		; write protected: dropped
	nop
	move.l	hits,d2
	eq	d2,2,24
	move.l	$70010,d0
	eq	d0,$70707070,25
	lea	$61010,a0
	ptestr	#5,(a0),#7
	pmove	mmusr,$2020
	move.w	$2020,d0
	and.l	#$ffff,d0
	eq	d0,$0803,26		; W, three levels
	move.l	$40403000,d0		; lower limit: index 1 passes
	eq	d0,$1122A1B2,27
	moveq	#0,d0
	move.l	$40003000,d1		; index 0 does not
	eq	d0,1,28
	moveq	#0,d0
	move.l	$00403000,d1		; upper limit: index 1 does not
	eq	d0,1,29
	lea	$00403000,a0
	ptestr	#5,(a0),#7
	pmove	mmusr,$2020
	move.w	$2020,d0
	and.l	#$4400,d0
	eq	d0,$4400,30		; L and I
	move.l	$80003000,d0		; through the long descriptor
	eq	d0,$1122A1B2,31
	moveq	#0,d0
	move.l	$80005000,d1		; past its limit
	eq	d0,1,32
	move.l	#$ABCD0000,$C0004000
	move.l	#$2909,d0		; both caches
	movec	d0,cacr
	move.w	#20,d1
c1:	move.l	$4000,d0
	eq	d0,$ABCD0000,33
	dbf	d1,c1
	move.l	TABC+4*4,d0		; used and modified written back
	eq	d0,$00004019,34
	move.l	#$00070001,TABC+4*4	; remap, PFLUSH and data cache clear
	lea	$4000,a0
	pflush	#0,#0,(a0)
	move.l	#$2909,d0
	movec	d0,cacr
	move.l	#$70700000,$70000
	move.l	$4000,d0
	eq	d0,$70700000,35
	lea	$70000,a0		; TT1 wins over the tables
	ptestw	#5,(a0),#0
	lea	tt1v,a0
	pmove	(a0),tt1
	move.l	$40003000,d0
	eq	d0,$1122A1B2,36
	lea	tcoff,a0
	pmove	(a0),tc
	move.l	$60010,d0
	eq	d0,$77777777,37

; 40-44 interrupts: autovector 3, vector $50 at level 5, STOP
	clr.l	hits
	move.w	#$2000,sr
	move.l	#$0300,IRQ
	bsr	wait
	move.l	hits,d2
	eq	d2,1,40
	move.l	vofs,d2
	eq	d2,27*4,41
	move.l	#$0550,IRQ
	bsr	wait
	move.l	hits,d2
	eq	d2,2,42
	move.l	vofs,d2
	eq	d2,$140,43
	move.w	#$2700,sr
	move.l	#$10300,IRQ		; some time from now
	stop	#$2000
	move.l	hits,d2
	eq	d2,3,44
	move.w	#$2700,sr

; 45-49, 55-58 interrupts with M = 1: frame on the master stack, format 1 on
; the interrupt stack, RTE undoes both; from STOP and from user mode too
	lea	$7000,a1
	movec	a1,msp
	move.l	#trp,vecs+32*4
	move.l	sp,a2
	clr.l	hits
	move.w	#$3000,sr
	move.l	#$0300,IRQ
	moveq	#20,d0
m1:	dbf	d0,m1
	move.l	hits,d2
	eq	d2,1,45
	move.l	vofs,d2
	eq	d2,$106C,46
	move.l	sp,d2
	eq	d2,$7000,47
	moveq	#0,d2
	move.w	$6FFE,d2
	eq	d2,$6C,48
	move.l	#$10300,IRQ
	stop	#$3000
	move.l	hits,d2
	eq	d2,2,49
	move.w	#$1000,sr		; user mode, M = 1
	move.l	#$0550,IRQ
	moveq	#20,d0
m2:	dbf	d0,m2
	trap	#0
	move.l	hits,d2
	eq	d2,3,55
	move.l	vofs,d2
	eq	d2,$1140,56
	cmp.l	a2,sp
	beq.s	m3
	tfail	57
m3:	movec	msp,d2
	eq	d2,$7000,58

; 50-54 locked cycles
	move.l	RMWS,d2
	clr.l	$20400
	tas	TAS1+$400
	bpl.s	k1
	tfail	50
k1:	move.l	$20400,d0
	eq	d0,$80000000,51
	move.l	#5,d0
	move.l	#9,d1
	move.l	#5,$3010
	cas.l	d0,d1,$3010
	move.l	$3010,d3
	eq	d3,9,52
	cas.l	d0,d1,$3010
	eq	d0,9,53
	move.l	RMWS,d3
	sub.l	d2,d3
	eq	d3,5,54			; TAS 2, CAS 2, CAS without a match 1

; 60-64 RESET, F-line, coprocessor space
	reset
	move.l	RSTS,d0
	eq	d0,1,60
	clr.l	hits
	dc.w	$f200,$0000
	move.l	hits,d2
	eq	d2,1,61
	move.l	vofs,d2
	eq	d2,44,62
	clr.l	mode
	moveq	#7,d0
	movec	d0,sfc
	moveq	#0,d0
	moves.l	$00022000,d1		; nobody there
	eq	d0,1,63
	move.l	#$600D0000,RES
	bra	*

wait:	moveq	#20,d0
w1:	dbf	d0,w1
	rts

berr:	move.l	a0,-(sp)
	move.l	d1,-(sp)
	addq.l	#1,hits
	move.w	8+10(sp),ssw
	move.l	8+16(sp),fadr
	move.w	8+6(sp),vofs+2
	move.l	mode,d1
	beq.s	b0
	subq.l	#1,d1
	beq.s	b1
	move.l	#$00060001,TABC+$60*4
	move.l	8+16(sp),a0
	pflush	#0,#0,(a0)
	bra.s	b9
b1:	move.l	#1,BEOFF
	bra.s	b9
b0:	and.w	#$feff,8+10(sp)
	moveq	#1,d0
b9:	move.l	(sp)+,d1
	move.l	(sp)+,a0
	rte
fline:	addq.l	#1,hits
	move.w	6(sp),vofs+2
	addq.l	#4,2(sp)
	rte
irq:	addq.l	#1,hits
	move.w	6(sp),vofs+2
	clr.l	IRQ
	nop
	rte
trp:	move.w	#$2700,(sp)		; back as supervisor, M = 0
	rte
other:	move.w	6(sp),d0
	and.l	#$fff,d0
	or.l	#$10000,d0
	move.l	d0,RES
	bra	*

	cnop	0,16
crpv:	dc.l	$00040003,ROOT
tt0v:	dc.l	$201f8543		; 20000000-3FFFFFFF, no cache
tt1v:	dc.l	$40008543		; 40000000-40FFFFFF -> itself: bench RAM
tcv:	dc.l	$80c028a0
tcoff:	dc.l	$00c028a0
