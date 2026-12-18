# AN547 port

The bare-metal port for QEMU's `mps3-an547` machine: Arm's AN547 FPGA image
for the MPS3 board, a Cortex-M55 in the Corstone SSE-300 subsystem. QEMU
checks architecture only: integer and floating-point execution, faults,
interrupt handoff, reset paths. It establishes no timing (design section 15).

| File | What it holds |
|---|---|
| `toolchain.cmake` | The CMake toolchain file of the M55 build: target, `-mcpu=cortex-m55+nomve`, hard-float ABI |
| `CMakeLists.txt` | The port library, the firmware, their QEMU tests, the link check of the archive as built for the core |
| `an547.ld` | Memory map, vector table placement, stack, arenas; asserts the runtime's writable sections empty |
| `startup.c` | Vector table, reset (stack limit, quiet machine, FPU, counter, data), fault handlers, the semihosting exit |
| `uart.c` | The console on UART0, transmit by polling |
| `clock.c` | The engine's clock (the system counter), its alarm (system timer 0) and handler, the one engine pointer the port's handlers use: `smlm_an547_init`, `smlm_an547_quiesce`, `smlm_an547_post` |
| `idle.c` | The host loop's doorbell and race-free idle (system timer 1 wakes it) |
| `script.c` | The scripted logical-time mode (design section 15, "Logical time on the bare-metal ports"): `smlm_an547_script` replays a schedule the firmware links in, its trace to the console in hex |
| `an547.h` | The port's private interface and the device registers it touches |
| `qemu_run.rb` | Runs one ELF under QEMU with a deadline, relays its output escaped, returns its status |
| `script_check.rb` | Runs a scripted-mode firmware under QEMU and smlm on the same schedule, compares the traces byte for byte |
| `schedules/` | The schedules `test_script.c` links in by `#embed`, one firmware each |
| `test_*.c` | One firmware each, a test of its own; `test_an547.h` holds what they share |

`make check C=qemu` builds and runs everything here. It needs `ARM_TOOLCHAIN`,
the root of Arm Toolchain for Embedded (plan section 2, "Device"). It also
builds `smlm` for the host, which the scripted mode's tests compare with.

## Toolchain

* The runtime and the port: the build's clang (20 or later) with
  `--target=thumbv8.1m.main-none-eabihf -mcpu=cortex-m55+nomve -mfloat-abi=hard`.
  `+nomve` keeps every MVE instruction out while keeping the scalar FPU.
* The link: lld, with `-nostdlib` and the script `an547.ld`.
* Run-time ABI helpers and memory functions: Arm Toolchain for Embedded
  23.1.0, multilib `armv8.1m.main_hard_fpdp_nomve_unaligned`. Its
  `libclang_rt.builtins.a` (compiler-rt) gives the `__aeabi_` helpers. Its
  `libc.a` (picolibc) gives `memcpy`, `memmove`, `memset` and `memcmp`, and
  `__aeabi_memclr*` beside them. The link check (`runtime/test/link_check.rb`)
  bounds what the runtime archive references: the M55 build references
  `__aeabi_ldivmod`, `__aeabi_uldivmod`, `__aeabi_memclr4`, `__aeabi_memclr8`
  and `__aeabi_memmove4`, and no floating-point helper.

## Sources

Each fact the port relies on, with where it was read. The files are under
`/Volumes/Optaine/smlmicro-sources/` on the development Mac; each directory's
`SOURCES.md` gives the URL and SHA-256.

| Fact | Source |
|---|---|
| The core starts Secure and privileged on MSP, with CPACR zero (FPU off) | QEMU v11.1.2 (commit 4fc49f46) `target/arm/cpu.c:344`, `:508-509` |
| With the SAU off every address is Secure | QEMU `target/arm/ptw.c:3176-3177` |
| Reset reads SP and PC from VTOR_S, which is 0 on QEMU's AN547 | QEMU `hw/arm/mps2-tz.c:1441`, `hw/arm/armsse.c:1015`, `target/arm/cpu.c:553-581` |
| ITCM 512 KiB at 0, DTCM 512 KiB at 0x20000000 | QEMU `hw/arm/armsse.c:1227-1238`; AN547 (DAI0547 issue C) section 4.1, 4.3 |
| SSE-300 internal SRAM, 4 MiB at 0x21000000, behind no board MPC | QEMU `hw/arm/armsse.c:1158-1179`, `hw/arm/mps2-tz.c:283-287, 1443` |
| `-kernel` places each ELF load segment at its physical address; reset uses the vector table, not the ELF entry | QEMU `hw/arm/armv7m.c:613-642` |
| UART0 at 0x49303000, secure alias 0x59303000, on the first serial port | QEMU `hw/arm/mps2-tz.c:447, 1079`, `hw/arm/armsse.c:1125-1126`; AN547 p. 26 |
| UART registers DATA, STATE (TXFULL bit 0), CTRL (TX_EN bit 0), INTSTATUS, BAUDDIV | QEMU `hw/char/cmsdk-apb-uart.c:32-51` |
| A divisor below 16 is invalid (QEMU still transmits, and logs it) | QEMU `hw/char/cmsdk-apb-uart.c:72-79` |
| CFSR 0xE000ED28, HFSR 0xE000ED2C, CPACR 0xE000ED88 | CMSIS 6.4.0 `core_cm55.h:531-580` |
| CPACR's CP10 and CP11 are bits 23:20 | QEMU `hw/intc/armv7m_nvic.c:1859-1862` |
| FPCCR resets with automatic and lazy preservation on (ASPEN, LSPEN) | QEMU `target/arm/cpu.c:543-546`; CMSIS `core_cm55.h:3154-3158` |
| The order of the 16 system vectors | QEMU `target/arm/cpu.h:70-80`; CMSIS `core_cm55.h:3879` |
| FPDSCR at 0xE000EF3C; its AHP (26), DN (25), FZ (24), RMode (23:22), FZ16 (19) | CMSIS `core_cm55.h:3147, 3210-3223, 3616` |
| The SSE-300 system counter: control frame at 0x58100000 (CNTCR EN bit 0, CNTCV 0x08/0x0c), status frame 0x58101000 (CNTCV 0x00/0x04), stopped at reset with scale 1.0 | QEMU `hw/timer/sse-counter.c:42-71, 376-385`, `hw/arm/armsse.c:1208-1224` |
| It counts MAINCLK, which is SYSCLK, 32 MHz on the AN547 | QEMU `hw/arm/armsse.c:1212`, `hw/arm/mps2-tz.c:848, 1432` |
| 0x5xxxxxxx is the secure alias of 0x4xxxxxxx, where QEMU maps the status frame (0x48101000) and the timers (0x4800n000) | QEMU `hw/arm/armsse.c:1117-1127` |
| System timers 0, 1, 2 at 0x58000000, 0x58001000, 0x58002000 on IRQs 3, 4, 5, fed by the counter | QEMU `hw/arm/armsse.c:361-389, 1272-1280` |
| Timer registers CNTPCT, CVAL (0x20, 0x24), CTL (0x2c: ENABLE, IMASK, ISTATUS); the line is high while enabled, unmasked and the count is at or past CVAL; ISTATUS is 0 while disabled (the handler does not rely on it); each write recomputes the line | QEMU `hw/timer/sse-timer.c:9-30, 51-60, 107-133, 285-320` |
| NVIC ISER, ICER, ISPR, ICPR at 0xE000E100, 0xE000E180, 0xE000E200, 0xE000E280 | CMSIS `core_cm55.h:497-503, 3581` |
| Each is an array of 16 words; ICTR at 0xE000E004, INTLINESNUM (bits 3:0) = implemented words less one | CMSIS `core_cm55.h:497-503, 1046, 1108-1109, 3567`; QEMU `hw/intc/armv7m_nvic.c:1018-1022` |
| A pending interrupt ends WFI whatever PRIMASK says | QEMU `hw/intc/armv7m_nvic.c:505-511`, `target/arm/cpu.c:163-166` |
| BKPT 0xAB is the M-profile semihosting trap; SYS_EXIT_EXTENDED (0x20) with {0x20026, status} exits QEMU with status | Arm semihosting specification (abi-aa 2026Q3) `semihosting.rst:318-333, 835-857`; QEMU `semihosting/arm-compat-semi.c:751-772` |

Unverified: that FPSCR's mode fields sit at FPDSCR's bits is from the
Armv8-M Architecture Reference Manual as remembered, not read; design
section 15 already marks that manual unread. So is the hardware behavior
the port takes from QEMU's models: the system timer's (the SSE-123 and
SSE-300 manuals are unread), and WFI ending on an interrupt that PRIMASK
masks, on which the idle's freedom from races rests. Each stays unverified
until its manual is read. The stack limit's behavior on
an exception entry that overflows (the handler then runs at the limit, and
a fault in it locks the core up, which QEMU does not model: it aborts, and
`qemu_run.rb` reports the signal)
is from the same manual, unread.
