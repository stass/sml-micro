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
 * A message enters in two steps.  smlm_mailbox_offer() decides whether it fits
 * and says where its bytes go, changing nothing; smlm_mailbox_publish() makes
 * the record one of the ring, once every byte has been written.  A sender that
 * stops between them has left the ring as it was.  Between the two nothing
 * else may be done to the ring.
 *
 * SMLM_MAILBOX_SEED_PAD, SMLM_MAILBOX_SEED_EXACT_REFUSED and
 * SMLM_MAILBOX_SEED_MARKERS_CHARGED plant a fault that the ring's tests must
 * catch: a message that would reach past the ring's end is refused, one that
 * takes exactly what is left is refused, and markers take room from messages.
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
 * Where the encoding of a message goes: its first first_bytes bytes to first,
 * which may be more than bytes, and what is left of it to second.
 */
typedef struct smlm_mailbox_place smlm_mailbox_place_t;

struct smlm_mailbox_place {
	uint8_t		*first;
	uint8_t		*second;
	uint32_t	 first_bytes;
	uint32_t	 bytes;
};

/*
 * Whether the area has room for a message of bytes bytes, which it never has
 * for more than SMLM_IMAGE_GREATEST_MESSAGE_LIMIT; *place is filled only when
 * it has.
 */
[[nodiscard]] bool	smlm_mailbox_offer(const smlm_mailbox_t *m,
    uint32_t bytes, smlm_mailbox_place_t *place);

/*
 * Appends the message whose bytes were all written to the place that the last
 * offer gave: never one whose encoder reported that it stopped short, since
 * the rest would be what the ring held before.  sender is the number of the
 * app or the endpoint that sent it.
 */
void		smlm_mailbox_publish(smlm_mailbox_t *m,
    const smlm_mailbox_place_t *place, uint16_t sender, uint64_t arrival);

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

/* Removes the record at the head, if there is one. */
void		smlm_mailbox_remove(smlm_mailbox_t *m);

/* Removes every record. */
void		smlm_mailbox_clear(smlm_mailbox_t *m);

#endif /* !SMLM_MAILBOX_H */
