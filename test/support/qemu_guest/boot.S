/* Synthetic ARM64 fixture. This is not Linux. */
.section .text.boot
.global _start
_start:
  b boot
  .long 0
  .quad 0x80000
  .quad image_end - _start
  .quad 0
  .quad 0
  .quad 0
  .quad 0
  .long 0x644d5241
  .long 0
boot:
  ldr x1, =0x48000000
  mov sp, x1
  bl guest_main
1: wfi
  b 1b
.ltorg
