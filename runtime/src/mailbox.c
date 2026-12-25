/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The ring of a process's mailbox: mailbox.h.
 */

#include <stdbool.h>
#include <stdint.h>

#include "mailbox.h"
#include "smlm_image.h"

/*
 * The first word of a record.  A marker's has MARKER_BIT and its slot; a
 * message's has its length above its sender.
 */
#define	MARKER_BIT	(UINT32_C(1) << 31)
#define	LENGTH_SHIFT	16

/* The words after a message's first: its arrival time, low word first. */
#define	ARRIVAL_AT	1
#define	FRAMING_WORDS							\
    (SMLM_IMAGE_RECORD_FRAMING_BYTES / SMLM_IMAGE_WORD_BYTES)

static_assert(FRAMING_WORDS == ARRIVAL_AT + 2 &&
    SMLM_IMAGE_RECORD_FRAMING_BYTES % SMLM_IMAGE_WORD_BYTES == 0,
    "the framing is the first word and an arrival time");
static_assert(SMLM_IMAGE_GREATEST_MESSAGE_LIMIT <
    (MARKER_BIT >> LENGTH_SHIFT), "every length leaves the marker's bit clear");

static uint32_t	message_words(uint32_t bytes);
static uint32_t	word_at(const smlm_mailbox_t *m, uint32_t offset);
static uint32_t	used(const smlm_mailbox_t *m);

void
smlm_mailbox_init(smlm_mailbox_t *m, uint32_t *ring, uint32_t words,
    uint32_t registrations)
{
	*m = (smlm_mailbox_t){
	    .ring = ring,
	    .words = words,
	    .area = registrations < words ? words - registrations : 0,
	};
}

bool
smlm_mailbox_append(smlm_mailbox_t *m, const uint8_t *record, uint32_t bytes,
    uint16_t sender, uint64_t arrival)
{
	const uint32_t need = message_words(bytes), tail = used(m);
	uint32_t room = m->area - m->messages, at, first;

#ifdef SMLM_MAILBOX_SEED_MARKERS_CHARGED
	room = room > m->markers ? room - m->markers : 0;
#endif
#ifdef SMLM_MAILBOX_SEED_EXACT_REFUSED
	room = room > 0 ? room - 1 : 0;
#endif
	if (bytes > SMLM_IMAGE_GREATEST_MESSAGE_LIMIT || need > room)
		return (false);
#ifdef SMLM_MAILBOX_SEED_PAD
	if (word_at(m, tail) + need > m->words)
		return (false);
#endif
	at = word_at(m, tail + FRAMING_WORDS);
	first = (m->words - at) * SMLM_IMAGE_WORD_BYTES;
	if (bytes <= first) {
		__builtin_memcpy(&m->ring[at], record, bytes);
	} else {
		__builtin_memcpy(&m->ring[at], record, first);
#ifndef SMLM_MAILBOX_SEED_SPLIT_SHORT
		__builtin_memcpy(m->ring, record + first, bytes - first);
#else
		__builtin_memcpy(m->ring, record + first, bytes - first - 1);
#endif
	}
	m->ring[word_at(m, tail)] = bytes << LENGTH_SHIFT | sender;
	m->ring[word_at(m, tail + ARRIVAL_AT)] = (uint32_t)arrival;
	m->ring[word_at(m, tail + ARRIVAL_AT + 1)] = (uint32_t)(arrival >> 32);
	m->messages += need;
	return (true);
}

bool
smlm_mailbox_mark(smlm_mailbox_t *m, uint32_t slot)
{
	if (m->markers == m->words - m->area)
		return (false);
	m->ring[word_at(m, used(m))] = MARKER_BIT | slot;
	m->markers++;
	return (true);
}

/* The arrival time of the message whose record starts offset words on. */
static uint64_t
arrival_at(const smlm_mailbox_t *m, uint32_t offset)
{
	return (m->ring[word_at(m, offset + ARRIVAL_AT)] |
	    (uint64_t)m->ring[word_at(m, offset + ARRIVAL_AT + 1)] << 32);
}

smlm_mailbox_item_t
smlm_mailbox_head(const smlm_mailbox_t *m, smlm_mailbox_head_t *head)
{
	uint32_t first, at;

	if (used(m) == 0)
		return (SMLM_MAILBOX_EMPTY);
	first = m->ring[m->head];
	if ((first & MARKER_BIT) != 0) {
		head->slot = first & ~MARKER_BIT;
		return (SMLM_MAILBOX_MARKER);
	}
	at = word_at(m, FRAMING_WORDS);
	head->record = (smlm_record_t){
	    .first = (const uint8_t *)&m->ring[at],
	    .second = (const uint8_t *)m->ring,
	    .first_bytes = (m->words - at) * SMLM_IMAGE_WORD_BYTES,
	    .bytes = first >> LENGTH_SHIFT,
	};
	head->arrival = arrival_at(m, 0);
	head->sender = (uint16_t)first;
	return (SMLM_MAILBOX_MESSAGE);
}

bool
smlm_mailbox_oldest_message(const smlm_mailbox_t *m, uint64_t *arrival)
{
	uint32_t offset = 0;

	if (m->messages == 0)
		return (false);
	/* A message stands behind the markers, each of which is one word. */
	while ((m->ring[word_at(m, offset)] & MARKER_BIT) != 0)
		offset++;
	*arrival = arrival_at(m, offset);
	return (true);
}

void
smlm_mailbox_remove(smlm_mailbox_t *m)
{
	uint32_t first;

	if (used(m) == 0)
		return;
	first = m->ring[m->head];
	if ((first & MARKER_BIT) != 0) {
		m->head = word_at(m, 1);
		m->markers--;
	} else {
		const uint32_t words = message_words(first >> LENGTH_SHIFT);

		m->head = word_at(m, words);
		m->messages -= words;
	}
}

uint32_t
smlm_mailbox_discard(smlm_mailbox_t *m, uint32_t records)
{
	uint32_t messages = 0, before;

	for (; records > 0 && !smlm_mailbox_empty(m); records--) {
		before = m->messages;
		smlm_mailbox_remove(m);
		messages += m->messages != before;
	}
	return (messages);
}

/* The words of the record of a message of bytes bytes. */
static uint32_t
message_words(uint32_t bytes)
{
	return (FRAMING_WORDS + bytes / SMLM_IMAGE_WORD_BYTES +
	    (bytes % SMLM_IMAGE_WORD_BYTES != 0));
}

/*
 * The word of the ring that lies offset words past the head, offset at most
 * words.  The two are at most 2^30 each, the words of a ring being those of at
 * most 2^32 bytes.
 */
static uint32_t
word_at(const smlm_mailbox_t *m, uint32_t offset)
{
	const uint32_t at = m->head + offset;

	return (at < m->words ? at : at - m->words);
}

/* The words that the records take, and so the offset of the next one. */
static uint32_t
used(const smlm_mailbox_t *m)
{
	return (m->messages + m->markers);
}
