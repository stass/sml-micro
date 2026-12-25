/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Takes the steps of registrations (src/registrations.h) on the slots and the
 * ring of one process, for registration_replay.rb.  Each line of the standard
 * input is one of
 *
 *	path HEAD STEP=STATE ...
 *	token SLOTS SLOT TOKEN NEXT
 *	word SLOTS WORD SLOT GENERATION
 *	pending HELD MORE MISSED
 *
 * A path starts from an empty ring and two free slots, and each STATE is what
 * its step must leave: RING/SLOT/SLOT, the ring's records, head first, P or M
 * with a digit for the units of a message or the slot of a marker, and each
 * slot's state (0 free, 1 waiting, 2 pending), its firings, the units of its
 * message, the number of the arrival that made it pending and whether it is a
 * reply target.  A STEP is
 *
 *	S<units><n>		a message arrives, as arrival n
 *	R<slot><units>		the slot is registered; slot 1 repeats
 *	F<slot><n>		the slot fires, as arrival n
 *	C<slot>			its registration is canceled
 *	D			the dead marker at the head is removed
 *	T<slot><n><count><units>  the item at the head is delivered: a message
 *				(slot 0) or a registration's; n is its arrival
 *	E			the process ends
 *	B			the slot starts another, whose serials go on
 *	X<slot><serial>		a reply target is opened in the slot
 *	A<slot><serial><units><n>  the target takes a reply, as arrival n
 *	N<slot><serial><units>	a reply is refused
 *	O<serial>		a receive that names the target times out
 *
 * HEAD is the word of the ring where the head of the path's start is.  A count
 * of 3 is where the specification's saturates, so the third firing of a
 * delivery brings the runtime's to its own greatest.
 *
 * The first line that does not end as it says is printed, and ends the program
 * with status 1.
 */

#include <inttypes.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "mailbox.h"
#include "registrations.h"
#include "smlm_image.h"

/* The words of a message's record for each unit it takes. */
#define	UNIT_WORDS	4
#define	SLOTS		2
#define	RING_WORDS	(2 * UNIT_WORDS + SLOTS)
#define	LIMIT		(2 * UNIT_WORDS * 4 - SMLM_IMAGE_RECORD_FRAMING_BYTES)
#define	SATURATED	3
#define	STATE_BYTES	64
#define	SERIALS		3

/* The serial that the runtime has for one of a path: they pass 32 bits. */
#define	SERIAL(q)	(UINT32_MAX - UINT64_C(1) + (q))

typedef struct {
	uint32_t		words[RING_WORDS];
	smlm_mailbox_t		mailbox;
	smlm_registrations_t	set;
	/* The token of each slot's last registration, and of the one before. */
	uint32_t		token[SLOTS];
	uint32_t		stale[SLOTS];
	/* The token of the target of each serial. */
	uint32_t		answered[SERIALS + 1];
} process_t;

static uint32_t
bytes_of(uint32_t units)
{
	return (units * UNIT_WORDS * 4 - SMLM_IMAGE_RECORD_FRAMING_BYTES);
}

static uint32_t
digit(const char *text, unsigned at)
{
	return ((uint32_t)(text[at] - '0'));
}

/* Memory for count slots, which the caller frees. */
static void
allocate(smlm_registrations_t *r, uint32_t count, uint32_t limit)
{
	void *at = malloc((size_t)smlm_registrations_bytes(count, limit));

	if (at == NULL)
		abort();
	smlm_registrations_init(r, at, count, limit);
}

static bool
send(process_t *p, uint32_t units, uint32_t arrival)
{
	uint8_t encoding[SMLM_IMAGE_GREATEST_MESSAGE_LIMIT];
	const uint32_t bytes = bytes_of(units);

	if (bytes > sizeof(encoding))
		abort();
	memset(encoding, (int)(uint8_t)arrival, bytes);
	return (smlm_mailbox_append(&p->mailbox, encoding, bytes, 0,
	    arrival));
}

/* A registration in the lowest free slot, its message full of its number. */
static uint32_t
open_lowest(smlm_registrations_t *r, uint32_t units, uint64_t period)
{
	const uint32_t bytes = units == 0 ? 0 : bytes_of(units);
	uint8_t *to = smlm_registrations_offer(r, bytes);

	if (to == NULL)
		return (SMLM_REGISTRATION_NONE);
	memset(to, (int)units, bytes);
	return (smlm_registrations_open(r, bytes, period));
}

/*
 * Registers slot at, which is free, or opens a reply target in it where serial
 * is not zero.  Where a lower one is free too it is taken meanwhile, since a
 * registration takes the lowest.
 */
static bool
enroll(process_t *p, uint32_t at, uint32_t units, uint64_t serial)
{
	uint32_t below = SMLM_REGISTRATION_NONE, slot;

	if (at > 0 && !p->set.slots[0].open)
		below = open_lowest(&p->set, 0, 0);
	slot = serial != 0 ? smlm_registrations_expect(&p->set, serial) :
	    open_lowest(&p->set, units, at == 0);
	if (slot != at)
		return (false);
	p->stale[at] = p->token[at];
	p->token[at] = p->set.slots[at].token;
	return (p->stale[at] != p->token[at] && (below ==
	    SMLM_REGISTRATION_NONE || smlm_registrations_cancel(&p->set,
	    p->set.slots[below].token) == below));
}

static bool
expect(process_t *p, uint32_t slot, uint32_t serial)
{
	if (!enroll(p, slot, 0, SERIAL(serial)))
		return (false);
	p->answered[serial] = p->token[slot];
	return (true);
}

/* Whether the target of serial in slot takes a reply full of its units. */
static bool
answer(process_t *p, uint32_t slot, uint32_t serial, uint32_t units,
    uint32_t arrival)
{
	uint8_t record[SMLM_IMAGE_GREATEST_MESSAGE_LIMIT];

	memset(record, (int)units, bytes_of(units));
	return (smlm_registrations_answer(&p->set, &p->mailbox, slot,
	    SERIAL(serial), record, bytes_of(units), arrival));
}

static bool
fire(process_t *p, uint32_t slot, uint32_t arrival)
{
	const uint32_t held = p->set.slots[slot].firings;

	return (smlm_registrations_fire(&p->set, &p->mailbox, slot,
	    held == SATURATED - 1 ? SMLM_FIRINGS_MAX - held : 1, arrival));
}

static bool
cancel(process_t *p, uint32_t slot)
{
	/* A stale token first, and the token twice: neither ends anything. */
	return (smlm_registrations_cancel(&p->set, p->stale[slot]) ==
	    SMLM_REGISTRATION_NONE &&
	    smlm_registrations_cancel(&p->set, p->token[slot]) == slot &&
	    smlm_registrations_cancel(&p->set, p->token[slot]) ==
	    SMLM_REGISTRATION_NONE);
}

static bool
drop_dead(process_t *p)
{
	smlm_mailbox_head_t head;
	smlm_firing_t firing;

	if (smlm_mailbox_head(&p->mailbox, &head) != SMLM_MAILBOX_MARKER ||
	    smlm_registrations_firing(&p->set, head.slot, &firing))
		return (false);
	smlm_registrations_take(&p->set, &p->mailbox, head.slot);
	return (true);
}

/* Whether every byte of the record, bytes_of(units) of them, is value. */
static bool
is_filled(const smlm_record_t *record, uint32_t units, uint32_t value)
{
	bool same = record->bytes == bytes_of(units);

	for (uint32_t i = 0; same && i < record->bytes; i++)
		same = *(i < record->first_bytes ? &record->first[i] :
		    &record->second[i - record->first_bytes]) == value;
	return (same);
}

static uint32_t
count_of(uint32_t firings)
{
	return (firings == SMLM_FIRINGS_MAX ? SATURATED : firings);
}

/* The delivery of T<slot><arrival><count><units>. */
static bool
deliver(process_t *p, const char *step)
{
	const uint32_t arrival = digit(step, 2), units = digit(step, 4);
	smlm_mailbox_head_t head;
	smlm_firing_t firing;

	if (step[1] == '0') {
		if (smlm_mailbox_head(&p->mailbox, &head) !=
		    SMLM_MAILBOX_MESSAGE || head.arrival != arrival ||
		    !is_filled(&head.record, units, arrival))
			return (false);
		smlm_mailbox_remove(&p->mailbox);
		return (true);
	}
	if (smlm_mailbox_head(&p->mailbox, &head) != SMLM_MAILBOX_MARKER ||
	    head.slot != digit(step, 1) - 1 ||
	    !smlm_registrations_firing(&p->set, head.slot, &firing) ||
	    p->set.slots[head.slot].arrival != arrival ||
	    firing.token != p->token[head.slot] ||
	    count_of(firing.missed + 1) != digit(step, 3) ||
	    firing.reply != p->set.slots[head.slot].target ||
	    !is_filled(&firing.record, units, units))
		return (false);
	smlm_registrations_take(&p->set, &p->mailbox, head.slot);
	return (true);
}

/* The cleanup, after which nothing names or fires a slot and each is free. */
static bool
finish(process_t *p)
{
	while (!smlm_mailbox_empty(&p->mailbox))
		(void)smlm_mailbox_discard(&p->mailbox, 1);
	for (uint32_t slot = 0; slot < SLOTS; slot++)
		(void)smlm_registrations_clear(&p->set, slot);
	for (uint32_t slot = 0; slot < SLOTS; slot++)
		if (smlm_registrations_cancel(&p->set, p->token[slot]) !=
		    SMLM_REGISTRATION_NONE ||
		    smlm_registrations_fire(&p->set, &p->mailbox, slot, 1, 0))
			return (false);
	return (smlm_registrations_offer(&p->set, 0) != NULL);
}

/* The next incarnation, in the slots that the cleanup left, with no token. */
static bool
restart(process_t *p)
{
	memset(p->token, 0, sizeof(p->token));
	return (true);
}

static bool
take_step(process_t *p, const char *step)
{
	switch (step[0]) {
	case 'S':
		return (send(p, digit(step, 1), digit(step, 2)));
	case 'R':
		return (enroll(p, digit(step, 1) - 1, digit(step, 2), 0));
	case 'F':
		return (fire(p, digit(step, 1) - 1, digit(step, 2)));
	case 'C':
		return (cancel(p, digit(step, 1) - 1));
	case 'D':
		return (drop_dead(p));
	case 'T':
		return (deliver(p, step));
	case 'E':
		return (finish(p));
	case 'B':
		return (restart(p));
	case 'X':
		return (expect(p, digit(step, 1) - 1, digit(step, 2)));
	case 'A':
		return (answer(p, digit(step, 1) - 1, digit(step, 2),
		    digit(step, 3), digit(step, 4)));
	case 'N':
		return (!answer(p, digit(step, 1) - 1, digit(step, 2),
		    digit(step, 3), 0));
	case 'O':
		smlm_registrations_close(&p->set, p->answered[digit(step, 1)]);
		return (true);
	default:
		return (false);
	}
}

/* Writes text at to, before end, and returns where it stops. */
[[gnu::format(printf, 3, 4)]] static char *
add_text(char *to, const char *end, const char *format, ...)
{
	va_list values;
	int length;

	va_start(values, format);
	length = vsnprintf(to, (size_t)(end - to), format, values);
	va_end(values);
	if (length < 0 || length >= end - to)
		abort();
	return (to + length);
}

/* The state of the process as a path writes one, from a copy of its ring. */
static void
write_state(const process_t *p, char *to, const char *end)
{
	smlm_mailbox_t ring = p->mailbox;
	smlm_mailbox_item_t item;
	smlm_mailbox_head_t head;

	while ((item = smlm_mailbox_head(&ring, &head)) != SMLM_MAILBOX_EMPTY) {
		if (item == SMLM_MAILBOX_MARKER)
			to = add_text(to, end, "M%" PRIu32, head.slot + 1);
		else
			to = add_text(to, end, "P%" PRIu32, (head.record.bytes +
			    SMLM_IMAGE_RECORD_FRAMING_BYTES) / 4 / UNIT_WORDS);
		smlm_mailbox_remove(&ring);
	}
	for (uint32_t slot = 0; slot < SLOTS; slot++) {
		const smlm_registration_t *s = &p->set.slots[slot];

		if (p->set.count == 0 || !s->open)
			to = add_text(to, end, "/00000");
		else
			to = add_text(to, end, "/%d%" PRIu32 "%d%d%d",
			    s->firings != 0 ? 2 : 1, count_of(s->firings),
			    (s->bytes + SMLM_IMAGE_RECORD_FRAMING_BYTES) / 4 /
			    UNIT_WORDS, s->firings != 0 ? (int)s->arrival : 0,
			    s->target);
	}
}

static bool
take_path(char *path)
{
	char state[STATE_BYTES], *step = strtok(path, " \n"), *want;
	process_t p = { .token = { 0 } };
	bool good = true;

	smlm_mailbox_init(&p.mailbox, p.words, RING_WORDS, SLOTS);
	p.mailbox.head = digit(step, 0);
	allocate(&p.set, SLOTS, LIMIT);
	while (good && (step = strtok(NULL, " \n")) != NULL) {
		want = strchr(step, '=');
		if (want == NULL)
			abort();
		*want++ = '\0';
		good = take_step(&p, step);
		if (!good) {
			printf("%s is refused\n", step);
			break;
		}
		write_state(&p, state, state + STATE_BYTES);
		good = strcmp(state, want) == 0;
		if (!good)
			printf("%s leaves %s, not %s\n", step, state, want);
	}
	free(p.set.slots);
	return (good);
}

/* A set of count slots, those below open taken; the caller frees it. */
static smlm_registrations_t
taken_below(uint32_t count, uint32_t open)
{
	smlm_registrations_t r;

	allocate(&r, count, 0);
	for (uint32_t i = 0; i < open; i++)
		if (open_lowest(&r, 0, 1) != i)
			abort();
	return (r);
}

/* The slot that issued token last issues next, which alone names it then. */
static bool
take_token(uint32_t slots, uint32_t slot, uint32_t token, uint32_t next)
{
	smlm_registrations_t r = taken_below(slots, slot);
	bool good;

	r.slots[slot].token = token;
	good = open_lowest(&r, 0, 1) == slot && r.slots[slot].token == next &&
	    smlm_registrations_cancel(&r, token) == SMLM_REGISTRATION_NONE &&
	    smlm_registrations_cancel(&r, next) == slot &&
	    smlm_registrations_cancel(&r, next) == SMLM_REGISTRATION_NONE;
	free(r.slots);
	return (good);
}

/*
 * The word names its slot once that has issued it, where the class has the slot
 * and the generation is not zero; it names nothing of a class whose slots are
 * all taken otherwise.
 */
static bool
take_word(uint32_t slots, uint32_t word, uint32_t slot, uint32_t generation)
{
	smlm_registrations_t r = taken_below(slots, slots);
	const bool names = slot < slots && generation != 0;
	bool good;

	if (names)
		r.slots[slot].token = word;
	good = smlm_registrations_cancel(&r, word) ==
	    (names ? slot : SMLM_REGISTRATION_NONE);
	free(r.slots);
	return (good);
}

/* A registration that holds firings and gets more delivers so many missed. */
static bool
take_pending(uint32_t held, uint64_t more, uint32_t missed)
{
	uint32_t words[1];
	smlm_registrations_t r = taken_below(1, 1);
	smlm_firing_t firing;
	smlm_mailbox_t m;
	bool good;

	smlm_mailbox_init(&m, words, 1, 1);
	good = (held == 0 || smlm_registrations_fire(&r, &m, 0, held, 0)) &&
	    smlm_registrations_fire(&r, &m, 0, more, 0) &&
	    smlm_registrations_firing(&r, 0, &firing) &&
	    firing.missed == missed && m.markers == 1;
	free(r.slots);
	return (good);
}

static bool
take_line(char *line)
{
	uint32_t a, b, c, d;
	uint64_t more;

	if (strncmp(line, "path ", 5) == 0)
		return (take_path(line + 5));
	if (sscanf(line, "token %" SCNu32 " %" SCNu32 " %" SCNu32 " %" SCNu32,
	    &a, &b, &c, &d) == 4)
		return (take_token(a, b, c, d));
	if (sscanf(line, "word %" SCNu32 " %" SCNu32 " %" SCNu32 " %" SCNu32,
	    &a, &b, &c, &d) == 4)
		return (take_word(a, b, c, d));
	if (sscanf(line, "pending %" SCNu32 " %" SCNu64 " %" SCNu32, &a, &more,
	    &b) == 3)
		return (take_pending(a, more, b));
	return (false);
}

int
main(void)
{
	static char line[4096], copy[4096];
	unsigned lines = 0;

	while (fgets(line, sizeof(line), stdin) != NULL) {
		memcpy(copy, line, sizeof(copy));
		if (!take_line(line)) {
			printf("not as it says: %s", copy);
			return (1);
		}
		lines++;
	}
	printf("%u lines\n", lines);
	return (0);
}
