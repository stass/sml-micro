/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The ring of a mailbox (src/mailbox.h): messages of every split over the
 * ring's end, the largest in an empty area with markers in the ring, a ring
 * filled to its last word, refusals that change nothing, the framing, and a
 * long run of arrivals and removals against a queue of its own.
 *
 * A ring lies in a buffer with GUARD words of PATTERN on both sides, so a
 * write outside it shows as a changed word.
 */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "mailbox.h"
#include "smlm_image.h"
#include "unit.h"

#define	GUARD		4
#define	PATTERN		UINT32_C(0xa5a5a5a5)
#define	LARGEST		SMLM_IMAGE_GREATEST_MESSAGE_LIMIT
#define	FRAMING		(SMLM_IMAGE_RECORD_FRAMING_BYTES / 4)
#define	LARGEST_RECORD	(FRAMING + LARGEST / 4)
#define	MOST_MARKERS	3
#define	MOST_WORDS	(LARGEST_RECORD + 32)

typedef struct {
	uint32_t	words[GUARD + MOST_WORDS + GUARD];
	uint32_t	size;
	smlm_mailbox_t	mailbox;
} box_t;

/* An empty ring of size words, its head at offset head. */
static void
box_init(box_t *b, uint32_t size, uint32_t registrations, uint32_t head)
{
	for (uint32_t i = 0; i < GUARD + MOST_WORDS + GUARD; i++)
		b->words[i] = PATTERN;
	b->size = size;
	smlm_mailbox_init(&b->mailbox, &b->words[GUARD], size, registrations);
	b->mailbox.head = head;
}

static bool
box_intact(const box_t *b)
{
	bool intact = true;

	for (uint32_t i = 0; i < GUARD; i++)
		intact = intact && b->words[i] == PATTERN;
	for (uint32_t i = GUARD + b->size; i < GUARD + MOST_WORDS + GUARD; i++)
		intact = intact && b->words[i] == PATTERN;
	return (intact);
}

static uint8_t
message_byte(uint32_t seed, uint32_t i)
{
	return ((uint8_t)(seed * 37 + i * 11 + (i >> 8)));
}

/* Sends a message of bytes bytes made from seed, which is its arrival too. */
static bool
put(box_t *b, uint32_t bytes, uint32_t seed)
{
	smlm_mailbox_place_t place;

	if (!smlm_mailbox_offer(&b->mailbox, bytes, &place))
		return (false);
	for (uint32_t i = 0; i < bytes; i++) {
		if (i < place.first_bytes)
			place.first[i] = message_byte(seed, i);
		else
			place.second[i - place.first_bytes] =
			    message_byte(seed, i);
	}
	smlm_mailbox_publish(&b->mailbox, &place, (uint16_t)seed, seed);
	return (true);
}

/* Whether the head is the message that put() makes, which is then removed. */
static bool
take(box_t *b, uint32_t bytes, uint32_t seed)
{
	smlm_mailbox_head_t head;
	const smlm_record_t *r = &head.record;
	bool same;

	if (smlm_mailbox_head(&b->mailbox, &head) != SMLM_MAILBOX_MESSAGE)
		return (false);
	same = r->bytes == bytes && head.sender == (uint16_t)seed &&
	    head.arrival == seed;
	for (uint32_t i = 0; same && i < bytes; i++)
		same = (i < r->first_bytes ? r->first[i] :
		    r->second[i - r->first_bytes]) == message_byte(seed, i);
	smlm_mailbox_remove(&b->mailbox);
	return (same);
}

/* Whether the head is the marker of slot, which is then removed. */
static bool
take_marker(box_t *b, uint32_t slot)
{
	smlm_mailbox_head_t head;

	if (smlm_mailbox_head(&b->mailbox, &head) != SMLM_MAILBOX_MARKER ||
	    head.slot != slot)
		return (false);
	smlm_mailbox_remove(&b->mailbox);
	return (true);
}

static bool
empty(const box_t *b)
{
	smlm_mailbox_head_t head;

	return (smlm_mailbox_head(&b->mailbox, &head) == SMLM_MAILBOX_EMPTY);
}

/* A ring of the largest record and no more takes it at every head. */
static void
test_every_split(smlm_unit_t *unit)
{
	box_t b;

	for (uint32_t head = 0; head < LARGEST_RECORD; head++) {
		for (uint32_t bytes = LARGEST - 8; bytes <= LARGEST; bytes++) {
			box_init(&b, LARGEST_RECORD, 0, head);
			SMLM_CHECK(unit, put(&b, bytes, bytes));
			SMLM_CHECK(unit, !empty(&b));
			SMLM_CHECK(unit, take(&b, bytes, bytes));
			SMLM_CHECK(unit, empty(&b));
			SMLM_CHECK(unit, box_intact(&b));
		}
	}
}

/*
 * The largest message enters an area without messages, with every number of
 * markers in the ring and the head at every word.
 */
static void
test_largest_behind_markers(smlm_unit_t *unit)
{
	const uint32_t size = LARGEST_RECORD + MOST_MARKERS;
	box_t b;

	for (uint32_t head = 0; head < size; head++) {
		for (uint32_t markers = 0; markers <= MOST_MARKERS;
		    markers++) {
			box_init(&b, size, MOST_MARKERS, head);
			for (uint32_t i = 0; i < markers; i++)
				SMLM_CHECK(unit, smlm_mailbox_mark(&b.mailbox,
				    i));
			SMLM_CHECK(unit, put(&b, LARGEST, head));
			for (uint32_t i = markers; i < MOST_MARKERS; i++)
				SMLM_CHECK(unit, smlm_mailbox_mark(&b.mailbox,
				    i));
			for (uint32_t i = 0; i < markers; i++)
				SMLM_CHECK(unit, take_marker(&b, i));
			SMLM_CHECK(unit, take(&b, LARGEST, head));
			for (uint32_t i = markers; i < MOST_MARKERS; i++)
				SMLM_CHECK(unit, take_marker(&b, i));
			SMLM_CHECK(unit, empty(&b));
			SMLM_CHECK(unit, box_intact(&b));
		}
	}
}

/*
 * A message that takes the last word of the area enters, and one of a byte
 * more is refused with every word of the ring and of the mailbox as it was.
 */
static void
test_exact_fit(smlm_unit_t *unit)
{
	const uint32_t size = 2 * FRAMING + 8 + 1;
	box_t b, before;

	for (uint32_t head = 0; head < size; head++) {
		box_init(&b, size, 1, head);
		SMLM_CHECK(unit, put(&b, 12, 1));
		memcpy(&before, &b, sizeof(b));
		SMLM_CHECK(unit, !put(&b, 21, 2));
		SMLM_CHECK(unit, !put(&b, LARGEST, 2));
		SMLM_CHECK(unit, memcmp(&b, &before, sizeof(b)) == 0);
		SMLM_CHECK(unit, put(&b, 20, 3));
		memcpy(&before, &b, sizeof(b));
		SMLM_CHECK(unit, !put(&b, 0, 4));
		SMLM_CHECK(unit, memcmp(&b, &before, sizeof(b)) == 0);
		SMLM_CHECK(unit, take(&b, 12, 1));
		SMLM_CHECK(unit, take(&b, 20, 3));
		SMLM_CHECK(unit, box_intact(&b));
	}
}

/* An offer that nobody publishes leaves the ring without a record. */
static void
test_offer_alone(smlm_unit_t *unit)
{
	smlm_mailbox_place_t place;
	box_t b;

	box_init(&b, 16, 0, 9);
	SMLM_CHECK(unit, smlm_mailbox_offer(&b.mailbox, 30, &place));
	memset(place.first, 0xff, place.first_bytes);
	SMLM_CHECK(unit, empty(&b));
	SMLM_CHECK(unit, put(&b, 30, 7));
	SMLM_CHECK(unit, take(&b, 30, 7));
	SMLM_CHECK(unit, empty(&b));
}

static void
test_framing(smlm_unit_t *unit)
{
	const uint32_t size = LARGEST_RECORD;
	smlm_mailbox_place_t place;
	smlm_mailbox_head_t at_head;
	box_t b;

	for (uint32_t head = 0; head < size; head++) {
		box_init(&b, size, 0, head);
		SMLM_CHECK(unit, smlm_mailbox_offer(&b.mailbox, LARGEST,
		    &place));
		smlm_mailbox_publish(&b.mailbox, &place, UINT16_MAX,
		    UINT64_C(0xfedcba9876543210));
		SMLM_CHECK_EQ(unit, smlm_mailbox_head(&b.mailbox, &at_head),
		    SMLM_MAILBOX_MESSAGE);
		SMLM_CHECK_EQ(unit, at_head.record.bytes, LARGEST);
		SMLM_CHECK_EQ(unit, at_head.sender, UINT16_MAX);
		SMLM_CHECK(unit,
		    at_head.arrival == UINT64_C(0xfedcba9876543210));
	}
}

/* A process without a mailbox, whose ring takes nothing and holds nothing. */
static void
test_no_ring(smlm_unit_t *unit)
{
	smlm_mailbox_place_t place;
	smlm_mailbox_t none = { 0 };
	smlm_mailbox_head_t head;

	SMLM_CHECK(unit, !smlm_mailbox_offer(&none, 0, &place));
	SMLM_CHECK_EQ(unit, smlm_mailbox_head(&none, &head),
	    SMLM_MAILBOX_EMPTY);
	smlm_mailbox_clear(&none);
	smlm_mailbox_init(&none, NULL, 2, 3);
	SMLM_CHECK(unit, !smlm_mailbox_offer(&none, 0, &place));
}

/*
 * Calls that break a caller's duty change nothing: a removal from an empty
 * ring, a marker past the words set aside, a message no app may send.
 */
static void
test_refused_calls(smlm_unit_t *unit)
{
	smlm_mailbox_place_t place;
	box_t b, before;

	box_init(&b, 9, 1, 3);
	SMLM_CHECK(unit, put(&b, 20, 1));
	SMLM_CHECK(unit, smlm_mailbox_mark(&b.mailbox, 0));
	memcpy(&before, &b, sizeof(b));
	SMLM_CHECK(unit, !smlm_mailbox_mark(&b.mailbox, 1));
	SMLM_CHECK(unit, memcmp(&b, &before, sizeof(b)) == 0);
	SMLM_CHECK(unit, take(&b, 20, 1));
	SMLM_CHECK(unit, take_marker(&b, 0));
	memcpy(&before, &b, sizeof(b));
	smlm_mailbox_remove(&b.mailbox);
	SMLM_CHECK(unit, memcmp(&b, &before, sizeof(b)) == 0);
	SMLM_CHECK(unit, !put(&b, 21, 2));

	box_init(&b, MOST_WORDS, 0, 0);
	SMLM_CHECK(unit, !smlm_mailbox_offer(&b.mailbox, LARGEST + 1,
	    &place));
}

static void
test_clear(smlm_unit_t *unit)
{
	box_t b;

	box_init(&b, LARGEST_RECORD + 1, 1, 5);
	SMLM_CHECK(unit, put(&b, 40, 1));
	SMLM_CHECK(unit, smlm_mailbox_mark(&b.mailbox, 0));
	SMLM_CHECK(unit, put(&b, 41, 2));
	smlm_mailbox_clear(&b.mailbox);
	SMLM_CHECK(unit, empty(&b));
	SMLM_CHECK(unit, smlm_mailbox_mark(&b.mailbox, 0));
	SMLM_CHECK(unit, put(&b, LARGEST, 3));
	SMLM_CHECK(unit, take_marker(&b, 0));
	SMLM_CHECK(unit, take(&b, LARGEST, 3));
}

/*
 * Arrivals and removals in a fixed random order, against a queue of the
 * lengths and the count of words that the test keeps itself.
 */
static void
test_laps(smlm_unit_t *unit)
{
	enum { STEPS = 200000, QUEUE = 64, SIZE = 29 };
	uint32_t queue[QUEUE], first = 0, count = 0, words = 0;
	uint32_t random = 1, refused = 0;
	box_t b;

	box_init(&b, SIZE + 1, 1, 0);
	for (uint32_t step = 0; step < STEPS; step++) {
		random = random * UINT32_C(1664525) + UINT32_C(1013904223);
		if ((random >> 28) < 9) {
			const uint32_t bytes = (random >> 8) % 60;
			const uint32_t need = FRAMING + (bytes + 3) / 4;
			const bool sent = put(&b, bytes, step);

			SMLM_CHECK_EQ(unit, sent, words + need <= SIZE);
			refused += !sent;
			if (!sent)
				continue;
			queue[(first + count++) % QUEUE] = step << 8 | bytes;
			words += need;
		} else if (count > 0) {
			const uint32_t next = queue[first % QUEUE];

			SMLM_CHECK(unit, take(&b, next & 0xff, next >> 8));
			words -= FRAMING + ((next & 0xff) + 3) / 4;
			first++;
			count--;
		} else
			SMLM_CHECK(unit, empty(&b));
	}
	SMLM_CHECK(unit, refused > STEPS / 100 && first > STEPS / 10);
	SMLM_CHECK(unit, box_intact(&b));
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_every_split),
	SMLM_UNIT_CASE(test_largest_behind_markers),
	SMLM_UNIT_CASE(test_exact_fit),
	SMLM_UNIT_CASE(test_offer_alone),
	SMLM_UNIT_CASE(test_framing),
	SMLM_UNIT_CASE(test_no_ring),
	SMLM_UNIT_CASE(test_refused_calls),
	SMLM_UNIT_CASE(test_clear),
	SMLM_UNIT_CASE(test_laps),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
