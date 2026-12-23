/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <inttypes.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "app_record.h"
#include "mailbox.h"
#include "peers.h"
#include "runner_start.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "whole_walk.h"

/*
 * What a send names: the word of a service, noted when the step looks the
 * service up, just before it sends; without one, an address.
 */
static bool		by_service;
static uint32_t		service_named;

/*
 * The bytes of the message at the head of a mailbox, which the ring may
 * overwrite once the record is removed.
 */
typedef struct message_copy message_copy_t;
struct message_copy {
	uint8_t		bytes[SMLM_IMAGE_GREATEST_MESSAGE_LIMIT];
	uint32_t	count;
};

static bool
copy_head(const smlm_mailbox_t *m, message_copy_t *out)
{
	smlm_mailbox_head_t head;

	if (smlm_mailbox_head(m, &head) != SMLM_MAILBOX_MESSAGE)
		return (false);
	out->count = head.record.bytes;
	for (uint32_t i = 0; i < out->count; i++)
		out->bytes[i] = i < head.record.first_bytes ?
		    head.record.first[i] :
		    head.record.second[i - head.record.first_bytes];
	return (true);
}

/* A message of no bytes is a hyphen. */
static void
print_message(const message_copy_t *m)
{
	if (m->count == 0)
		fputs("-", stdout);
	for (uint32_t i = 0; i < m->count; i++)
		printf("%02x", m->bytes[i]);
	fputc('\n', stdout);
}

/*
 * The process whose stack holds the word at: a step hands its peers a slot of
 * its own frame and not which process it runs.  No two stacks share a byte, so
 * it is the last that starts at or before the word.
 */
static uint32_t
slot_of_word(const smlm_peers_t *peers, const uint32_t *at)
{
	uintptr_t start, best = 0;
	uint32_t slot, found = peers->slot_count;

	for (slot = 0; slot < peers->slot_count; slot++) {
		start = (uintptr_t)peers->slots[slot].stack;
		if (peers->slots[slot].process != NULL && start > best &&
		    start <= (uintptr_t)at) {
			best = start;
			found = slot;
		}
	}
	if (found == peers->slot_count)
		abort();
	return (found);
}

static void
print_actor(const smlm_peers_t *peers, uint32_t slot)
{
	printf("%" PRIu32 " %" PRIu32 " ", slot,
	    peers->slots[slot].generation);
}

smlm_process_slot_t *
recorded_peer_of_service(const smlm_peers_t *peers, uint32_t service)
{
	by_service = true;
	service_named = service;
	return (smlm_peer_of_service(peers, service));
}

void
recorded_whereis(const smlm_peers_t *peers, uint32_t service, uint32_t *to)
{
	smlm_peers_whereis(peers, service, to);
	print_actor(peers, slot_of_word(peers, to));
	printf("whereis %" PRIu32, service);
	if (to[0] == 0 && to[1] == 0 && to[2] == 0)
		puts(" none");
	else
		printf(" %" PRIu32 " %" PRIu32 " %" PRIu32 "\n", to[0], to[1],
		    to[2]);
}

smlm_sending_t
recorded_send(const smlm_peers_t *peers, const smlm_process_slot_t *to,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *outcome)
{
	const uint32_t named[] = { outcome[0], outcome[1] };
	const bool service = by_service;
	const uint32_t slot = slot_of_word(peers, outcome);
	smlm_mailbox_t entered = { .ring = NULL };
	uint8_t record[SMLM_IMAGE_GREATEST_MESSAGE_LIMIT];
	uint32_t bytes = 0;
	message_copy_t copy;
	smlm_sending_t sending;

	by_service = false;
	/* Before the send, whose outcome may take a slot of the message. */
	(void)whole_walk(objects, descriptor, message,
	    SMLM_IMAGE_GREATEST_MESSAGE_LIMIT, SMLM_ISA_WALK_UNITS, record,
	    &bytes);
	if (to != NULL && to->inbox != NULL)
		entered = to->inbox->mailbox;
	sending = smlm_peers_send(peers, to, objects, pc, descriptor, message,
	    outcome);
	if (sending != SMLM_SENDING_DONE)
		return (sending);
	print_actor(peers, slot);
	if (service)
		printf("send service %" PRIu32 " ", service_named);
	else
		printf("send process %" PRIu32 " %" PRIu32 " ", named[0],
		    named[1]);
	switch (*outcome) {
	case SMLM_ISA_SEND_OUTCOME_SENT:
		if (entered.ring == NULL) {
			puts("nowhere");
			break;
		}
		/* The ring from its former end on: the new record alone. */
		entered.head = (entered.head + entered.messages +
		    entered.markers) % entered.words;
		entered.messages = to->inbox->mailbox.messages -
		    entered.messages;
		if (entered.messages == 0 || !copy_head(&entered, &copy)) {
			puts("nothing");
			break;
		}
		print_message(&copy);
		break;
	case SMLM_ISA_SEND_OUTCOME_FULL:
		printf("full %" PRIu32 "\n", bytes);
		break;
	case SMLM_ISA_SEND_OUTCOME_CLOSED:
		puts("closed");
		break;
	case SMLM_ISA_SEND_OUTCOME_TOO_LARGE:
		puts("too_large");
		break;
	default:
		printf("outcome_%" PRIu32 "\n", *outcome);
		break;
	}
	return (sending);}

/* The message that a receive of the process in slot would take, if any. */
static message_copy_t
waiting_message(const smlm_peers_t *peers, uint32_t slot)
{
	const smlm_inbox_t *inbox = peers == NULL ? NULL :
	    peers->slots[slot].inbox;
	message_copy_t copy = { .count = 0 };

	if (inbox != NULL)
		(void)copy_head(&inbox->mailbox, &copy);
	return (copy);
}

static void
print_receive(const smlm_peers_t *peers, uint32_t slot,
    const message_copy_t *message)
{
	print_actor(peers, slot);
	fputs("receive ", stdout);
	print_message(message);
}

smlm_receipt_t
recorded_receive(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, smlm_receive_space_t space, uint32_t descriptor,
    uint32_t *to)
{
	const message_copy_t copy = waiting_message(peers, slot);
	smlm_receipt_t receipt;

	receipt = smlm_peers_receive(peers, slot, objects, space, descriptor,
	    to);
	if (receipt == SMLM_RECEIPT_TAKEN)
		print_receive(peers, slot, &copy);
	return (receipt);
}

smlm_receipt_t
recorded_receive_by(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t descriptor, uint32_t *at)
{
	const message_copy_t copy = waiting_message(peers, slot);
	smlm_receipt_t receipt;

	receipt = smlm_peers_receive_by(peers, slot, objects, descriptor, at);
	if (receipt == SMLM_RECEIPT_TAKEN)
		print_receive(peers, slot, &copy);
	else if (receipt == SMLM_RECEIPT_TIMED_OUT) {
		print_actor(peers, slot);
		puts("gave_up");
	}
	return (receipt);
}

uint64_t
recorded_instant(const smlm_peers_t *peers, uint32_t slot, uint64_t us)
{
	const uint64_t instant = smlm_peers_instant(peers, us);

	/* A process that is alone has no clock. */
	if (peers != NULL) {
		print_actor(peers, slot);
		printf("instant %" PRIu64 "\n", instant);
	}
	return (instant);
}

void
recorded_end(uint32_t slot, smlm_process_slot_t *s, smlm_call_t end)
{
	printf("%" PRIu32 " %" PRIu32 " ", slot, s->generation);
	if (end.result == SMLM_ISA_RESULT_RETURNED)
		puts("returned");
	else if (end.result == SMLM_ISA_RESULT_FAULTED)
		printf("faulted %s\n", runner_fault_name(end.fault));
	else
		printf("ended by result %d\n", (int)end.result);
	smlm_process_slot_end(s, end);
}
