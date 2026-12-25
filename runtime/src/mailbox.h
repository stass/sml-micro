/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The ring of a process's mailbox: a queue of whole records in the words it
 * is handed, of which only the one at the head is read or removed.
 *
 * A record is a message or a marker.  A message is its framing, three words
 * that hold its length, its sender and its arrival time, and its encoding,
 * padded to whole words.  A marker is one word that names a registration
 * slot.  Each takes exactly its size wherever the head stands: one that
 * reaches the ring's end continues at its start, so a message lies in two
 * pieces at most and its position costs no space.
 *
 * One word for the marker of each registration slot is set aside, and the rest
 * is the area of the messages.  Neither kind takes the other's words, so a
 * message that fits an empty area enters whatever markers the ring holds, and
 * a slot without a marker can always append one.
 *
 * A message enters by one call, smlm_mailbox_append(), which is given the
 * finished encoding: it decides whether the message fits, copies it and makes
 * it a record of the ring, so no ring ever holds part of one.
 *
 * SMLM_MAILBOX_SEED_PAD, SMLM_MAILBOX_SEED_EXACT_REFUSED,
 * SMLM_MAILBOX_SEED_MARKERS_CHARGED and SMLM_MAILBOX_SEED_SPLIT_SHORT plant a
 * fault that the ring's tests must catch: a message that would reach past the
 * ring's end is refused, one that takes exactly what is left is refused, markers
 * take room from messages, and a record that continues at the ring's start is
 * one of the ring without its last byte.
 */

#ifndef SMLM_MAILBOX_H
#define SMLM_MAILBOX_H

#include <stdbool.h>
#include <stdint.h>

#include "message_decode.h"

/*
 * head is the first word of the oldest record, below words; the records lie
 * from it on, messages words of messages and markers words of markers.  A
 * mailbox whose fields are all zero has no ring: it is empty and has room for
 * nothing.
 */
typedef struct smlm_mailbox smlm_mailbox_t;

struct smlm_mailbox {
	uint32_t	*ring;
	uint32_t	 words;
	uint32_t	 area;
	uint32_t	 head;
	uint32_t	 messages;
	uint32_t	 markers;
};

/* An empty mailbox in the words at ring, registrations of them set aside. */
void		smlm_mailbox_init(smlm_mailbox_t *m, uint32_t *ring,
    uint32_t words, uint32_t registrations);

/*
 * Appends the message whose encoding is the bytes bytes at record, which are
 * none of the ring's.  sender is the number of the app or the endpoint that
 * sent it.  False, changing nothing, when the area has no room for it, which it
 * never has for more than SMLM_IMAGE_GREATEST_MESSAGE_LIMIT bytes.
 */
[[nodiscard]] bool	smlm_mailbox_append(smlm_mailbox_t *m,
    const uint8_t *record, uint32_t bytes, uint16_t sender, uint64_t arrival);

/*
 * Appends the marker of a registration slot, below 2^31, which has none in the
 * ring: so the words set aside hold it.  False, changing nothing, when they are
 * all taken, which says that some slot has two.
 */
[[nodiscard]] bool	smlm_mailbox_mark(smlm_mailbox_t *m, uint32_t slot);

typedef enum smlm_mailbox_item {
	SMLM_MAILBOX_EMPTY = 1,
	SMLM_MAILBOX_MESSAGE,
	SMLM_MAILBOX_MARKER,
} smlm_mailbox_item_t;

/*
 * The record at the head: the encoding, the sender and the arrival time of a
 * message, or the slot of a marker.  The bytes are the ring's own, good until
 * the record is removed.
 */
typedef struct smlm_mailbox_head smlm_mailbox_head_t;

struct smlm_mailbox_head {
	smlm_record_t	record;
	uint64_t	arrival;
	uint16_t	sender;
	uint32_t	slot;
};

/* Fills what *head has of the item it returns, and nothing else of it. */
smlm_mailbox_item_t	smlm_mailbox_head(const smlm_mailbox_t *m,
    smlm_mailbox_head_t *head);

/*
 * Whether the ring holds a message, and if so the arrival time of the first, the
 * oldest, in *arrival.  It passes the markers ahead of that message and reads
 * nothing behind it.
 */
[[nodiscard]] bool	smlm_mailbox_oldest_message(const smlm_mailbox_t *m,
    uint64_t *arrival);

/* Removes the record at the head, if there is one. */
void		smlm_mailbox_remove(smlm_mailbox_t *m);

/*
 * Removes the records at the head, at most records of them, and returns how many
 * were messages.
 */
uint32_t	smlm_mailbox_discard(smlm_mailbox_t *m, uint32_t records);

/* Whether the ring holds no record. */
static inline bool
smlm_mailbox_empty(const smlm_mailbox_t *m)
{
	return (m->messages == 0 && m->markers == 0);
}

#endif /* !SMLM_MAILBOX_H */
