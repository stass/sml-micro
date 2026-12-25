/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * As much of the kernel's ADC interface and of its signals as the port's
 * analog inputs call, for their test on a host.  The names and what they do are the
 * kernel's own, so that the port is compiled unchanged; nothing here is Zephyr's
 * code.
 */

#ifndef SMLM_FAKE_ADC_H
#define	SMLM_FAKE_ADC_H

#include <stddef.h>

#include "fake_kernel.h"

/* The time that a thread counts itself, in microseconds. */
void	k_busy_wait(uint32_t us);

struct k_poll_signal {
	unsigned int	raised;
	int		result;
};

static inline void
k_poll_signal_init(struct k_poll_signal *signal)
{
	*signal = (struct k_poll_signal){ 0 };
}

static inline void
k_poll_signal_reset(struct k_poll_signal *signal)
{
	signal->raised = 0;
}

static inline int
k_poll_signal_raise(struct k_poll_signal *signal, int result)
{
	*signal = (struct k_poll_signal){ .raised = 1, .result = result };
	return (0);
}

static inline void
k_poll_signal_check(struct k_poll_signal *signal, unsigned int *raised,
    int *result)
{
	*raised = signal->raised;
	*result = signal->result;
}

struct adc_sequence {
	uint32_t	 channels;
	void		*buffer;
	size_t		 buffer_size;
	uint8_t		 resolution;
};

/* A channel's number and the width that the devicetree states for it. */
struct adc_dt_spec {
	const struct device	*dev;
	uint8_t			 channel_id;
	uint8_t			 resolution;
};

/* The devicetree: a node with one channel, whose number is not its place. */
enum { SMLM_FAKE_CHANNEL = 3, SMLM_FAKE_RESOLUTION = 10 };
extern const struct device	smlm_fake_converter;
#define	SMLM_FAKE_EACH_io_channels(node, each)	each(node, io_channels, 0)
#define	ADC_DT_SPEC_GET_BY_IDX(node, n)	{ .dev = &smlm_fake_converter,	\
	.channel_id = SMLM_FAKE_CHANNEL, .resolution = SMLM_FAKE_RESOLUTION }

static inline bool
adc_is_ready_dt(const struct adc_dt_spec *spec)
{
	return (spec->dev == &smlm_fake_converter);
}

static inline int
adc_sequence_init_dt(const struct adc_dt_spec *spec,
    struct adc_sequence *sequence)
{
	sequence->channels = 1u << spec->channel_id;
	sequence->resolution = spec->resolution;
	return (0);
}

int	adc_channel_setup_dt(const struct adc_dt_spec *spec);
int	adc_read_async(const struct device *dev,
	    const struct adc_sequence *sequence, struct k_poll_signal *signal);

#endif /* SMLM_FAKE_ADC_H */
