/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * As much of the kernel's delayed work and of its PWM interface as the port's
 * outputs call, for their test on a host.  The names and what they do are the
 * kernel's own, so that the port is compiled unchanged; nothing here is
 * Zephyr's code.
 */

#ifndef SMLM_FAKE_PWM_H
#define	SMLM_FAKE_PWM_H

#include <stddef.h>

#include "fake_kernel.h"

struct k_work {
	void	(*handler)(struct k_work *work);
};

struct k_work_delayable {
	struct k_work	work;
	bool		scheduled;
	int64_t		at;
};

void	k_work_init_delayable(struct k_work_delayable *work,
	    void (*handler)(struct k_work *work));
int	k_work_schedule(struct k_work_delayable *work, k_timeout_t at);
int	k_work_cancel_delayable(struct k_work_delayable *work);

static inline struct k_work_delayable *
k_work_delayable_from_work(struct k_work *work)
{
	return ((struct k_work_delayable *)(void *)work);
}

struct pwm_dt_spec {
	const struct device	*dev;
	uint32_t		 channel;
};

typedef uint16_t	pwm_flags_t;

#define	PWM_POLARITY_NORMAL	0
#define	PWM_POLARITY_INVERTED	1

/* The devicetree: a node with a channel for each output, each of a unit of its own. */
extern const struct device	smlm_fake_units[SMLM_FAKE_OUTPUTS];
#if SMLM_FAKE_OUTPUTS == 2
#define	SMLM_FAKE_EACH_pwms(node, each)	each(node, pwms, 0) each(node, pwms, 1)
#else
#define	SMLM_FAKE_EACH_pwms(node, each)	\
	each(node, pwms, 0) each(node, pwms, 1) each(node, pwms, 2)
#endif
#define	PWM_DT_SPEC_GET_BY_IDX(node, n)	{ .dev = &smlm_fake_units[n] }

int	pwm_set_cycles(const struct device *dev, uint32_t channel,
	    uint32_t period, uint32_t pulse, uint16_t flags);

#endif /* SMLM_FAKE_PWM_H */
