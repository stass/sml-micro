/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A watch of LED1's pad through its own input, with nothing wired: a timer of
 * the chip takes the time of every edge, in steps of a sixteenth of a
 * microsecond of the clock that the PWM units count too, with no work of the
 * processor, which then writes it down.  No name of Zephyr's appears here.
 */

#ifndef SMLM_ZEPHYR_TEST_PAD_H
#define	SMLM_ZEPHYR_TEST_PAD_H

#include <stdbool.h>
#include <stdint.h>

enum { SMLM_ZEPHYR_PAD_EDGES = 4096 };

/*
 * lost: an edge came that was not written down, because there was no room or
 * the next came before the processor had its time.
 */
typedef struct smlm_zephyr_pad_record {
	const uint32_t	*edges;
	uint32_t	count;
	bool		first_rises;
	bool		lost;
} smlm_zephyr_pad_record_t;

void		smlm_zephyr_pad_watch(void);
smlm_zephyr_pad_record_t	smlm_zephyr_pad_unwatch(void);
bool		smlm_zephyr_pad_high(void);
uint32_t	smlm_zephyr_pad_steps(void);

#endif /* !SMLM_ZEPHYR_TEST_PAD_H */
