/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The analog inputs: the converter's channels that the firmware's devicetree
 * lists in the property io-channels of its node zephyr,user, by their places.
 *
 * Zephyr's plain call would wait for a converter that has stopped for good, and
 * sleep, which takes longer than the conversion.  So a conversion is asked for by
 * the call that signals its end, the thread holds the processor for the converter's
 * time, and looks once.  The time is counted in the thread's own instructions, not
 * by a clock, which would run on while a handler of the radio's keeps out the one
 * that starts the conversion.  The count stands still then, and the converter's
 * handlers have run before it goes on, so none is missed on their account.
 *
 * One that has not ended by then is the converter's until it does, with the place of
 * its result, and no other is asked for before: Zephyr's driver would wait for its
 * end too.  For the same reason nothing else in the firmware may use the converter
 * from another thread.
 */

#include <zephyr/drivers/adc.h>
#include <zephyr/init.h>
#include <zephyr/kernel.h>

#include "board.h"
#include "smlm_zephyr.h"

#define	CHANNEL(node, property, n)	ADC_DT_SPEC_GET_BY_IDX(node, n),

static const struct adc_dt_spec channels[] = {
	DT_FOREACH_PROP_ELEM(DT_PATH(zephyr_user), io_channels, CHANNEL)
};

/* Whether the last conversion asked for has ended, and its result. */
static struct k_poll_signal ended;
static int16_t converted;

/* A signal that is raised says 0 for a result that is there. */
static bool
has_ended(int *error)
{
	unsigned int raised;

	k_poll_signal_check(&ended, &raised, error);
	return (raised != 0);
}

/*
 * The driver refuses a channel that it was not given or a sequence that it does not
 * know, and is asked for neither: a refusal is a firmware whose devicetree is wrong.
 */
uint32_t
smlm_zephyr_analog_count(uint32_t input)
{
	const struct adc_dt_spec *channel = &channels[input];
	struct adc_sequence sequence = {
		.buffer = &converted,
		.buffer_size = sizeof(converted),
	};
	int error;

#ifndef SMLM_ZEPHYR_SEED_ASKS_AGAIN
	if (!has_ended(&error))
		return (0);
#endif
	k_poll_signal_reset(&ended);
	if (adc_sequence_init_dt(channel, &sequence) != 0 ||
	    adc_read_async(channel->dev, &sequence, &ended) != 0)
		k_panic();
	k_busy_wait(SMLM_ZEPHYR_ANALOG_WAIT_US);
#ifdef SMLM_ZEPHYR_SEED_WAITS_FOR_GOOD
	while (!has_ended(&error))
		k_busy_wait(1);
#endif
	return (has_ended(&error) && error == 0 ? (uint32_t)converted : 0);
}

static int
analog_ready(void)
{
	k_poll_signal_init(&ended);
	(void)k_poll_signal_raise(&ended, 0);
	for (size_t n = 0; n < ARRAY_SIZE(channels); n++)
		if (!adc_is_ready_dt(&channels[n]) ||
		    adc_channel_setup_dt(&channels[n]) != 0)
			k_panic();
	return (0);
}

SYS_INIT(analog_ready, APPLICATION, 0);
