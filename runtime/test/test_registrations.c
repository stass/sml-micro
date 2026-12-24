/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The registration slots of a process (src/registrations.h): what one costs,
 * the refusals, the reuse of a slot, firings that merge, the end of a slot that
 * fires once, dead markers, the oldest item, and a long run of every operation,
 * any word for a token among them, against slots kept in a plain table.  In a
 * counting build also the matches that taking and freeing a slot play.
 */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "mailbox.h"
#include "registrations.h"
#include "smlm_image.h"
#include "unit.h"

#define	SLOTS		5
#define	LIMIT		13
#define	ROOM		16
#define	STATE_BYTES	32
#define	NONE		SMLM_REGISTRATION_NONE

typedef struct {
	/* One word more than the slots take, which must keep its pattern. */
	alignas(uint64_t) uint8_t bytes[SLOTS * (STATE_BYTES + ROOM) + 8];
	uint32_t		words[SLOTS];
	smlm_registrations_t	set;
	smlm_mailbox_t		mailbox;
} box_t;

#ifdef SMLM_REGISTRATIONS_COUNTED
uint32_t smlm_registrations_matches;
#endif

static void
box_init(box_t *b)
{
	memset(b, 0xa5, sizeof(*b));
	smlm_registrations_init(&b->set, b->bytes, SLOTS, LIMIT);
	smlm_mailbox_init(&b->mailbox, b->words, SLOTS, SLOTS);
}

static bool
box_intact(const box_t *b)
{
	for (uint32_t i = SLOTS * (STATE_BYTES + ROOM); i < sizeof(b->bytes);
	    i++)
		if (b->bytes[i] != 0xa5)
			return (false);
	return (true);
}

/* A registration of bytes bytes of value; its slot, or NONE. */
static uint32_t
enroll(box_t *b, uint32_t bytes, uint8_t value, uint64_t period)
{
	uint8_t *to = smlm_registrations_offer(&b->set, bytes);

	if (to == NULL)
		return (NONE);
	memset(to, value, bytes);
	return (smlm_registrations_open(&b->set, bytes, period));
}

/* The slot of the marker at the head of the ring, or NONE. */
static uint32_t
head_slot(const box_t *b)
{
	smlm_mailbox_head_t head;

	return (smlm_mailbox_head(&b->mailbox, &head) == SMLM_MAILBOX_MARKER ?
	    head.slot : NONE);
}

/* A slot takes 32 bytes and the message limit in whole words. */
static void
test_bytes_of_a_slot(smlm_unit_t *unit)
{
	SMLM_CHECK(unit, smlm_registrations_bytes(0, 64) == 0);
	SMLM_CHECK(unit, smlm_registrations_bytes(1, 0) == 32);
	SMLM_CHECK(unit, smlm_registrations_bytes(1, 64) == 96);
	SMLM_CHECK(unit, smlm_registrations_bytes(4, 61) == 384);
	SMLM_CHECK(unit, smlm_registrations_bytes(SLOTS, LIMIT) ==
	    SLOTS * (STATE_BYTES + ROOM));
	/* The most that an image can state. */
	SMLM_CHECK(unit, smlm_registrations_bytes(UINT16_MAX,
	    SMLM_IMAGE_GREATEST_MESSAGE_LIMIT) == UINT64_C(65535) *
	    (32 + SMLM_IMAGE_GREATEST_MESSAGE_LIMIT));
}

static void
test_refusals(smlm_unit_t *unit)
{
	smlm_registrations_t none = { 0 };
	box_t b;

	box_init(&b);
	SMLM_CHECK(unit, smlm_registrations_offer(&b.set, ROOM + 1) == NULL);
	SMLM_CHECK(unit, smlm_registrations_offer(&b.set, UINT32_MAX) == NULL);
	for (uint32_t i = 0; i < SLOTS; i++)
		SMLM_CHECK_EQ(unit, enroll(&b, ROOM, 0, 1), i);
	SMLM_CHECK(unit, box_intact(&b));
	SMLM_CHECK(unit, smlm_registrations_offer(&b.set, 0) == NULL);

	/* A word past the slots, whose bits three of the class's take. */
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, 8 + SLOTS), NONE);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, UINT32_MAX),
	    NONE);
	/* Every generation zero. */
	for (uint32_t i = 0; i < 8; i++)
		SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, i), NONE);
	SMLM_CHECK(unit, !smlm_registrations_fire(&b.set, &b.mailbox, SLOTS, 1,
	    0));
	SMLM_CHECK(unit, !smlm_registrations_fire(&b.set, &b.mailbox,
	    UINT32_MAX, 1, 0));

	/* A free slot does not fire. */
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set,
	    b.set.slots[2].token), 2);
	SMLM_CHECK(unit, !smlm_registrations_fire(&b.set, &b.mailbox, 2, 1, 0));
	SMLM_CHECK_EQ(unit, head_slot(&b), NONE);

	SMLM_CHECK(unit, smlm_registrations_offer(&none, 0) == NULL);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&none, 0), NONE);
	SMLM_CHECK(unit, !smlm_registrations_fire(&none, &b.mailbox, 0, 1, 0));
}

/* A token names nothing once its slot has another registration. */
static void
test_reused_slot(smlm_unit_t *unit)
{
	uint32_t token;
	box_t b;

	box_init(&b);
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 1, 1), 0);
	token = b.set.slots[0].token;
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, token), 0);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, token), NONE);
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 2, 1), 0);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, token), NONE);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set,
	    b.set.slots[0].token), 0);
}

/* Firings before a delivery are one, with their count; none is lost. */
static void
test_merged_firings(smlm_unit_t *unit)
{
	smlm_firing_t firing;
	box_t b;

	box_init(&b);
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 1, 1), 0);
	SMLM_CHECK(unit, !smlm_registrations_firing(&b.set, 0, &firing));
	SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0, 1, 7));
	SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0, 1000,
	    9));
	SMLM_CHECK_EQ(unit, b.mailbox.markers, 1);
	SMLM_CHECK(unit, b.set.slots[0].arrival == 7);
	SMLM_CHECK(unit, smlm_registrations_firing(&b.set, 0, &firing));
	SMLM_CHECK_EQ(unit, firing.missed, 1000);
	smlm_registrations_take(&b.set, &b.mailbox, 0);
	/* It repeats, so it is there for the next one. */
	SMLM_CHECK(unit, !smlm_registrations_firing(&b.set, 0, &firing));
	SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0,
	    UINT64_MAX, 11));
	SMLM_CHECK(unit, smlm_registrations_firing(&b.set, 0, &firing));
	SMLM_CHECK_EQ(unit, firing.missed, INT32_MAX);
	SMLM_CHECK(unit, b.set.slots[0].arrival == 11);
}

/* A registration that fires once ends with its delivery, not before. */
static void
test_fires_once(smlm_unit_t *unit)
{
	smlm_firing_t firing;
	uint32_t token;
	box_t b;

	box_init(&b);
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 1, 0), 0);
	token = b.set.slots[0].token;
	SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0, 1, 0));
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 2, 0), 1);
	SMLM_CHECK(unit, smlm_registrations_firing(&b.set, 0, &firing) &&
	    firing.token == token && firing.missed == 0);
	smlm_registrations_take(&b.set, &b.mailbox, 0);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, token), NONE);
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 3, 0), 0);
}

/*
 * A canceled registration's marker stays, delivers nothing and leaves the ring
 * when it is taken; the slot's next registration can have it.
 */
static void
test_dead_marker(smlm_unit_t *unit)
{
	smlm_firing_t firing;
	box_t b;

	box_init(&b);
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 1, 1), 0);
	SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0, 1, 0));
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set,
	    b.set.slots[0].token), 0);
	SMLM_CHECK_EQ(unit, head_slot(&b), 0);
	SMLM_CHECK(unit, !smlm_registrations_firing(&b.set, 0, &firing));

	SMLM_CHECK_EQ(unit, enroll(&b, 8, 2, 0), 0);
	SMLM_CHECK(unit, !smlm_registrations_firing(&b.set, 0, &firing));
	SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0, 1, 5));
	SMLM_CHECK_EQ(unit, b.mailbox.markers, 1);
	SMLM_CHECK(unit, smlm_registrations_firing(&b.set, 0, &firing) &&
	    firing.record.bytes == 8 && firing.record.first[7] == 2);

	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set, firing.token), 0);
	smlm_registrations_take(&b.set, &b.mailbox, 0);
	SMLM_CHECK_EQ(unit, head_slot(&b), NONE);
	/* The room of its marker is there again. */
	SMLM_CHECK_EQ(unit, enroll(&b, 4, 3, 0), 0);
	SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0, 1, 0));
	SMLM_CHECK_EQ(unit, b.mailbox.markers, 1);
}

/*
 * The oldest item, whatever its place in the ring: a firing that takes over a
 * dead marker ahead of a message is younger than that message, a merged firing
 * leaves the age of its first, and a dead marker and a target that still waits
 * are no items.  The ring's records reach its end and go on at its start.
 */
static void
test_oldest_item(smlm_unit_t *unit)
{
	const uint64_t late = UINT64_C(1) << 40;
	const uint8_t record[4] = { 0 };
	/* Two messages of four words and the markers. */
	uint32_t words[8 + SLOTS], dead, target;
	uint64_t at = 1;
	box_t b;

	box_init(&b);
	smlm_mailbox_init(&b.mailbox, words, 8 + SLOTS, SLOTS);
	SMLM_CHECK(unit, !smlm_registrations_oldest_item(&b.set, &b.mailbox,
	    &at) && at == 1);
	for (uint32_t round = 0; round < 8 + SLOTS; round++) {
		dead = enroll(&b, 4, 1, 0);
		SMLM_CHECK_EQ(unit, dead, 0);
		SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox,
		    dead, 1, late));
		SMLM_CHECK(unit, smlm_registrations_oldest_item(&b.set,
		    &b.mailbox, &at) && at == late);
		SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set,
		    smlm_registrations_token(&b.set, dead)), 0);
		SMLM_CHECK(unit, !smlm_registrations_oldest_item(&b.set,
		    &b.mailbox, &at));
		/* A message behind the dead marker, and a younger one. */
		SMLM_CHECK(unit, smlm_mailbox_append(&b.mailbox, record, 4, 0,
		    late + 5) && smlm_mailbox_append(&b.mailbox, record, 4, 0,
		    late + 7));
		SMLM_CHECK(unit, smlm_registrations_oldest_item(&b.set,
		    &b.mailbox, &at) && at == late + 5);
		/* The marker is live again, by a firing after the message. */
		SMLM_CHECK_EQ(unit, enroll(&b, 4, 1, 1), 0);
		SMLM_CHECK(unit, smlm_registrations_fire(&b.set, &b.mailbox, 0,
		    1, late + 6) && smlm_registrations_fire(&b.set, &b.mailbox,
		    0, 1, late + 9));
		target = smlm_registrations_expect(&b.set, 3);
		SMLM_CHECK_EQ(unit, target, 1);
		SMLM_CHECK(unit, smlm_registrations_oldest_item(&b.set,
		    &b.mailbox, &at) && at == late + 5);
		/* Of the two items left the marker's is behind the message's. */
		smlm_registrations_take(&b.set, &b.mailbox, 0);
		smlm_mailbox_remove(&b.mailbox);
		SMLM_CHECK(unit, smlm_registrations_answer(&b.set, &b.mailbox,
		    target, 3, record, 4, late + 1));
		SMLM_CHECK(unit, smlm_registrations_oldest_item(&b.set,
		    &b.mailbox, &at) && at == late + 1);
		smlm_mailbox_remove(&b.mailbox);
		smlm_registrations_take(&b.set, &b.mailbox, target);
		SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&b.set,
		    smlm_registrations_token(&b.set, 0)), 0);
		SMLM_CHECK(unit, !smlm_registrations_oldest_item(&b.set,
		    &b.mailbox, &at));
	}
	SMLM_CHECK(unit, box_intact(&b));
}

/* What the run below expects of a slot. */
typedef struct {
	uint32_t	token;
	uint32_t	firings;
	uint8_t		value;
	bool		open;
	bool		repeats;
	bool		marked;
} plain_t;

static uint32_t
drawn(uint32_t *state)
{
	*state = *state * UINT32_C(1664525) + UINT32_C(1013904223);
	return (*state >> 16);
}

/* A word for a cancellation: a token, one with a bit changed, or any. */
static uint32_t
drawn_word(uint32_t *state, const plain_t *plain)
{
	const uint32_t word = plain[drawn(state) % SLOTS].token;

	switch (drawn(state) % 4) {
	case 0:
		return (word ^ UINT32_C(1) << drawn(state) % 32);
	case 1:
		return (drawn(state) << 16 | drawn(state));
	default:
		return (word);
	}
}

/* One operation of the run each: whether it does what the table says. */
static bool
run_enroll(box_t *b, plain_t *plain, uint32_t *state)
{
	const uint8_t value = (uint8_t)drawn(state);
	const bool repeats = drawn(state) % 2 != 0;
	uint32_t want = 0, slot, token;

	while (want < SLOTS && plain[want].open)
		want++;
	slot = enroll(b, LIMIT, value, repeats);
	if (want == SLOTS)
		return (slot == NONE &&
		    b->set.slots[0].token == plain[0].token);
	if (slot != want)
		return (false);
	token = b->set.slots[slot].token;
	if (token == plain[slot].token)
		return (false);
	plain[slot] = (plain_t){ .token = token, .value = value, .open = true,
	    .repeats = repeats, .marked = plain[slot].marked };
	return (true);
}

static bool
run_cancel(box_t *b, plain_t *plain, uint32_t *state)
{
	const uint32_t word = drawn_word(state, plain);
	const uint32_t slot = smlm_registrations_cancel(&b->set, word);
	uint32_t want = 0;

	while (want < SLOTS && !(plain[want].open && plain[want].token == word))
		want++;
	if (want == SLOTS)
		return (slot == NONE);
	plain[want].open = false;
	plain[want].firings = 0;
	return (slot == want);
}

static bool
run_fire(box_t *b, plain_t *plain, uint32_t *state)
{
	const uint32_t slot = drawn(state) % (SLOTS + 1);
	const bool open = slot < SLOTS && plain[slot].open;

	if (open) {
		plain[slot].firings++;
		plain[slot].marked = true;
	}
	return (smlm_registrations_fire(&b->set, &b->mailbox, slot, 1, 0) ==
	    open);
}

static bool
run_take(box_t *b, plain_t *plain)
{
	const uint32_t slot = head_slot(b);
	smlm_firing_t firing;
	plain_t *p;
	bool good;

	if (slot == NONE)
		return (true);
	p = &plain[slot];
	good = smlm_registrations_firing(&b->set, slot, &firing) ==
	    (p->firings != 0);
	if (good && p->firings != 0)
		good = firing.token == p->token &&
		    firing.missed == p->firings - 1 &&
		    firing.record.bytes == LIMIT &&
		    firing.record.first[0] == p->value &&
		    firing.record.first[LIMIT - 1] == p->value;
	smlm_registrations_take(&b->set, &b->mailbox, slot);
	p->open = p->open && (p->repeats || p->firings == 0);
	p->firings = 0;
	p->marked = false;
	return (good);
}

static bool
run_one(box_t *b, plain_t *plain, uint32_t *state)
{
	switch (drawn(state) % 4) {
	case 0:
		return (run_enroll(b, plain, state));
	case 1:
		return (run_cancel(b, plain, state));
	case 2:
		return (run_fire(b, plain, state));
	default:
		return (run_take(b, plain));
	}
}

static void
test_against_a_table(smlm_unit_t *unit)
{
	plain_t plain[SLOTS] = { 0 };
	uint32_t state = 1, marked;
	box_t b;

	box_init(&b);
	for (uint32_t i = 0; i < SLOTS; i++)
		plain[i].token = i;
	for (uint32_t step = 0; step < 20000; step++) {
		SMLM_CHECK(unit, run_one(&b, plain, &state));
		marked = 0;
		for (uint32_t i = 0; i < SLOTS; i++)
			marked += plain[i].marked;
		SMLM_CHECK_EQ(unit, b.mailbox.markers, marked);
	}
	SMLM_CHECK(unit, box_intact(&b));
}

#ifdef SMLM_REGISTRATIONS_COUNTED
/*
 * Taking a slot of the largest class and freeing it play sixteen matches at
 * most each; a firing, a merge, a delivery that leaves the registration, and a
 * word that names none play none.
 */
static void
test_matches(smlm_unit_t *unit)
{
	static alignas(uint64_t) uint8_t bytes[UINT16_MAX * STATE_BYTES];
	smlm_registrations_t r;
	smlm_mailbox_t m;
	uint32_t word;

	smlm_registrations_init(&r, bytes, UINT16_MAX, 0);
	smlm_mailbox_init(&m, &word, 1, 1);
	for (uint32_t i = 0; i < UINT16_MAX; i++) {
		smlm_registrations_matches = 0;
		SMLM_CHECK(unit, smlm_registrations_offer(&r, 0) != NULL);
		SMLM_CHECK_EQ(unit, smlm_registrations_open(&r, 0, 1), i);
		SMLM_CHECK(unit, smlm_registrations_matches <= 16);
	}
	smlm_registrations_matches = 0;
	SMLM_CHECK(unit, smlm_registrations_offer(&r, 0) == NULL);
	SMLM_CHECK(unit, smlm_registrations_fire(&r, &m, 40000, 1, 0));
	SMLM_CHECK(unit, smlm_registrations_fire(&r, &m, 40000, 1000, 0));
	smlm_registrations_take(&r, &m, 40000);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&r, 40000), NONE);
	SMLM_CHECK_EQ(unit, smlm_registrations_matches, 0);
	SMLM_CHECK_EQ(unit, smlm_registrations_cancel(&r, r.slots[40000].token),
	    40000);
	SMLM_CHECK(unit, smlm_registrations_matches <= 16);
}
#endif

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_bytes_of_a_slot),
	SMLM_UNIT_CASE(test_refusals),
	SMLM_UNIT_CASE(test_reused_slot),
	SMLM_UNIT_CASE(test_merged_firings),
	SMLM_UNIT_CASE(test_fires_once),
	SMLM_UNIT_CASE(test_dead_marker),
	SMLM_UNIT_CASE(test_oldest_item),
	SMLM_UNIT_CASE(test_against_a_table),
#ifdef SMLM_REGISTRATIONS_COUNTED
	SMLM_UNIT_CASE(test_matches),
#endif
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
