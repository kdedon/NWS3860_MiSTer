/* memt: memory test for NEWS-OS 4.1R. Run as root in /export, /dev/rsd00f.
 *      cc -O memt.c -o memt; memt <processes> <MB of file> <passes> [raw device]
 *
 * Each process holds 3.75 MB, which takes 4 MB of swap space. It fills them
 * with a pattern, checks it, turns every word over, checks that, turns it back
 * and checks again. The patterns: a number that no other word has, and
 * 0000ffff next to ffff0000.
 * The file memt.dat stays in the kernel's buffers, which take the rest of the
 * memory; it is read and checked beside that, with other contents in each half
 * of the passes.
 * One more process reads the same file from the disk without the buffers.
 */
#include <sys/types.h>
#include <sys/time.h>
#include <sys/stat.h>
#include <stdio.h>
#include <signal.h>
#include <errno.h>

#define MB      1048576
#define PART    0x3c0000        /* bytes a process; with its data below what swap gives in one more step */
#define MAXP    24
#define CHUNK   65536
#define STEP    0x9e3779b9
#define MAGIC   0x4d544d54

typedef unsigned int word;

int cmd[MAXP][2], rep[2], bad, np;
int pid[MAXP + 1];              /* the last one is the disk reader */
int parent;
extern int errno;
word buf[CHUNK / 4];
struct timeval t0;

double now()
{
	struct timeval t;
	gettimeofday(&t, (struct timezone *)0);
	return t.tv_sec - t0.tv_sec + t.tv_usec / 1e6;
}

die(s)
char *s;
{
	int i;
	perror(s);
	if (getpid() != parent) _exit(2);
	for (i = 0; i <= MAXP; i++) if (pid[i]) kill(pid[i], SIGKILL);
	printf("memt: FAIL, not finished\n");
	exit(2);
}

/* first value and step of the pattern; the second one turns over with the step */
word first(k, kind)
{
	return kind ? 0x0000ffff : (word)k * 0x1000193 + 0x2545f491;
}

complain(who, at, got, want)
word got, want;
{
	if (bad++ < 5) printf("BAD %s, byte %x: %08x, not %08x\n", who, at, got, want);
}

/* op: f fill, c check, i check and turn over, n check turned over and turn back */
work(k, op, kind, p, n)
register word *p;
{
	register word v = first(k, kind), *e = p + n, *q = p;
	char who[20];

	sprintf(who, "process %d", k);
	if (op == 'f') {
		if (kind) for (; q < e; q++) { *q = v; v = ~v; }
		else      for (; q < e; q++) { *q = v; v += STEP; }
	} else if (op == 'c') {
		if (kind) for (; q < e; q++) { if (*q != v) complain(who, (char *)q - (char *)p, *q, v); v = ~v; }
		else      for (; q < e; q++) { if (*q != v) complain(who, (char *)q - (char *)p, *q, v); v += STEP; }
	} else if (op == 'i') {
		if (kind) for (; q < e; q++) { if (*q != v) complain(who, (char *)q - (char *)p, *q, v); *q = ~v; v = ~v; }
		else      for (; q < e; q++) { if (*q != v) complain(who, (char *)q - (char *)p, *q, v); *q = ~v; v += STEP; }
	} else {
		if (kind) for (; q < e; q++) { if (*q != ~v) complain(who, (char *)q - (char *)p, *q, ~v); *q = v; v = ~v; }
		else      for (; q < e; q++) { if (*q != ~v) complain(who, (char *)q - (char *)p, *q, ~v); *q = v; v += STEP; }
	}
}

child(k)
{
	char c[2], *sbrk();
	word *p;

	p = (word *)sbrk(PART + 8);
	if ((int)p == -1) p = 0;
	else p = (word *)(((int)p + 7) & ~7);
	for (;;) {
		if (p == 0) bad = -1;
		if (write(rep[1], (char *)&bad, 4) != 4 || p == 0) _exit(1);
		bad = 0;
		if (read(cmd[k][0], c, 2) != 2 || c[0] == 'q') _exit(0);
		work(k, c[0], c[1], p, PART / 4);
	}
}

/* one answer of each process */
answers()
{
	int i, b;
	for (i = 0; i < np; i++) {
		if (read(rep[0], (char *)&b, 4) != 4) die("a process is gone");
		if (b < 0) die("process memory, swap space is the limit");
		bad += b;
	}
}

/* a sector of memt.dat: magic, seed, number, then numbers made of both */
sector(p, seed, n)
register word *p;
word seed;
{
	register word v = seed + n * 0x10001, *e = p + 128;
	*p++ = MAGIC; *p++ = seed; *p++ = n;
	for (; p < e; p++) { *p = v; v += STEP; }
}

looksec(who, p, seed, n)
char *who;
register word *p;
word seed;
{
	register word v = seed + n * 0x10001;
	register int i;
	if (p[0] != MAGIC) complain(who, n * 512, p[0], MAGIC);
	if (p[1] != seed) complain(who, n * 512 + 4, p[1], seed);
	if (p[2] != n) complain(who, n * 512 + 8, p[2], n);
	for (i = 3; i < 128; i++) { if (p[i] != v) complain(who, n * 512 + i * 4, p[i], v); v += STEP; }
}

writefile(mb, seed)
word seed;
{
	int f, i, n = 0, left = mb * (MB / CHUNK);
	if ((f = creat("memt.dat", 0600)) < 0) die("memt.dat");
	while (left--) {
		for (i = 0; i < CHUNK / 512; i++) sector(buf + i * 128, seed, n++);
		if (write(f, (char *)buf, CHUNK) != CHUNK) die("memt.dat");
	}
	if (fsync(f) < 0) die("fsync");
	close(f);
}

readfile(mb, seed)
word seed;
{
	int f, i, n = 0, left = mb * (MB / CHUNK);
	if ((f = open("memt.dat", 0)) < 0) die("memt.dat");
	while (left--) {
		if (read(f, (char *)buf, CHUNK) != CHUNK) die("memt.dat");
		for (i = 0; i < CHUNK / 512; i++) looksec("file", buf + i * 128, seed, n++);
	}
	close(f);
}

/* Reads the disk where memt.dat should be, from its cylinder group on, and checks
 * every sector that says it is one of ours. Counts them until it is told to stop. */
int stop;
onterm() { stop = 1; }

raw(dev, mb, out)
char *dev;
{
	int f, i, got, total = 0, span = mb * 3 / 2 + 16, left, r[2];
	long start = 0;
	int *sb = (int *)buf;
	struct stat st;

	signal(SIGTERM, onterm);
	if ((f = open(dev, 0)) < 0 || stat("memt.dat", &st) < 0) die(dev);
	lseek(f, 8192L, 0);
	if (read(f, (char *)buf, 8192) != 8192) die(dev);
	if (sb[343] == 0x011954)
		start = (long)(st.st_ino / sb[46]) * sb[47] * sb[13];
	bad = 0;
	while (!stop) {
		lseek(f, start, 0);
		for (left = span * (MB / CHUNK); left-- && !stop; ) {
			got = read(f, (char *)buf, CHUNK);
			if (got < 0 && errno == EIO) die(dev);
			if (got <= 0) break;                    /* the end of the partition */
			for (i = 0; i < got / 512; i++)
				if (buf[i * 128] == MAGIC) { looksec("disk", buf + i * 128, buf[i * 128 + 1], buf[i * 128 + 2]); total++; }
		}
	}
	r[0] = bad; r[1] = total;
	write(out, (char *)r, 8);
	_exit(0);
}

main(argc, argv)
char **argv;
{
	int file, passes, i, pass, rp[2], rpid, half, all = 0;
	char c[2], *o, *dev = argc > 4 ? argv[4] : "/dev/rsd00f";
	double t;
	word seed = 0;

	if (argc < 4) { printf("usage: memt <processes> <MB of file> <passes> [raw device]\n"); exit(2); }
	np = atoi(argv[1]); file = atoi(argv[2]); passes = atoi(argv[3]);
	if (np < 1 || np > MAXP || file < 1 || passes < 1) { printf("memt: 1 to %d processes, file and passes 1 or more\n", MAXP); exit(2); }
	parent = getpid();
	setbuf(stdout, (char *)0);
	gettimeofday(&t0, (struct timezone *)0);
	if (pipe(rep) < 0) die("pipe");
	for (i = 0; i < np; i++) {
		if (pipe(cmd[i]) < 0) die("pipe");
		switch (pid[i] = fork()) {
		case -1: die("fork");
		case 0: child(i);
		}
		close(cmd[i][0]);
	}
	answers();
	printf("memt: %.2f MB in %d processes, %d MB of file, %d passes\n", np * 3.75, np, file, passes);
	prefill(dev, np * 15 / 4 + file);
	rpid = 0;
	for (pass = 1; pass <= passes; pass++) {
		c[1] = pass & 1 ? 0 : 1;
		half = pass == 1 || pass == passes / 2 + 1;
		t = now();
		for (o = "finc"; *o; o++) {
			c[0] = *o;
			for (i = 0; i < np; i++) write(cmd[i][1], c, 2);
			if (*o == 'f' && half) {                        /* a new file beside the filling */
				if (rpid) all += endraw(rpid, rp);
				seed = pass * 0x1234567;
				writefile(file, seed);
				if (pipe(rp) < 0) die("pipe");
				if ((rpid = fork()) < 0) die("fork");
				if (rpid == 0) raw(dev, file, rp[1]);
				pid[MAXP] = rpid;
				close(rp[1]);
			} else if (*o != 'f')
				readfile(file, seed);
			answers();
		}
		printf("pass %d: %.1f s, %d errors\n", pass, now() - t, bad);
	}
	all += endraw(rpid, rp);
	c[0] = 'q';
	for (i = 0; i < np; i++) write(cmd[i][1], c, 2);
	unlink("memt.dat");
	if (all == 0) { printf("nothing of the file was found on %s\n", dev); bad++; }
	printf("memt: %s, %d errors, %d MB checked from the disk, %.0f s\n", bad ? "FAIL" : "PASS", bad, all / 2048, now());
	exit(bad != 0);
}

/* Reads so much through the kernel's buffers that they have all they can get.
 * The processes then have to take the last free pages, at the top of memory. */
prefill(dev, mb)
char *dev;
{
	char name[40], *p = name;
	int f, left = mb * (MB / CHUNK);
	while (*p = *dev++) if (*p != 'r' || dev[-2] != '/') p++;      /* /dev/rsd00f: /dev/sd00f */
	if ((f = open(name, 0)) < 0) die(name);
	while (left-- && read(f, (char *)buf, CHUNK) == CHUNK) ;
	close(f);
}

/* ends the disk reader, adds its errors, returns its sectors */
endraw(pid, p)
int *p;
{
	int r[2];
	kill(pid, SIGTERM);
	if (read(p[0], (char *)r, 8) != 8) die("the disk reader is gone");
	close(p[0]);
	bad += r[0];
	return r[1];
}
