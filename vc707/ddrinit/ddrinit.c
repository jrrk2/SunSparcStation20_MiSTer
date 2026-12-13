// SPDX-License-Identifier: GPL-2.0-or-later
//
// ddrinit: the DDR3 start-up program of the open flow's VC707 build. The
// machine's own SPARC runs it as its PROM (rtl/vc707/litedram_boot.sv) and
// with it LiteX's initialisation and levelling (litex/liblitedram, BSD) on
// the LiteDRAM core, through the core's control registers; then it asks the
// board top for the hand-over, after which the machine starts again from
// the real PROM in the DDR3.
//
// What liblitedram needs from its surroundings is here: console output (on
// ttya, the ESCC's channel A, as the PROM's own), the memory test it runs
// before it calls the memory good, and the CPU hooks of system.h.

#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int sdram_init(void);
void icache_off(void);                    // start.S

// ---------------------------------------------------- the I/O spaces --
// litedram_boot's register (physical, through memory as the rest)
#define BOOT_CTL      (*(volatile uint32_t *)0x00F10000)
#define BOOT_OPEN     1u                  // the DDR3 window
#define BOOT_HANDOVER 2u

// ttya: the ESCC (Z85C30) channel A at PA 0xF_1100_0004/6, ASI 0x2f
#define TTYA_CTRL 0xf1100004u
#define TTYA_DATA 0xf1100006u

static inline uint8_t io_rd8(uint32_t a) {
  uint32_t v;
  __asm__ volatile("lduba [%1] 0x2f, %0" : "=r"(v) : "r"(a) : "memory");
  return (uint8_t)v;
}
static inline void io_wr8(uint32_t a, uint8_t v) {
  __asm__ volatile("stba %0, [%1] 0x2f" : : "r"((uint32_t)v), "r"(a) : "memory");
}

static void escc_wr(uint8_t reg, uint8_t v) {
  io_wr8(TTYA_CTRL, reg);
  for (volatile int i = 0; i < 64; i++) ;   // the Z8530's write recovery time
  io_wr8(TTYA_CTRL, v);
  for (volatile int i = 0; i < 64; i++) ;
}

// 8N1, the fastest rate of its baud rate generator (the board's line is a
// fixed 115200 whatever this says: ss20_uart)
static void uart_init(void) {
  static const uint8_t seq[] = {
    9, 0x80,          // channel A reset
    4, 0x44,          // x16 clock, 1 stop bit, no parity
    3, 0xc0,          // receiver 8 bits, off
    5, 0x60,          // transmitter 8 bits, off
    10, 0x00,         // NRZ
    11, 0x50,         // receive and transmit clocks from the BRG
    12, 0, 13, 0,     // time constant 0
    14, 0x02,         // BRG source PCLK
    14, 0x03,         // BRG on
    3, 0xc1,          // receiver on
    5, 0xea,          // transmitter on, 8 bits, DTR, RTS
  };
  for (size_t i = 0; i < sizeof seq; i += 2) escc_wr(seq[i], seq[i + 1]);
}

static void uart_put(int c) {
  for (int t = 0; t < 1000000 && !(io_rd8(TTYA_CTRL) & 4); t++) ;   // transmit buffer empty
  io_wr8(TTYA_DATA, (uint8_t)c);
}

static void uart_drain(void) {
  for (int t = 0; t < 1000000; t++) {
    io_wr8(TTYA_CTRL, 1);                 // RR1: bit 0 all sent
    if (io_rd8(TTYA_CTRL) & 1) break;
  }
}

int putchar(int c) {
  if (c == '\n') uart_put('\r');
  uart_put(c);
  return c;
}

int puts(const char *s) {
  while (*s) putchar(*s++);
  putchar('\n');
  return 0;
}

// ------------------------------------------- the compiler's helpers --
// 64-bit shifts by a variable count, which SPARC V8 code calls out for; on
// 32-bit halves (big-endian: the high word first)
typedef union { uint64_t v; struct { uint32_t hi, lo; } w; } dw_t;

uint64_t __lshrdi3(uint64_t a, int b) {
  dw_t x = { .v = a }, r;
  if (b == 0) return a;
  if (b >= 32) { r.w.hi = 0; r.w.lo = x.w.hi >> (b - 32); }
  else { r.w.hi = x.w.hi >> b; r.w.lo = (x.w.lo >> b) | (x.w.hi << (32 - b)); }
  return r.v;
}
uint64_t __ashldi3(uint64_t a, int b) {
  dw_t x = { .v = a }, r;
  if (b == 0) return a;
  if (b >= 32) { r.w.lo = 0; r.w.hi = x.w.lo << (b - 32); }
  else { r.w.lo = x.w.lo << b; r.w.hi = (x.w.hi << b) | (x.w.lo >> (32 - b)); }
  return r.v;
}
int64_t __ashrdi3(int64_t a, int b) {
  dw_t x = { .v = (uint64_t)a }, r;
  if (b == 0) return a;
  if (b >= 32) { r.w.hi = (uint32_t)((int32_t)x.w.hi >> 31); r.w.lo = (uint32_t)((int32_t)x.w.hi >> (b - 32)); }
  else { r.w.hi = (uint32_t)((int32_t)x.w.hi >> b); r.w.lo = (x.w.lo >> b) | (x.w.hi << (32 - b)); }
  return (int64_t)r.v;
}

// --------------------------------------------------------- printf --
// 64-bit division without the compiler's helpers (none are linked)
static uint64_t udivmod64(uint64_t n, uint32_t d, uint32_t *rem) {
  uint64_t q = 0, r = 0;
  for (int i = 63; i >= 0; i--) {
    r = (r << 1) | ((n >> i) & 1);
    if (r >= d) { r -= d; q |= (uint64_t)1 << i; }
  }
  *rem = (uint32_t)r;
  return q;
}

static int out_num(uint64_t v, unsigned base, int width, char pad, bool neg, bool left) {
  char b[24];
  int n = 0, out = 0;
  do {
    uint32_t r;
    v = udivmod64(v, base, &r);
    b[n++] = "0123456789abcdef"[r];
  } while (v);
  if (neg) b[n++] = '-';
  if (!left) for (; width > n; width--, out++) putchar(pad == '0' && !neg ? '0' : ' ');
  for (int i = n - 1; i >= 0; i--, out++) putchar(b[i]);
  if (left) for (; width > n; width--, out++) putchar(' ');
  return out;
}

// %d %i %u %x %X %c %s %p %%, the flags 0 and -, a width, and h/l/ll/z
int printf(const char *f, ...) {
  va_list ap;
  int out = 0;
  va_start(ap, f);
  for (; *f; f++) {
    if (*f != '%') { putchar(*f); out++; continue; }
    char pad = ' ';
    bool left = false;
    int width = 0, lng = 0;
    f++;
    for (; *f == '0' || *f == '-'; f++) { if (*f == '0') pad = '0'; else left = true; }
    for (; *f >= '0' && *f <= '9'; f++) width = width * 10 + (*f - '0');
    for (; *f == 'l' || *f == 'z' || *f == 'h'; f++) if (*f == 'l') lng++;
    switch (*f) {
      case 'd': case 'i': {
        int64_t v = lng >= 2 ? va_arg(ap, long long) : (int64_t)va_arg(ap, long);
        out += out_num(v < 0 ? (uint64_t)-v : (uint64_t)v, 10, width, pad, v < 0, left);
        break;
      }
      case 'u': case 'x': case 'X': {
        uint64_t v = lng >= 2 ? va_arg(ap, unsigned long long) : (uint64_t)va_arg(ap, unsigned long);
        out += out_num(v, *f == 'u' ? 10 : 16, width, pad, false, left);
        break;
      }
      case 'p': out += out_num((uintptr_t)va_arg(ap, void *), 16, 8, '0', false, false); break;
      case 'c': putchar(va_arg(ap, int)); out++; break;
      case 's': {
        const char *s = va_arg(ap, const char *);
        int n = (int)strlen(s);
        if (!left) for (; width > n; width--, out++) putchar(' ');
        for (int i = 0; i < n; i++, out++) putchar(s[i]);
        if (left) for (; width > n; width--, out++) putchar(' ');
        break;
      }
      case '%': putchar('%'); out++; break;
      default: if (!*f) { va_end(ap); return out; }
    }
  }
  va_end(ap);
  return out;
}

// a size as LiteX prints it (libbase/format.h): B, KiB, MiB or GiB, one decimal
void litex_print_size(uint64_t size) {
  static const char *unit[] = {"B", "KiB", "MiB", "GiB"};
  int u = 0;
  uint32_t r = 0;
  uint64_t whole = size;
  while (u < 3 && whole >= 1024) { whole = udivmod64(whole, 1024, &r); u++; }
  if (u == 0) printf("%lluB", (unsigned long long)size);
  else printf("%llu.%lu%s", (unsigned long long)whole, (unsigned long)(r * 10 / 1024), unit[u]);
}

// -------------------------------------------------------- string.h --
void *memset(void *d, int c, size_t n) {
  uint8_t *p = d;
  while (n--) *p++ = (uint8_t)c;
  return d;
}
void *memcpy(void *d, const void *s, size_t n) {
  uint8_t *p = d;
  const uint8_t *q = s;
  while (n--) *p++ = *q++;
  return d;
}
size_t strlen(const char *s) {
  size_t n = 0;
  while (s[n]) n++;
  return n;
}

// ------------------------------------------------------- the CPU hooks --
// (the program runs with the caches off, so there is nothing to flush)
void flush_cpu_icache(void) {}
void flush_cpu_dcache(void) {}
void flush_l2_cache(void) {}

// a millisecond or a microsecond of spinning, near enough at the clocks the
// open flow builds for (the loop is ~3 instructions, a few cycles each,
// from block RAM)
void busy_wait_us(unsigned int us) {
  for (volatile unsigned int i = 0; i < us * 4u; i++) ;
}
void busy_wait(unsigned int ms) {
  for (unsigned int i = 0; i < ms; i++) busy_wait_us(1000);
}

// ------------------------------------------------- the memory test --
// What liblitedram runs once the levelling is done, before it calls the
// memory good: the DDR3 window of litedram_boot is opened, a pseudo-random
// pattern goes over maxsize bytes from addr and is read back, then an
// address pattern at power-of-two offsets up to ADDR_SPAN: the memory
// controller answers only within the memory the DIP switches give the
// machine, 64 MB at the least, so the offsets stay below 48 MB (the window
// starts at 16 MB). 1 if all match.
#define ADDR_SPAN 0x02000000UL

static uint32_t lfsr32(uint32_t x) {
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  return x;
}

int memtest(unsigned int *addr, unsigned long maxsize) {
  volatile uint32_t *p = (volatile uint32_t *)addr;
  unsigned long n = maxsize / 4, errors = 0;
  uint32_t x = 0x1234abcd;
  BOOT_CTL = BOOT_OPEN;
  for (unsigned long i = 0; i < n; i++) { x = lfsr32(x); p[i] = x; }
  x = 0x1234abcd;
  for (unsigned long i = 0; i < n; i++) {
    x = lfsr32(x);
    uint32_t got = p[i];
    if (got != x) {
      if (errors < 8) printf("  memtest: [0x%08lx] = 0x%08lx, expected 0x%08lx\n",
                             (unsigned long)(uintptr_t)&p[i], (unsigned long)got, (unsigned long)x);
      errors++;
    }
  }
  for (unsigned long off = 4; off < ADDR_SPAN; off <<= 1) p[off / 4] = ~(uint32_t)off;
  p[0] = 0x5a5aa5a5;
  for (unsigned long off = 4; off < ADDR_SPAN; off <<= 1)
    if (p[off / 4] != ~(uint32_t)off) {
      if (errors < 8) printf("  memtest: the address line test failed at offset 0x%08lx\n", off);
      errors++;
    }
  printf("Memtest of %lu KiB and the address lines: %lu error%s\n",
         maxsize / 1024, errors, errors == 1 ? "" : "s");
  return errors == 0;
}

void memspeed(unsigned int *addr, unsigned long size, bool read_only, bool random) {
  (void)addr; (void)size; (void)read_only; (void)random;
}

// ------------------------------------------------------------------ --
#ifdef DDRINIT_SIM
// The top-level simulation's stand-in core (vc707/sim/litedram_sim.sv) has
// registers and memory but no PHY to level: instead of sdram_init, the
// register path is checked (each lane of a register written and read
// back), then the memory test over the window, then init_done is set.
#include <generated/csr.h>
static int sim_init(void) {
  volatile uint32_t *r = (volatile uint32_t *)(CSR_BASE + 0x7f0);
  int ok = 1;
  r[0] = 0x12345678;
  r[1] = 0x9abcdef0;
  if (r[0] != 0x12345678 || r[1] != 0x9abcdef0) ok = 0;
  ((volatile uint8_t *)r)[1] = 0x55;            // byte 1 of the big-endian word: bits 23:16
  if (r[0] != 0x12555678) ok = 0;
  printf("registers: %s\n", ok ? "ok" : "WRONG");
  ok &= memtest((unsigned int *)MAIN_RAM_BASE, 4096);
  csr_write_simple(1, CSR_DDRCTRL_INIT_DONE_ADDR);
  return ok;
}
#define sdram_init sim_init
#endif

int main(void) {
  uart_init();
  printf("\nDDR3 start-up: LiteDRAM, levelled by the SPARC (vc707/ddrinit)\n");
  if (!sdram_init()) {
    printf("DDR3: the initialisation failed; the machine stops here (CPU_RESET to try again)\n");
    uart_drain();
    for (;;) ;
  }
  printf("DDR3 ready: the machine starts again from the PROM\n\n");
  uart_drain();
  icache_off();                           // nothing of this program left in the cache
  BOOT_CTL = BOOT_HANDOVER;               // the board top resets the machine
  for (;;) ;
}
