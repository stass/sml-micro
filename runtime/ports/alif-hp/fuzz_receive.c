/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "fuzz_receive.h"

#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include "receive.h"

enum { LINE_BYTES = SMLM_RUN_RUNNER_LINE_BYTES, POLL_BYTES = 3 };

/* The longest time since the first byte the target lets pass: half a period. */
#define	ELAPSED_LIMIT	((uint64_t)1 << 31)

/* Whether two decisions agree in everything a caller may act on. */
static bool
same(smlm_alif_hp_received_t got, bool over, smlm_run_taken_t want)
{
	if (got.over != over)
		return (false);
	if (!over)
		return (true);
	if (got.taken.accepted != want.accepted)
		return (false);
	if (!want.accepted)
		return (got.taken.why == want.why);
	return (got.taken.kind == want.kind && got.taken.value == want.value);
}

void
smlm_alif_hp_fuzz_receive(const uint8_t *data, size_t size)
{
	static const smlm_run_taken_t form = { .accepted = false,
	    .why = SMLM_RUN_REFUSAL_FORM };
	smlm_alif_hp_receive_t receive = smlm_alif_hp_receive_begin();
	uint8_t bytes[LINE_BYTES];
	size_t count = 0;
	uint64_t now = 0, first = 0;

	if (size < 4)
		return;
	now = (uint64_t)data[0] << 24 | (uint64_t)data[1] << 16 |
	    (uint64_t)data[2] << 8 | data[3];
	for (size_t at = 4; at + POLL_BYTES <= size; at += POLL_BYTES) {
		uint8_t what = data[at];
		uint64_t step = data[at + 1];
		smlm_alif_hp_poll_t poll;
		smlm_alif_hp_received_t got;
		smlm_run_taken_t want = form;
		bool over = true;

		now += (what & SMLM_ALIF_HP_FUZZ_LONG) != 0 ? step << 16 : step;
		if (count > 0 && now - first >= ELAPSED_LIMIT)
			return;
		poll = (smlm_alif_hp_poll_t){ .now = (uint32_t)now,
		    .ready = (what & SMLM_ALIF_HP_FUZZ_READY) != 0,
		    .byte = data[at + 2],
		    .fault = (what & SMLM_ALIF_HP_FUZZ_FAULT) != 0 };
		got = smlm_alif_hp_receive_step(&receive, poll,
		    SMLM_ALIF_HP_FUZZ_BOUND);

		if (count > 0 && now - first > SMLM_ALIF_HP_FUZZ_BOUND)
			;	/* late: refused for its form */
		else if (poll.fault)
			;	/* a receiver fault: refused for its form */
		else if (!poll.ready)
			over = false;
		else {
			if (count == 0)
				first = now;
			bytes[count++] = poll.byte;
			if (count < LINE_BYTES)
				over = false;
			else
				want = smlm_run_take(bytes);
		}
		if (!same(got, over, want))
			abort();
		if (over) {
			/* Spent: another poll with a byte changes nothing. */
			size_t taken = receive.count;
			uint8_t line[LINE_BYTES];

			memcpy(line, receive.line, sizeof(line));
			poll.ready = true;
			poll.fault = false;
			if (!same(smlm_alif_hp_receive_step(&receive, poll,
			    SMLM_ALIF_HP_FUZZ_BOUND), true, form) ||
			    receive.count != taken ||
			    memcmp(line, receive.line, sizeof(line)) != 0)
				abort();
			return;
		}
	}
}
