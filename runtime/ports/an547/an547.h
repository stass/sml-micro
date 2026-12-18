/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AN547 port's own interface, private to runtime/ports/an547: the
 * device registers it touches, the console, the end of a run and the
 * arenas the linker script places.  Addresses and fields are cited from
 * the sources the port was written against (QEMU's model of the machine,
 * Arm's CMSIS-Core for the M55); runtime/ports/an547/README.md lists them
 * with their versions.
 */

#ifndef SMLM_AN547_H
#define SMLM_AN547_H

#include <stddef.h>
#include <stdint.h>

/*
 * A CMSDK APB UART (QEMU hw/char/cmsdk-apb-uart.c): DATA, STATE, CTRL,
 * INTSTATUS/INTCLEAR, BAUDDIV, each a 32-bit register.
 */
typedef struct {
	volatile uint32_t	data;
	volatile uint32_t	state;
	volatile uint32_t	ctrl;
	volatile uint32_t	intstatus;
	volatile uint32_t	bauddiv;
} smlm_an547_uart_t;

enum {
	SMLM_AN547_UART_STATE_TX_FULL = 1u << 0,
	SMLM_AN547_UART_CTRL_TX_EN = 1u << 0,
	/* The least divisor with which the UART transmits. */
	SMLM_AN547_UART_BAUDDIV_MIN = 16,
};

/* UART0, the first serial port, at its secure alias. */
#define smlm_an547_uart0	((smlm_an547_uart_t *)0x59303000u)

/* The fault status registers of the System Control Block (Armv8-M). */
typedef struct {
	volatile uint32_t	cfsr;		/* 0xE000ED28 */
	volatile uint32_t	hfsr;		/* 0xE000ED2C */
} smlm_an547_fault_status_t;

#define smlm_an547_scb	((smlm_an547_fault_status_t *)0xE000ED28u)

/* The Coprocessor Access Control Register, and its CP10 and CP11 fields. */
#define smlm_an547_cpacr	((volatile uint32_t *)0xE000ED88u)
enum {
	SMLM_AN547_CPACR_CP10_CP11_FULL = 0xfu << 20,
};

/*
 * FPSCR's mode fields: rounding mode (RMode, bits 23:22, 0 = to nearest),
 * flush-to-zero for single and double (FZ, bit 24) and for half (FZ16,
 * bit 19).
 */
enum {
	SMLM_AN547_FPSCR_MODES = (3u << 22) | (1u << 24) | (1u << 19),
};

/*
 * Enables the FPU for privileged and unprivileged code and sets the modes
 * the runtime relies on (design section 14, "Floating-point state"):
 * rounding to nearest, subnormals kept.  Before any floating-point
 * instruction, so inline, with the barriers the architecture requires
 * after a write to CPACR.
 */
static inline void
smlm_an547_fpu_enable(void)
{
	*smlm_an547_cpacr |= SMLM_AN547_CPACR_CP10_CP11_FULL;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	__builtin_arm_set_fpscr(__builtin_arm_get_fpscr() &
	    ~(uint32_t)SMLM_AN547_FPSCR_MODES);
}

/* Semihosting's exit call (startup.c). */
enum {
	SMLM_AN547_SYS_EXIT_EXTENDED = 0x20,
	SMLM_AN547_ADP_APPLICATION_EXIT = 0x20026,
};

/* A run's status: a test passed, failed, or the core faulted. */
enum {
	SMLM_AN547_EXIT_PASS = 0,
	SMLM_AN547_EXIT_FAIL = 1,
	SMLM_AN547_EXIT_FAULT = 3,
};

/* The arenas the linker script places: FAST in DTCM, NORMAL in SRAM. */
typedef struct {
	void	*fast;
	size_t	 fast_bytes;
	void	*normal;
	size_t	 normal_bytes;
} smlm_an547_arena_t;

smlm_an547_arena_t	smlm_an547_arenas(void);

void	smlm_an547_uart_init(void);
void	smlm_an547_write(const char *text, size_t length);
void	smlm_an547_puts(const char *text);
void	smlm_an547_put_hex(uint32_t value);
[[noreturn]] void	smlm_an547_exit(int status);

/* The firmware's program: its return ends the run with that status. */
int	smlm_an547_main(void);

#endif /* SMLM_AN547_H */
