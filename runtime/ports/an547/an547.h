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

#include "smlmicro.h"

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
 * The Floating-Point Default Status Control Register: the modes a new
 * floating-point context, such as an interrupt handler's, takes into FPSCR.
 */
#define smlm_an547_fpdscr	((volatile uint32_t *)0xE000EF3Cu)

/*
 * The mode fields of FPSCR and FPDSCR, at the same bits in both: alternative
 * half precision (AHP, bit 26), default NaN (DN, bit 25), flush-to-zero for
 * single and double (FZ, bit 24), rounding mode (RMode, bits 23:22, 0 = to
 * nearest), flush-to-zero for half (FZ16, bit 19).  Zero in each is IEEE
 * 754's behavior.
 */
enum {
	SMLM_AN547_FPSCR_MODES = (1u << 26) | (1u << 25) | (1u << 24) |
	    (3u << 22) | (1u << 19),
};

/*
 * Enables the FPU for privileged and unprivileged code and sets the modes
 * the runtime relies on (design section 14, "Floating-point state"):
 * rounding to nearest, subnormals kept, NaNs propagated, IEEE half
 * precision.  FPSCR gets them for the reset code and the engine thread,
 * FPDSCR for every handler, whose new context takes its modes from it.
 * Before any floating-point instruction, so inline, with the barriers the
 * architecture requires after a write to CPACR.
 */
static inline void
smlm_an547_fpu_enable(void)
{
	*smlm_an547_cpacr |= SMLM_AN547_CPACR_CP10_CP11_FULL;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	*smlm_an547_fpdscr &= ~(uint32_t)SMLM_AN547_FPSCR_MODES;
	__builtin_arm_set_fpscr(__builtin_arm_get_fpscr() &
	    ~(uint32_t)SMLM_AN547_FPSCR_MODES);
}

/*
 * The SSE-300 system counter (QEMU hw/timer/sse-counter.c): a 64-bit count
 * of SYSCLK cycles, 32 MHz on the AN547, stopped at reset.  The control
 * frame enables it; the status frame reads it.  Both at their secure
 * aliases.
 */
typedef struct {
	volatile uint32_t	cntcr;		/* 0x00, EN bit 0 */
	volatile uint32_t	cntsr;		/* 0x04 */
	volatile uint32_t	cntcv_lo;	/* 0x08 */
	volatile uint32_t	cntcv_hi;	/* 0x0c */
} smlm_an547_counter_control_t;

typedef struct {
	volatile uint32_t	cntcv_lo;	/* 0x00 */
	volatile uint32_t	cntcv_hi;	/* 0x04 */
} smlm_an547_counter_status_t;

#define smlm_an547_counter_control					\
	((smlm_an547_counter_control_t *)0x58100000u)
#define smlm_an547_counter_status					\
	((smlm_an547_counter_status_t *)0x58101000u)

enum {
	SMLM_AN547_CNTCR_EN = 1u << 0,
	SMLM_AN547_TICK_HZ = 32000000,
};

/*
 * An SSE-300 system timer (QEMU hw/timer/sse-timer.c): it compares the
 * system counter with a 64-bit value and, while enabled and unmasked,
 * holds its interrupt line high for as long as the count is at or past it.
 */
typedef struct {
	volatile uint32_t	cntpct_lo;	/* 0x00 */
	volatile uint32_t	cntpct_hi;	/* 0x04 */
	uint32_t		reserved0[2];
	volatile uint32_t	cntfrq;		/* 0x10 */
	uint32_t		reserved1[3];
	volatile uint32_t	cval_lo;	/* 0x20 */
	volatile uint32_t	cval_hi;	/* 0x24 */
	volatile uint32_t	tval;		/* 0x28 */
	volatile uint32_t	ctl;		/* 0x2c */
} smlm_an547_timer_t;

static_assert(offsetof(smlm_an547_timer_t, ctl) == 0x2c,
    "CNTP_CTL sits at 0x2c");

enum {
	SMLM_AN547_TIMER_CTL_ENABLE = 1u << 0,
	SMLM_AN547_TIMER_CTL_IMASK = 1u << 1,
	SMLM_AN547_TIMER_CTL_ISTATUS = 1u << 2,
};

/*
 * The system timers the port uses, each with its interrupt line: timer 0 is
 * the engine's alarm, timer 1 wakes the idle host, timer 2 is left to the
 * firmware as a device.
 */
#define smlm_an547_timer(n)						\
	((smlm_an547_timer_t *)(0x58000000u + 0x1000u * (n)))

enum {
	SMLM_AN547_TIMERS = 3,
	SMLM_AN547_IRQ_ALARM = 3,
	SMLM_AN547_IRQ_WAKE = 4,
	SMLM_AN547_IRQ_DEVICE = 5,
	/* External interrupts in the vector table: 0 to IRQ_DEVICE. */
	SMLM_AN547_IRQS = SMLM_AN547_IRQ_DEVICE + 1,
};

/*
 * The NVIC's enable, disable, set-pending and clear-pending registers, one
 * bit per interrupt, each an array of words; the port's interrupts all sit
 * in the first word.  The Interrupt Controller Type Register's INTLINESNUM
 * is the number of words the core implements, less one.
 */
#define smlm_an547_nvic_iser	((volatile uint32_t *)0xE000E100u)
#define smlm_an547_nvic_icer	((volatile uint32_t *)0xE000E180u)
#define smlm_an547_nvic_ispr	((volatile uint32_t *)0xE000E200u)
#define smlm_an547_nvic_icpr	((volatile uint32_t *)0xE000E280u)
#define smlm_an547_ictr		((volatile uint32_t *)0xE000E004u)

enum {
	SMLM_AN547_ICTR_INTLINESNUM = 0xfu,
};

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

/*
 * The engine's clock and alarm (clock.c).  smlm_an547_init() is the one way
 * to an engine on this port: it initializes the engine with the port's
 * clock, which reset started, and alarm, stores the engine for the port's
 * handlers and only then enables the alarm's interrupt.  One engine at a
 * time, because there is one alarm: a second is SMLM_ERR_PORT until
 * smlm_an547_quiesce() has forgotten the first.  So is an engine over a
 * machine that is not quiet (design section 14, "Quiescence"): a system
 * timer enabled or an NVIC line enabled; a firmware enables its sources
 * only after smlm_an547_init() has returned.
 *
 * smlm_an547_quiesce(), from the thread, disables every system timer at the
 * device and every NVIC line, clears what is pending and forgets the
 * engine; reset calls it before anything else.  smlm_an547_post(), from any
 * handler or the thread, posts to the engine the port's handlers serve
 * through smlm_post_isr(), with interrupts masked, so the calls for one
 * queue never overlap whoever makes them; false, posting nothing,
 * with no engine, before smlm_an547_init() or after smlm_an547_quiesce().
 */
smlm_err	smlm_an547_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg);

/*
 * The same in logical time, for the scripted mode (script.c): the engine on
 * the scripted mode's port, whose clock, stop and trace come from its
 * schedule, with the alarm's interrupt left disabled, since no alarm of a
 * schedule fires.  The same refusals; smlm_an547_quiesce() forgets it.
 */
smlm_err	smlm_an547_init_scripted(smlm_engine_t **out,
    const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
    const smlm_port_t *port);

/*
 * The scripted logical-time mode (script.c; design section 15, "Logical
 * time on the bare-metal ports"): replays the schedule of size bytes at
 * schedule, which the firmware links in, as smlm does in logical time on a
 * POSIX host (design section 21).  It reads the schedule whole first, with
 * the runtime's readers of either form under the mode's limits, and runs
 * nothing of one they refuse; then it makes the engine of its init in the
 * arenas the linker script places, makes the schedule's host calls in
 * order and answers every intake from the schedule.  Each record of the
 * trace the engine writes goes to the console as it is written, one line
 * "trace " followed by the record's bytes in lowercase hex.  Every other
 * line it writes starts "schedule: "; none holds a byte of the schedule.
 * Returns one of the statuses below.
 */
enum {
	SMLM_AN547_SCRIPT_FOLLOWED = 0,	/* followed to its end */
	SMLM_AN547_SCRIPT_REFUSED = 2,	/* refused, malformed or unsupported;
					   or init's configuration refused */
	SMLM_AN547_SCRIPT_DIVERGED = 4,	/* the run departed from it */
};
int	smlm_an547_script(const uint8_t *schedule, size_t size);
void		smlm_an547_quiesce(void);
bool		smlm_an547_post(uint32_t queue, const smlm_event_t *event);
uint64_t	smlm_an547_now(void);
void		smlm_an547_alarm(uint64_t at);

/* Starts the system counter; reset calls it, before the firmware runs. */
void		smlm_an547_clock_start(void);

/* The handlers of IRQ_ALARM and IRQ_WAKE; the core alone enters them. */
void		smlm_an547_alarm_irq(void);
void		smlm_an547_wake_irq(void);

/*
 * The host loop's doorbell and idle (idle.c), design section 14 "The host
 * loop".  ring may be called from any handler; clear and idle_until from
 * the host loop.  idle_until returns at once if the doorbell has rung since
 * the last clear or the clock has reached wake, and otherwise sleeps until
 * one of them or any interrupt; it may return early, never miss either.
 */
void		smlm_an547_doorbell_ring(void);
void		smlm_an547_doorbell_clear(void);
void		smlm_an547_idle_until(uint64_t wake);

/*
 * The handler of IRQ_DEVICE, timer 2's interrupt.  A firmware that enables
 * that interrupt defines it in an object file it links, not in an archive,
 * whose member the port's weak default would keep out; otherwise it reports
 * an unexpected exception.
 */
void		smlm_an547_device_irq(void);

/* The firmware's program: its return ends the run with that status. */
int	smlm_an547_main(void);

#endif /* SMLM_AN547_H */
