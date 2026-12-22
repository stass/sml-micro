/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Startup's quiescence at a re-entry of the reset path with no core reset. The
 * first life masks interrupts, leaves the timer's compare and the UART's
 * transmit interrupt raised, pending and enabled, and enters the reset path
 * again; the second life finds, before it starts or unmasks anything, every
 * line disabled, the port's two not pending nor any other that was not when
 * the first life began, and both devices stopped, then unmasks, finds that no
 * handler ran in either life since, and ends the block the first opened.  Some
 * lines of devices the port does not drive are pending whenever the core
 * starts; they stay disabled.  The seed's startup does not stop the timer,
 * whose line is then pending again.
 *
 * What the first life leaves for the second lies where startup does not
 * clear it, marked with the load's own token, so what an earlier load left
 * in the same place is never taken for it.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "test_support.h"
#include "uart4.h"
#include "utimer.h"
#include "vectors.h"

/* The NVIC's words of enable and pending bits that hold every line. */
#define	LINE_WORDS	((SMLM_ALIF_HP_IRQ_LINES + 31) / 32)

typedef struct {
	uint64_t		token;	/* the load's, from the first life */
	smlm_alif_hp_run_t	run;
	uint32_t		handlers;	/* entered since the mask */
	uint32_t		pending[LINE_WORDS];	/* others' lines, as it began */
} left_t;

[[gnu::section(".noinit")]] static volatile left_t left;

/* Reads a wait here makes at most. */
#define	WAIT_READS	100000u

static void
count_handler(void)
{
	left.handlers++;
	NVIC_DisableIRQ(SMLM_ALIF_HP_IRQ_TIMER);
	NVIC_DisableIRQ(SMLM_ALIF_HP_IRQ_UART4);
	__DSB();
}

/* This firmware's table, which the linker places ahead of the port's. */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_alif_hp_vector
    test_vectors[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER) + 1] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)smlm_alif_hp_stack_top,
	[1] = smlm_alif_hp_reset,
	SMLM_ALIF_HP_EXCEPTION_VECTORS,
	[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_UART4)] = count_handler,
	[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER)] = count_handler,
};

/* Whether a line becomes pending within the bound. */
static bool
pends(IRQn_Type line)
{
	for (uint32_t i = 0; i < WAIT_READS; i++)
		if (NVIC_GetPendingIRQ(line) != 0)
			return (true);
	return (false);
}

/* Interrupts are masked from before the clock starts. */
[[noreturn]] static void
first_life(void)
{
	smlm_alif_hp_run_t run;

	for (size_t i = 0; i < LINE_WORDS; i++)
		left.pending[i] = NVIC->ISPR[i];
	/* The port's own two are never excused, whatever ran before. */
	left.pending[SMLM_ALIF_HP_IRQ_TIMER / 32] &=
	    ~(1u << SMLM_ALIF_HP_IRQ_TIMER % 32);
	left.pending[SMLM_ALIF_HP_IRQ_UART4 / 32] &=
	    ~(1u << SMLM_ALIF_HP_IRQ_UART4 % 32);
	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	smlm_alif_hp_run_out(&run, "the first life leaves its sources raised");
	/* The line whole before the UART is reset. */
	for (uint32_t i = 0; i < 100 * WAIT_READS &&
	    (UART4->lsr & UART4_LSR_TEMT) == 0; i++)
		;
	left.handlers = 0;

	smlm_alif_hp_alarm(smlm_alif_hp_now() + 1000);
	if (!pends(SMLM_ALIF_HP_IRQ_TIMER))
		smlm_alif_hp_test_fail(&run, "the timer is not pending", 0);
	UART4->ier_dlh = UART4_IER_THRE;
	NVIC_EnableIRQ(SMLM_ALIF_HP_IRQ_UART4);
	if (!pends(SMLM_ALIF_HP_IRQ_UART4))
		smlm_alif_hp_test_fail(&run, "the UART is not pending", 0);

	left.run = run;
	left.token = smlm_alif_hp_load_token;
	__DSB();
	__asm__ volatile ("msr msplim, %1\n\tmsr msp, %0\n\tbx %2" : :
	    "r" (smlm_alif_hp_stack_top), "r" (0), "r" (smlm_alif_hp_reset));
	__builtin_unreachable();
}

[[noreturn]] static void
second_life(void)
{
	smlm_alif_hp_run_t run = left.run;
	uint32_t enabled = 0, pending = 0, uart = UART4->ier_dlh;
	uint32_t running = UTIMER->cntr_running & UTIMER_CH0_BIT;
	uint32_t events = UTIMER_CH0->chan_interrupt_mask & UTIMER_EVENTS;

	for (size_t i = 0; i < LINE_WORDS; i++) {
		enabled |= NVIC->ISER[i];
		pending |= NVIC->ISPR[i] & ~left.pending[i];
	}
	/* Once: a later start of this load is a first life. */
	left.token = ~smlm_alif_hp_load_token;
	__enable_irq();
	__ISB();
	__disable_irq();

	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_resume(&run);
	if (enabled != 0)
		smlm_alif_hp_test_fail(&run, "lines enabled", enabled);
	if (pending != 0)
		smlm_alif_hp_test_fail(&run, "lines pending", pending);
	if (uart != 0)
		smlm_alif_hp_test_fail(&run, "the UART's interrupts", uart);
	if (running != 0 || events != UTIMER_EVENTS)
		smlm_alif_hp_test_fail(&run, "the timer runs", events);
	if (left.handlers != 0)
		smlm_alif_hp_test_fail(&run, "handlers ran", left.handlers);
	smlm_alif_hp_run_out(&run, "the second life finds them quiet");
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}

void
smlm_alif_hp_firmware(void)
{
	if (left.token == smlm_alif_hp_load_token)
		second_life();
	first_life();
}
