// A computer on the Ethernet, behind Main's frame ring.
//   Ring   the DDR3 port of news_net with random BUSY and latency, and Main's
//          steps on the ring (open on the magic, resync on a new epoch, move frames)
//   Stack  one host: ARP, ICMP echo both ways, one TCP connection to the echo
//          service. Checks lengths, checksums, echoed data and padding.
// The state is plain data, so a snapshot is a copy of it. Frames shorter than
// 60 bytes go into the ring as they are, like those from a tap device.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

struct Frame { uint16_t len; uint8_t b[1600]; };
template <int N> struct Fifo {
  uint32_t w, r; Frame f[N];
  bool empty() const { return w == r; }
  bool full() const { return w - r >= N; }
  Frame& put() { return f[w % N]; }
  Frame& get() { return f[r % N]; }
};

struct Rng {
  uint64_t s;
  uint32_t next() { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return uint32_t(s >> 16); }
  uint32_t upto(uint32_t n) { return next() % (n + 1); }
};

struct NetLog {
  int errors = 0; FILE* pcap = nullptr; const char* who = "net";
  void bad(uint64_t n, const char* what, long a = 0, long b = 0) {
    if (errors++ < 50) { printf("[%lu us] %s FAILED %s (%ld, %ld)\n", (unsigned long)(n / 100), who, what, a, b); fflush(stdout); }
  }
  void say(uint64_t n, const char* what, long a = 0, long b = 0) {
    printf("[%lu us] %s %s %ld %ld\n", (unsigned long)(n / 100), who, what, a, b); fflush(stdout);
  }
  void open(const char* name, bool more) {
    pcap = fopen(name, more ? "ab" : "wb");
    if (pcap && ftell(pcap) == 0) { uint32_t h[6] = {0xA1B2C3D4, 0x00040002, 0, 0, 65535, 1}; fwrite(h, 4, 6, pcap); }
  }
  void frame(uint64_t n, const uint8_t* b, int len) {
    if (!pcap) return;
    uint64_t us = n / 100; uint32_t h[4] = {uint32_t(us / 1000000), uint32_t(us % 1000000), uint32_t(len), uint32_t(len)};
    fwrite(h, 4, 4, pcap); fwrite(b, 1, len, pcap); fflush(pcap);
  }
};

// ---------------------------------------------------------------- the host
struct StackState {
  uint8_t mac[6], peer_mac[6]; uint32_t ip, peer_ip;
  uint8_t know, strict, go, pad;       // peer_mac learned; frames of 60 bytes or more expected; own traffic started
  uint32_t n_arp_in, n_echo_in, n_echo_out, n_other, n_runt, n_rep;
  uint32_t sizes[8]; uint32_t n_sizes; // payloads of the echo requests answered
  // own pings: step 0-2, then the TCP connection
  uint32_t step, tries; uint64_t due; uint8_t wait;
  uint32_t tstate, snd, una, rcv, got; uint16_t ident; uint8_t fin_seen;
  // a passive echo service, for the self-test
  uint32_t sstate, ssnd, srcv; uint16_t sport;
};

struct Stack {
  StackState& s; Fifo<16>& out; NetLog& log;
  static constexpr uint32_t SEC = 100000000;
  static constexpr int OWN = 4;
  static int own_size(int i) { static const int z[OWN] = {56, 1, 1472, 1000}; return z[i]; }
  static constexpr uint16_t PORT = 1055;
  static uint8_t pat(uint32_t i, uint32_t k) { uint32_t h = (i * 2654435761u) ^ (k * 40503u + 77); return uint8_t(h >> 11); }
  static const char* msg() { return "NEWS-OS over the ring, there and back\r\n"; }

  static uint32_t rd16(const uint8_t* p) { return p[0] << 8 | p[1]; }
  static uint32_t rd32(const uint8_t* p) { return rd16(p) << 16 | rd16(p + 2); }
  static void wr16(uint8_t* p, uint32_t v) { p[0] = v >> 8; p[1] = v; }
  static void wr32(uint8_t* p, uint32_t v) { wr16(p, v >> 16); wr16(p + 2, v); }
  static uint32_t sum(const uint8_t* p, int n, uint32_t a = 0) {
    for (int i = 0; i < n; i++) a += i & 1 ? p[i] : p[i] << 8;
    while (a >> 16) a = (a & 0xFFFF) + (a >> 16);
    return a;
  }
  static uint32_t pseudo(const uint8_t* ip, int len) { return sum(ip + 12, 8) + ip[9] + len; }

  Frame* start(uint64_t n, const uint8_t* dst, int type) {
    if (out.full()) { log.bad(n, "queue of our frames full"); return nullptr; }
    Frame& f = out.put(); memset(f.b, 0, sizeof f.b);
    memcpy(f.b, dst, 6); memcpy(f.b + 6, s.mac, 6); wr16(f.b + 12, type); return &f;
  }
  void send(uint64_t n, Frame* f, int len) { f->len = len; out.w++; log.frame(n, f->b, len); }
  void send_ip(uint64_t n, Frame* f, int proto, int len) {
    uint8_t* p = f->b + 14;
    p[0] = 0x45; wr16(p + 2, 20 + len); wr16(p + 4, ++s.ident); p[8] = 64; p[9] = proto;
    wr32(p + 12, s.ip); wr32(p + 16, s.peer_ip); wr16(p + 10, 0xFFFF ^ sum(p, 20));
    uint8_t* q = p + 20;
    if (proto == 1) wr16(q + 2, 0xFFFF ^ sum(q, len));
    if (proto == 6) wr16(q + 16, 0xFFFF ^ sum(q, len, pseudo(p, len)));
    send(n, f, 34 + len);
  }
  void arp_ask(uint64_t n) {
    static const uint8_t all[6] = {255, 255, 255, 255, 255, 255};
    Frame* f = start(n, all, 0x806); if (!f) return;
    uint8_t* p = f->b + 14; wr16(p, 1); wr16(p + 2, 0x800); p[4] = 6; p[5] = 4; wr16(p + 6, 1);
    memcpy(p + 8, s.mac, 6); wr32(p + 14, s.ip); wr32(p + 24, s.peer_ip); send(n, f, 42);
  }
  void ping(uint64_t n, int i, int size) {
    Frame* f = start(n, s.peer_mac, 0x800); if (!f) return;
    uint8_t* q = f->b + 34; q[0] = 8; wr16(q + 4, 0x3860); wr16(q + 6, i);
    for (int k = 0; k < size; k++) q[8 + k] = pat(i, k);
    send_ip(n, f, 1, 8 + size); s.n_echo_out++;
  }
  // flags: 1 FIN, 2 SYN, 4 RST, 8 PSH, 16 ACK
  void tcp(uint64_t n, int sp, int dp, uint32_t seq, uint32_t ack, int flags, const uint8_t* d, int len) {
    Frame* f = start(n, s.peer_mac, 0x800); if (!f) return;
    uint8_t* q = f->b + 34; int h = flags & 2 ? 24 : 20;
    wr16(q, sp); wr16(q + 2, dp); wr32(q + 4, seq); wr32(q + 8, ack); q[12] = h / 4 << 4; q[13] = flags; wr16(q + 14, 4096);
    if (h == 24) { q[20] = 2; q[21] = 4; wr16(q + 22, 1460); }
    memcpy(q + h, d, len); send_ip(n, f, 6, h + len);
  }

  // a frame from the ring or, in the self-test, from the chip's side
  void in(uint64_t n, const uint8_t* b, int len) {
    log.frame(n, b, len);
    const int type = rd16(b + 12); const uint8_t* p = b + 14;
    if (len < 60) { s.n_runt++; log.bad(n, "frame under 60 bytes", len, type); }
    if (memcmp(b + 6, s.peer_mac, 6)) log.bad(n, "source address", rd16(b + 6), rd32(b + 8));
    const bool all = (b[0] & 1), mine = !memcmp(b, s.mac, 6);
    if (!all && !mine) { log.bad(n, "destination address", rd16(b), rd32(b + 2)); return; }
    if (type == 0x806) {
      if (len != 60) log.bad(n, "ARP frame length", len, 60);
      if (rd16(p) != 1 || rd16(p + 2) != 0x800 || p[4] != 6 || p[5] != 4) { log.bad(n, "ARP header"); return; }
      if (memcmp(p + 8, s.peer_mac, 6)) log.bad(n, "ARP sender address");
      log.say(n, rd16(p + 6) == 1 ? "ARP request for ...x from ...y:" : "ARP reply, target and sender ...x ...y:", p[27], p[17]);
      if (rd32(p + 14) == s.peer_ip) s.know = 1;
      if (rd16(p + 6) == 1 && rd32(p + 24) == s.ip) {
        s.n_arp_in++;
        Frame* f = start(n, b + 6, 0x806); if (!f) return;
        uint8_t* q = f->b + 14; memcpy(q, p, 6); wr16(q + 6, 2); memcpy(q + 8, s.mac, 6); wr32(q + 14, s.ip);
        memcpy(q + 18, p + 8, 10); send(n, f, 42);
      }
      return;
    }
    if (type != 0x800) { s.n_other++; log.say(n, "other frame, type and length:", type, len); return; }
    const int tot = rd16(p + 2), h = (p[0] & 15) * 4, want = 14 + tot < 60 ? 60 : 14 + tot;
    if (p[0] >> 4 != 4 || h < 20 || 14 + tot > len) { log.bad(n, "IP header", p[0], tot); return; }
    if (len != want) log.bad(n, "frame length against the IP length", len, want);
    if (sum(p, h) != 0xFFFF) log.bad(n, "IP header checksum", rd16(p + 10));
    if (rd32(p + 12) != s.peer_ip) log.bad(n, "IP source", rd32(p + 12));
    if (rd32(p + 16) != s.ip) { s.n_other++; log.say(n, "IP packet to others, protocol and length:", p[9], tot); return; }
    if (rd16(p + 6) & 0x3FFF) { log.bad(n, "fragment", rd16(p + 6)); return; }
    const uint8_t* q = p + h; const int ql = tot - h;
    if (p[9] == 1) {
      if (sum(q, ql) != 0xFFFF) { log.bad(n, "ICMP checksum", rd16(q + 2), ql); return; }
      if (q[0] == 8) {
        log.say(n, "echo request, data bytes and sequence:", ql - 8, rd16(q + 6));
        if (s.n_sizes < 8) s.sizes[s.n_sizes++] = ql - 8;
        s.n_echo_in++; s.go = 1;
        Frame* f = start(n, b + 6, 0x800); if (!f) return;
        memcpy(f->b + 34, q, ql); f->b[34] = 0; wr16(f->b + 36, 0); send_ip(n, f, 1, ql);
      } else if (q[0] == 0 && rd16(q + 4) == 0x3860) {
        const int i = rd16(q + 6); int e = 0;
        if (i >= OWN || ql != 8 + own_size(i)) { log.bad(n, "echo reply length", ql, i); return; }
        for (int k = 0; k < ql - 8; k++) e += q[8 + k] != pat(i, k);
        if (e) log.bad(n, "echo reply data", e, i);
        log.say(n, "echo reply, data bytes and number:", ql - 8, i); s.n_rep++;
        if (s.step == uint32_t(i)) { s.step++; s.wait = 0; s.tries = 0; s.due = n + SEC / 100; }
      } else log.bad(n, "ICMP type", q[0], q[1]);
    } else if (p[9] == 6) {
      if (sum(q, ql, pseudo(p, ql)) != 0xFFFF) { log.bad(n, "TCP checksum", rd16(q + 16), ql); return; }
      tcp_in(n, b, q, ql);
    } else if (p[9] == 17) {
      if (rd16(q + 6) && sum(q, ql, pseudo(p, ql)) != 0xFFFF) log.bad(n, "UDP checksum", rd16(q + 6), ql);
      s.n_other++; log.say(n, "UDP from and to port:", rd16(q), rd16(q + 2));
    } else log.bad(n, "IP protocol", p[9]);
  }
  void tcp_in(uint64_t n, const uint8_t* b, const uint8_t* q, int ql) {
    const uint32_t seq = rd32(q + 4), ack = rd32(q + 8), fl = q[13] & 31; const int h = q[12] >> 4 << 2, dl = ql - h;
    const uint8_t* d = q + h;
    if (h < 20 || dl < 0) { log.bad(n, "TCP header", h, ql); return; }
    if (rd16(q + 2) == 7) { serve(n, q, seq, ack, fl, d, dl); return; }
    if (rd16(q) != 7 || rd16(q + 2) != PORT) { log.bad(n, "TCP ports", rd16(q), rd16(q + 2)); return; }
    log.say(n, "TCP flags and data bytes:", fl, dl);
    if (fl & 4) { log.bad(n, "TCP reset", s.tstate); return; }
    const int ml = strlen(msg());
    if (s.tstate == 1) {
      if (fl != 18 || ack != s.snd + 1) { log.bad(n, "answer to our SYN", fl, ack - s.snd); return; }
      s.snd++; s.rcv = seq + 1; s.tstate = 2; s.tries = 0; s.due = n + 2ull * SEC; s.got = 0;
      tcp(n, PORT, 7, s.snd, s.rcv, 16, d, 0);
      tcp(n, PORT, 7, s.snd, s.rcv, 24, (const uint8_t*)msg(), ml);
      return;
    }
    if (!s.tstate) { log.bad(n, "TCP segment without a connection"); return; }
    if (int32_t(ack - s.una) > 0) s.una = ack;
    if (seq == s.rcv) {
      for (int k = 0; k < dl; k++, s.got++)
        if (s.got >= uint32_t(ml) || d[k] != uint8_t(msg()[s.got])) log.bad(n, "echoed byte", s.got, d[k]);
      s.rcv += dl;
      if (fl & 1 && !s.fin_seen) { s.rcv++; s.fin_seen = 1; }
    }
    if (s.tstate == 2 && s.got == uint32_t(ml)) {       // all back: close
      s.snd += ml; s.tstate = 3; s.tries = 0; s.due = n + 2ull * SEC;
      tcp(n, PORT, 7, s.snd, s.rcv, 17, d, 0);
    } else if (dl || fl & 1 || seq != s.rcv) tcp(n, PORT, 7, s.snd + (s.tstate == 3), s.rcv, 16, d, 0);
    if (s.tstate == 3 && s.fin_seen && s.una == s.snd + 1) { s.tstate = 4; log.say(n, "TCP echo done, bytes:", s.got); }
  }
  void serve(uint64_t n, const uint8_t* q, uint32_t seq, uint32_t ack, uint32_t fl, const uint8_t* d, int dl) {
    if (fl == 2) { s.sport = rd16(q); s.srcv = seq + 1; s.ssnd = 5000; s.sstate = 1; tcp(n, 7, s.sport, s.ssnd, s.srcv, 18, d, 0); return; }
    if (s.sstate == 1 && ack == s.ssnd + 1) { s.ssnd++; s.sstate = 2; }
    if (seq != s.srcv) return;
    if (dl) { s.srcv += dl; tcp(n, 7, s.sport, s.ssnd, s.srcv, 24, d, dl); s.ssnd += dl; }
    if (fl & 1) { s.srcv++; tcp(n, 7, s.sport, s.ssnd, s.srcv, 17, d, 0); }
  }
  // own traffic: pings one after another, then TCP; again after 2 s without an answer
  void tick(uint64_t n) {
    if (!s.go || n < s.due || s.tstate == 4) return;
    if (s.tries > 5) { log.bad(n, "no answer, step and TCP state", s.step, s.tstate); s.go = 0; return; }
    if (s.tries) log.say(n, "again, step and TCP state:", s.step, s.tstate);
    s.tries++; s.due = n + 2ull * SEC;
    if (!s.know) { arp_ask(n); s.due = n + SEC / 2; return; }
    if (s.step < OWN) { if (s.step == 0 && !s.wait) arp_ask(n); s.wait = 1; ping(n, s.step, own_size(s.step)); return; }
    if (s.tstate == 0) { s.tstate = 1; s.snd = 0x38600000; s.una = s.snd; }
    if (s.tstate == 1) tcp(n, PORT, 7, s.snd, 0, 2, s.mac, 0);
    if (s.tstate == 2) tcp(n, PORT, 7, s.snd, s.rcv, 24, (const uint8_t*)msg(), strlen(msg()));
    if (s.tstate == 3) tcp(n, PORT, 7, s.snd, s.rcv, 17, s.mac, 0);
  }
  bool done() const { return s.step == OWN && s.tstate == 4; }
  void report(uint64_t n) {
    printf("%s %s: answered %u ARP and %u echo requests (bytes:", done() && !log.errors ? "PASS" : "FAIL", log.who, s.n_arp_in, s.n_echo_in);
    for (uint32_t i = 0; i < s.n_sizes; i++) printf(" %u", s.sizes[i]);
    printf("), %u of %d own pings answered, TCP state %u (4 is done), %u other frames, %u runts, %d errors\n",
           s.n_rep, OWN, s.tstate, s.n_other, s.n_runt, log.errors); fflush(stdout); (void)n;
  }
};

// ---------------------------------------------------------------- the ring
struct PeerState {
  uint64_t tag; Rng rng;
  uint64_t ram[8192];
  // reads under way
  uint64_t rq_d[1024], rq_t[1024], last_t; uint32_t rq_w, rq_r;
  uint32_t wleft, waddr, busy_for; uint8_t busy, ready, held, pad; uint64_t dout;
  uint32_t h_addr, h_ctl; uint64_t h_din;
  // Main
  uint8_t up, purged, fresh, pad2; uint32_t epoch, tx_rd, rx_wr; uint64_t cfg, next;
  uint32_t n_out, n_in, n_cmd, n_resync;
  StackState host;
  Fifo<16> to_core;              // the host's frames, for the ring
  Fifo<16> sent, taken;          // frames put in the ring and taken from the chip, not yet seen at the other end
  Frame cur_rx, cur_tx;
  int errors;
  uint8_t spare[4096];
};

struct NetPeer {
  static constexpr uint32_t BASE = 0x06080000;
  static constexpr uint64_t MAGIC = 0x3154454E5254534Dull;
  PeerState& s; NetLog log; Stack host;
  explicit NetPeer(uint64_t seed = 1) : s(*new PeerState()), host{s.host, s.to_core, log} {
    s.tag = 0x4E455450 + (uint64_t(sizeof(PeerState)) << 32); s.rng.s = 0x9E3779B97F4A7C15ull * (seed + 1);
    for (auto& w : s.ram) w = s.rng.next() * 0x100000001ull;   // DDR3 as another core left it
    s.ram[7] = MAGIC; s.last_t = 0; s.epoch = 256;
    static const uint8_t pm[6] = {0x02, 0x11, 0x22, 0x33, 0x44, 0x55}, nm[6] = {8, 0, 0x46, 0x12, 0x34, 0x56};
    memcpy(s.host.mac, pm, 6); memcpy(s.host.peer_mac, nm, 6); s.host.ip = 0x0A000001; s.host.peer_ip = 0x0A000002;
  }
  ~NetPeer() { if (log.pcap) fclose(log.pcap); delete &s; }
  void save(const char* name) { s.errors = log.errors; FILE* f = fopen(name, "wb"); if (f) { fwrite(&s, sizeof s, 1, f); fclose(f); } }
  bool load(const char* name) {
    FILE* f = fopen(name, "rb"); if (!f) return false;
    const uint64_t tag = s.tag; const bool ok = fread(&s, sizeof s, 1, f) == 1 && s.tag == tag; fclose(f);
    log.errors = s.errors; return ok;
  }
  static int padded(int l) { return l < 60 ? 60 : l; }

  // one clock: the port's outputs before the edge in, its inputs after it left in busy, ready, dout
  void clock(uint64_t n, bool rd, bool we, uint32_t addr, uint32_t burst, uint64_t din, uint32_t be) {
    const uint32_t ctl = rd | we << 1 | burst << 8 | be << 16;
    if (s.held && (ctl != s.h_ctl || addr != s.h_addr || din != s.h_din)) log.bad(n, "command changed while BUSY", ctl, s.h_ctl);
    s.held = (rd || we) && s.busy; s.h_ctl = ctl; s.h_addr = addr; s.h_din = din;
    if ((rd || we) && !s.busy) {
      s.n_cmd++;
      if (rd && we) log.bad(n, "RD and WE together");
      if (burst == 0) log.bad(n, "burst of 0");
      if (rd) {
        if (s.wleft) log.bad(n, "read inside a write burst");
        if (addr < BASE || addr + burst > BASE + 0x1200) log.bad(n, "read outside the ring", addr, burst);
        if (s.last_t < n) s.last_t = n;
        s.last_t += 12 + s.rng.upto(60);
        for (uint32_t i = 0; i < burst; i++) {
          s.rq_d[s.rq_w % 1024] = s.ram[(addr - BASE + i) & 8191];
          s.last_t += s.rng.upto(7) ? 1 : 1 + s.rng.upto(11);
          s.rq_t[s.rq_w++ % 1024] = s.last_t;
        }
      } else {
        const uint32_t a = s.wleft ? s.waddr : addr, o = a - BASE;
        s.wleft = s.wleft ? s.wleft - 1 : burst - 1; s.waddr = a + 1;
        if (!((o < 8 && o != 5) || (o >= 0x200 && o < 0xA00))) log.bad(n, "write outside the core's words", o);
        if (be != 255) log.bad(n, "byte enables", be);
        s.ram[o & 8191] = din;
      }
    }
    if (s.busy_for) s.busy_for--; else if (s.rng.upto(1023) == 0) s.busy_for = 20 + s.rng.upto(280);
    s.busy = s.busy_for || s.rng.upto(99) < 20;
    s.ready = s.rq_w != s.rq_r && s.rq_t[s.rq_r % 1024] <= n;
    if (s.ready) s.dout = s.rq_d[s.rq_r++ % 1024];
    if (n >= s.next) { s.next = n + s.rng.upto(4000) + (s.rng.upto(63) ? 0 : s.rng.upto(480000)); pass(n); host.tick(n); }
  }
  // the chip's streams, a byte handed over
  void chip_tx(uint64_t n, uint8_t d, bool last) {
    if (s.cur_tx.len < 1600) s.cur_tx.b[s.cur_tx.len++] = d;
    if (!last) return;
    if (s.cur_tx.len < 60 || s.cur_tx.len > 1514) log.bad(n, "length from the chip", s.cur_tx.len);
    if (s.up && !s.taken.full()) { s.taken.put() = s.cur_tx; s.taken.w++; }
    s.cur_tx.len = 0;
  }
  void chip_rx(uint64_t n, uint8_t d, bool last) {
    if (s.cur_rx.len < 1600) s.cur_rx.b[s.cur_rx.len++] = d;
    if (!last) return;
    if (s.sent.empty()) log.bad(n, "frame to the chip that we did not send", s.cur_rx.len);
    else {
      Frame& f = s.sent.get(); const int want = padded(f.len); int e = 0;
      if (s.cur_rx.len != want) log.bad(n, "length to the chip", s.cur_rx.len, want);
      for (int i = 0; i < s.cur_rx.len; i++) e += s.cur_rx.b[i] != (i < f.len ? f.b[i] : 0);
      if (e) log.bad(n, "bytes or padding to the chip", e, f.len);
      s.sent.r++;
    }
    s.cur_rx.len = 0;
  }
  void resync() {
    const uint32_t w1 = s.ram[1], w2 = s.ram[2];
    s.tx_rd = !s.fresh && w1 - w2 <= 8 ? w2 : w1; s.fresh = 0;
    s.rx_wr = s.ram[4]; s.ram[2] = s.tx_rd; s.ram[3] = s.rx_wr; s.taken.r = s.taken.w; s.sent.r = s.sent.w; s.n_resync++;
  }
  void pass(uint64_t n) {
    if (!s.purged) { s.purged = 1; if (s.ram[7] == MAGIC) s.ram[7] = 0; return; }
    if (s.ram[7] != MAGIC) { if (s.up) log.say(n, "link down"); s.up = 0; return; }
    const uint64_t c = s.ram[6];
    if (s.up && c != s.cfg) s.up = 0;
    if (!s.up) {
      uint64_t m = 0; for (int i = 5; i >= 0; i--) m = m << 8 | s.host.peer_mac[i];
      if (c != (m << 16 | 0xC301)) { log.bad(n, "configuration word", c >> 32, uint32_t(c)); return; }
      s.ram[5] = 1ull << 63 | m; s.up = 1; s.fresh = 1; s.cfg = c; s.epoch = 256; log.say(n, "link up");
    }
    if ((s.ram[0] & 255) != s.epoch || uint32_t(s.ram[1]) - s.tx_rd > 8 || s.rx_wr - uint32_t(s.ram[4]) > 8) {
      s.epoch = s.ram[0] & 255; resync();
    }
    for (; s.tx_rd != uint32_t(s.ram[1]); s.tx_rd++) {
      const uint64_t* p = s.ram + 0x200 + 0x100 * (s.tx_rd & 7); const uint64_t len = p[0];
      if (len < 14 || len > 1536) { log.bad(n, "length word", len); continue; }
      uint8_t b[1600]; memcpy(b, p + 1, len); s.n_out++;
      if (s.taken.empty()) log.bad(n, "frame in the ring that the chip did not send", len);
      else {
        Frame& f = s.taken.get();
        if (f.len != len || memcmp(f.b, b, len)) log.bad(n, "frame changed on its way out", f.len, len);
        s.taken.r++;
      }
      host.in(n, b, len);
    }
    s.ram[2] = s.tx_rd;
    while (!s.to_core.empty() && s.rx_wr - uint32_t(s.ram[4]) < 8 && !s.sent.full()) {
      Frame& f = s.to_core.get(); uint64_t* p = s.ram + 0xA00 + 0x100 * (s.rx_wr & 7);
      for (int i = 1; i < 0x100; i++) p[i] = s.rng.next() * 0x100000001ull;   // what lies behind the frame
      memcpy(p + 1, f.b, f.len); p[0] = f.len; s.sent.put() = f; s.sent.w++; s.to_core.r++; s.rx_wr++; s.n_in++;
    }
    s.ram[3] = s.rx_wr;
  }
  bool report(uint64_t n) {
    if (s.taken.w != s.taken.r || s.sent.w != s.sent.r) log.bad(n, "frames on their way at the end", s.taken.w - s.taken.r, s.sent.w - s.sent.r);
    printf("%s: %u frames out, %u in, %u DDR3 commands, %u resyncs\n", log.who, s.n_out, s.n_in, s.n_cmd, s.n_resync);
    host.report(n); return host.done() && !log.errors;
  }
};
