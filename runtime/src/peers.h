/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The processes of an app as the steps of one of them reach them: by the
 * address of a process, its slot and the slot's generation, and by the number
 * of a service.
 *
 * An address and a service number are words of a program, so each may be any
 * word: the two lookups answer NULL for one that names no live process, and
 * nothing else turns a word into a process.  A process reaches the slots of
 * its own app alone, since these are all that its peers hold.
 */

#ifndef SMLM_PEERS_H
#define SMLM_PEERS_H

#include <stddef.h>
#include <stdint.h>

#include "interp.h"
#include "mailbox.h"

/*
 * The mailbox of a process whose class has one: its ring, and the number of
 * the message descriptor that every record in the ring follows.
 */
typedef struct smlm_inbox smlm_inbox_t;

struct smlm_inbox {
	smlm_mailbox_t	 mailbox;
	uint32_t	 descriptor;
};

/*
 * What the engine keeps of a process outside its block: the process while it
 * has steps to run, NULL once it has ended, by the call end; its stack, whose
 * words stay as the end left them; its mailbox, in its block, or NULL; and the
 * generation, which counts the ends of the slot's processes, so that no
 * address of an ended one names what the slot holds later.
 */
typedef struct smlm_process_slot smlm_process_slot_t;

struct smlm_process_slot {
	smlm_process_t	*process;
	const uint32_t	*stack;
	smlm_inbox_t	*inbox;
	uint32_t	 generation;
	smlm_call_t	 end;
};

static_assert(SMLM_IMAGE_FIRST_GENERATION == 0,
    "a cleared slot has the generation of its first process");

/*
 * The slots of an app, those without a process included, and the slot of each
 * of its services.
 */
struct smlm_peers {
	smlm_process_slot_t	*slots;
	const uint32_t		*services;
	uint32_t		 slot_count;
	uint32_t		 service_count;
};

/* The slot whose live process has the address, or NULL. */
static inline smlm_process_slot_t *
smlm_peer_at(const smlm_peers_t *peers, uint32_t slot, uint32_t generation)
{
	smlm_process_slot_t *s;

	if (peers == NULL || slot >= peers->slot_count)
		return (NULL);
	s = &peers->slots[slot];
	return (s->process != NULL && s->generation == generation ? s : NULL);
}

/* The slot of the live process of the service, or NULL. */
static inline smlm_process_slot_t *
smlm_peer_of_service(const smlm_peers_t *peers, uint32_t service)
{
	smlm_process_slot_t *s;

	if (peers == NULL || service >= peers->service_count)
		return (NULL);
	s = &peers->slots[peers->services[service]];
	return (s->process != NULL ? s : NULL);
}

/*
 * Ends the process of the slot by the call end, which it keeps: no address
 * names the process from here on, and what its ring still held is gone.
 */
static inline void
smlm_process_slot_end(smlm_process_slot_t *s, smlm_call_t end)
{
	s->process = NULL;
	s->end = end;
#ifndef SMLM_PEERS_SEED_GENERATION_KEPT
	/* Seeded fault: without this, an address reaches the next process. */
	s->generation++;
#endif
	if (s->inbox != NULL)
		smlm_mailbox_clear(&s->inbox->mailbox);
}

#endif /* !SMLM_PEERS_H */
