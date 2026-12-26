/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The PWM channels that the firmware's devicetree lists in the property pwms
 * of its node zephyr,user, by their places there, and the start that is to come
 * of each, a delayed item of the kernel's shared work queue.
 */

#include <zephyr/drivers/pwm.h>
#include <zephyr/init.h>
#include <zephyr/kernel.h>

#include "smlm_zephyr.h"

#define	CHANNEL(node, property, n)	PWM_DT_SPEC_GET_BY_IDX(node, n),

static const struct pwm_dt_spec channels[] = {
	DT_FOREACH_PROP_ELEM(DT_PATH(zephyr_user), pwms, CHANNEL)
};

static struct k_work_delayable starts[ARRAY_SIZE(channels)];

static void
start_due(struct k_work *work)
{
	smlm_zephyr_pwm_due((uint32_t)(k_work_delayable_from_work(work) -
	    starts));
}

static int
pwm_ready(void)
{
	for (size_t n = 0; n < ARRAY_SIZE(starts); n++)
		k_work_init_delayable(&starts[n], start_due);
	return (0);
}

SYS_INIT(pwm_ready, APPLICATION, 0);

static void
set_channel(const struct device *unit, uint32_t channel, uint32_t period,
    uint32_t pulse, pwm_flags_t flags)
{
	if (pwm_set_cycles(unit, channel, period, pulse, flags) != 0)
		k_panic();
}

/*
 * The driver refuses a period that its unit's other channels part from or that
 * its counter does not hold, and is asked for neither: a refusal is a firmware
 * whose devicetree and board's table differ.
 */
void
smlm_zephyr_pwm_set(uint32_t output, uint32_t period, uint32_t pulse,
    bool inverted)
{
	const struct pwm_dt_spec *channel = &channels[output];

	set_channel(channel->dev, channel->channel, period, pulse,
	    inverted ? PWM_POLARITY_INVERTED : PWM_POLARITY_NORMAL);
#ifdef CONFIG_SMLMICRO_PWM_SECOND_CHANNEL
	/*
	 * The driver stops a unit none of whose channels has a wave, so the next one,
	 * which no pad has, makes half of the period for as long as the output runs.
	 */
	set_channel(channel->dev, channel->channel + 1, period,
	    pulse == 0 ? 0 : period / 2, PWM_POLARITY_NORMAL);
#endif
}

void
smlm_zephyr_pwm_later(uint32_t output, uint64_t at)
{
	(void)k_work_cancel_delayable(&starts[output]);
	if (at != UINT64_MAX)
		(void)k_work_schedule(&starts[output],
		    K_TIMEOUT_ABS_TICKS((int64_t)at));
}
