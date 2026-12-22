/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "receive.h"

static smlm_alif_hp_received_t
waiting(void)
{
	return ((smlm_alif_hp_received_t){ .over = false });
}

static smlm_alif_hp_received_t
refused_for_form(smlm_alif_hp_receive_t *receive)
{
	receive->spent = true;
	return ((smlm_alif_hp_received_t){ .over = true,
	    .taken = { .accepted = false, .why = SMLM_RUN_REFUSAL_FORM } });
}

smlm_alif_hp_receive_t
smlm_alif_hp_receive_begin(void)
{
	return ((smlm_alif_hp_receive_t){ .count = 0 });
}

smlm_alif_hp_received_t
smlm_alif_hp_receive_step(smlm_alif_hp_receive_t *receive,
    smlm_alif_hp_poll_t poll, uint32_t bound)
{
	smlm_alif_hp_received_t received;

	/* A spent receive takes nothing more, whoever steps it. */
	if (receive->spent)
		return (refused_for_form(receive));
	/*
	 * The bound counts from the first byte's poll; the difference is taken
	 * modulo the counter's range, which is right while less than one
	 * period passes, and the bound is far below one.
	 */
#ifndef SMLM_ALIF_HP_SEED_NO_BOUND
	if (receive->count > 0 && (uint32_t)(poll.now - receive->first) > bound)
		return (refused_for_form(receive));
#else
	/* Seeded fault: no time bound. */
	(void)bound;
#endif
	if (poll.fault)
		return (refused_for_form(receive));
	if (!poll.ready)
		return (waiting());
	if (receive->count == 0)
		receive->first = poll.now;
	receive->line[receive->count++] = poll.byte;
	if (receive->count < sizeof(receive->line))
		return (waiting());
	receive->spent = true;
	received = (smlm_alif_hp_received_t){ .over = true,
	    .taken = smlm_run_take(receive->line) };
#ifdef SMLM_ALIF_HP_SEED_LINE_UNCHECKED
	/* Seeded fault: a line whose checksum is wrong is acted on. */
	received.taken.accepted |=
	    received.taken.why == SMLM_RUN_REFUSAL_CHECKSUM;
#endif
	return (received);
}
