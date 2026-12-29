/* A fixed, freestanding fixture. It has no file or network operations. */
typedef unsigned int u32;
typedef unsigned long u64;
static volatile unsigned char *const uart = (void *)0x09000000;
static u32 be32(const unsigned char *p) {
  return (u32)p[0] << 24 | (u32)p[1] << 16 | (u32)p[2] << 8 | p[3];
}
static int starts(const char *p, const char *s) {
  while (*s) if (*p++ != *s++) return 0;
  return 1;
}
static void text(const char *s) { while (*s) *uart = (unsigned char)*s++; }
static void number(u64 n) {
  char b[24]; int i = 0;
  do { b[i++] = '0' + n % 10; n /= 10; } while (n);
  while (i) *uart = (unsigned char)b[--i];
}
static const char *find_args(const unsigned char *dtb) {
  if (!dtb || be32(dtb) != 0xd00dfeed) return 0;
  const unsigned char *p = dtb + be32(dtb + 8);
  const char *names = (const char *)dtb + be32(dtb + 12);
  for (;;) {
    u32 tag = be32(p); p += 4;
    if (tag == 1) { while (*p++) {} while ((u64)p & 3) p++; }
    else if (tag == 2 || tag == 4) {}
    else if (tag == 3) {
      u32 n = be32(p), offset = be32(p + 4); p += 8;
      if (starts(names + offset, "bootargs") && names[offset + 8] == 0) return (const char *)p;
      p += (n + 3) & ~3U;
    } else return 0;
  }
}
void guest_main(const unsigned char *dtb) {
  const char *args = find_args(dtb), *token = 0;
  u64 seed = 0; int candidate = 0;
  if (args) for (const char *p = args; *p; p++) {
    if ((p == args || p[-1] == ' ') && starts(p, "koba.seed=")) {
      p += 10; while (*p >= '0' && *p <= '9') seed = seed * 10 + (*p++ - '0'); p--;
    } else if ((p == args || p[-1] == ' ') && starts(p, "koba.token=")) token = p + 11;
    else if ((p == args || p[-1] == ' ') && starts(p, "koba.candidate=original")) candidate = 1;
    else if ((p == args || p[-1] == ' ') && starts(p, "koba.candidate=candidate")) candidate = 1;
  }
  if (token && candidate && seed > 0 && seed <= 100000) {
    text("KOBA_RESULT ");
    while ((*token >= '0' && *token <= '9') || (*token >= 'a' && *token <= 'f')) *uart = *token++;
    text(" ");
    u64 result = seed * (seed + 1) / 2;
#ifdef KOBA_WRONG
    result++;
#endif
    number(result); text("\n");
  } else text("KOBA_INVALID_INPUT\n");
  register u64 id __asm__("x0") = 0x84000008;
  __asm__ volatile("hvc #0" : "+r"(id));
  for (;;) __asm__ volatile("wfi");
}
