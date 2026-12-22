/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The universal timer's channel 0 as the engine's counter and its one
 * compare: it counts up over its whole 32 bits at the system bus clock,
 * with compare A matching, its buffering off so that a write takes effect
 * at once, and every event masked but compare A's.
 *
 * All of it is Device memory of one peripheral, so accesses reach it in
 * program order: a reading of the counter issued after a write of the
 * compare or of the event's bit follows its effect.
 */

#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "timer.h"
#include "utimer.h"

void
smlm_alif_hp_channel_stop(void)
{
	UTIMER->clock_enable |= UTIMER_CH0_BIT;
	for (size_t i = 0; i < UTIMER_SOURCES; i++)
		UTIMER_CH0->sources[i] = 0;
	/* The global block stops only a channel that takes its stop. */
	UTIMER_CH0->sources[UTIMER_STOP_1] = UTIMER_PGM_EN;
	UTIMER->cntr_stop = UTIMER_CH0_BIT;
	UTIMER_CH0->cntr_ctrl = 0;
	UTIMER_CH0->compare_ctrl_a = 0;
	UTIMER_CH0->compare_ctrl_b = 0;
	UTIMER_CH0->chan_interrupt_mask = UTIMER_EVENTS;
	UTIMER_CH0->chan_interrupt = UTIMER_EVENTS;
	/* The read completes the writes before it. */
	(void)UTIMER_CH0->chan_interrupt_mask;
	__DSB();
}

void
smlm_alif_hp_channel_start(uint32_t count)
{
	smlm_alif_hp_channel_stop();
	UTIMER_CH0->buf_op_ctrl = 0;
	UTIMER_CH0->cntr_ptr = UINT32_MAX;
	UTIMER_CH0->cntr = count;
	/* As far ahead as a compare can be, until a settling writes one. */
	UTIMER_CH0->compare_a = count - 1;
	UTIMER_CH0->compare_ctrl_a = UTIMER_COMPARE_EN;
	UTIMER_CH0->chan_interrupt_mask = UTIMER_EVENTS & ~UTIMER_COMPARE_A;
	UTIMER_CH0->sources[UTIMER_START_1] = UTIMER_PGM_EN;
	UTIMER_CH0->cntr_ctrl = UTIMER_CNTR_EN;
	UTIMER->cntr_start = UTIMER_CH0_BIT;
	__DSB();
}

bool
smlm_alif_hp_counter_advances(void)
{
	/* One read takes many ticks; a few allow for the start's own time. */
	enum { READS = 16 };
	uint32_t first = smlm_alif_hp_counter();

	for (int i = 0; i < READS; i++)
		if (smlm_alif_hp_counter() != first)
			return (true);
	return (false);
}

uint32_t
smlm_alif_hp_counter(void)
{
	return (UTIMER_CH0->cntr);
}

void
smlm_alif_hp_compare_set(uint32_t count)
{
	UTIMER_CH0->compare_a = count;
}

void
smlm_alif_hp_compare_event_clear(void)
{
	UTIMER_CH0->chan_interrupt = UTIMER_COMPARE_A;
}
