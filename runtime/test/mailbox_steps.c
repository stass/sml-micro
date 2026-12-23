/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Takes steps on the ring of a mailbox (src/mailbox.h), for
 * mailbox_replay.rb.  Each line of the standard input is a step:
 *
 *	BEFORE STEP OUTCOME AFTER
 *
 * BEFORE and AFTER are the records of the ring, head first: P1 a message of
 * one unit, P2 of two, M1 and M2 the marker of a slot, and - for an empty
 * ring.  STEP is a record, which arrives, take, which removes the head, or
 * clear.  OUTCOME is ok or full.  The ring has room for two units of messages
 * and two markers.
 *
 * A step is taken with the head of the ring at every word and with messages
 * that fill their last word and that leave bytes of it over.  The first step
 * that does not end as its line says is printed, and ends the program with
 * status 1.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "mailbox.h"
#include "smlm_image.h"

/* The words of a message's record for each unit it takes. */
#define	UNIT_WORDS	4
#define	SLOTS		2
#define	RING_WORDS	(2 * UNIT_WORDS + SLOTS)

/* The most characters of a ring's records. */
#define	RECORDS		32

typedef struct {
	uint32_t	words[RING_WORDS];
	smlm_mailbox_t	mailbox;
} ring_t;

static uint32_t
message_bytes(char units, uint32_t spare)
{
	return ((uint32_t)(units - '0') * UNIT_WORDS * 4 -
	    SMLM_IMAGE_RECORD_FRAMING_BYTES - spare);
}

/* A record's arrival: its number of units is all that tells two apart. */
static bool
arrive(ring_t *r, const char *record, uint32_t spare)
{
	smlm_mailbox_place_t place;
	const uint32_t bytes = message_bytes(record[1], spare);

	if (record[0] == 'M')
		return (smlm_mailbox_mark(&r->mailbox,
		    (uint32_t)(record[1] - '0')));
	if (!smlm_mailbox_offer(&r->mailbox, bytes, &place))
		return (false);
	for (uint32_t i = 0; i < bytes; i++) {
		if (i < place.first_bytes)
			place.first[i] = (uint8_t)record[1];
		else
			place.second[i - place.first_bytes] =
			    (uint8_t)record[1];
	}
	smlm_mailbox_publish(&r->mailbox, &place, (uint8_t)record[1], bytes);
	return (true);
}

/* Whether the head of the ring is the record, whole. */
static bool
is_head(const ring_t *r, const char *record, uint32_t spare)
{
	const uint32_t bytes = message_bytes(record[1], spare);
	smlm_mailbox_head_t head;
	bool same;

	if (record[0] == 'M')
		return (smlm_mailbox_head(&r->mailbox, &head) ==
		    SMLM_MAILBOX_MARKER &&
		    head.slot == (uint32_t)(record[1] - '0'));
	if (smlm_mailbox_head(&r->mailbox, &head) != SMLM_MAILBOX_MESSAGE)
		return (false);
	same = head.record.bytes == bytes && head.arrival == bytes &&
	    head.sender == (uint8_t)record[1];
	for (uint32_t i = 0; same && i < bytes; i++)
		same = (i < head.record.first_bytes ? head.record.first[i] :
		    head.record.second[i - head.record.first_bytes]) ==
		    (uint8_t)record[1];
	return (same);
}

/* Whether the ring holds the records and no more; it is empty afterwards. */
static bool
holds(ring_t *r, const char *records, uint32_t spare)
{
	smlm_mailbox_head_t head;

	for (; *records != '\0' && *records != '-'; records += 2) {
		if (!is_head(r, records, spare))
			return (false);
		smlm_mailbox_remove(&r->mailbox);
	}
	return (smlm_mailbox_head(&r->mailbox, &head) == SMLM_MAILBOX_EMPTY);
}

static bool
step(const char *before, const char *what, const char *outcome,
    const char *after, uint32_t head, uint32_t spare)
{
	bool ok = true;
	ring_t r;

	memset(&r, 0, sizeof(r));
	smlm_mailbox_init(&r.mailbox, r.words, RING_WORDS, SLOTS);
	r.mailbox.head = head;
	for (; *before != '\0' && *before != '-'; before += 2)
		if (!arrive(&r, before, spare))
			return (false);
	if (strcmp(what, "take") == 0)
		smlm_mailbox_remove(&r.mailbox);
	else if (strcmp(what, "clear") == 0)
		smlm_mailbox_clear(&r.mailbox);
	else
		ok = arrive(&r, what, spare);
	return (ok == (strcmp(outcome, "ok") == 0) &&
	    holds(&r, after, spare));
}

int
main(void)
{
	char before[RECORDS], what[RECORDS], outcome[RECORDS], after[RECORDS];
	unsigned steps = 0;

	while (scanf("%31s %31s %31s %31s", before, what, outcome,
	    after) == 4) {
		for (uint32_t head = 0; head < RING_WORDS; head++) {
			for (uint32_t spare = 0; spare < 4; spare++) {
				if (!step(before, what, outcome, after, head,
				    spare)) {
					printf("%s %s: not %s %s\n", before,
					    what, outcome, after);
					return (1);
				}
			}
		}
		steps++;
	}
	printf("%u steps\n", steps);
	return (0);
}
