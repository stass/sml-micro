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
 * The bytes of a message, which its ring or its registration may overwrite once
 * it is taken.  Where a registration delivers it, token is that one's, missed
 * counts the firings that the message stands for beyond the first, answers says
 * that it answers a reply target, and signals that a device's watch gave it.
 */
typedef struct message_copy message_copy_t;
struct message_copy {
	uint8_t		bytes[SMLM_IMAGE_GREATEST_MESSAGE_LIMIT];
	uint32_t	count;
	bool		fired;
	bool		answers;
	bool		signals;
	uint32_t	token;
	uint32_t	missed;
};

static void
copy_record(const smlm_record_t *record, message_copy_t *out)
{
	out->count = record->bytes;
	for (uint32_t i = 0; i < out->count; i++)
		out->bytes[i] = i < record->first_bytes ? record->first[i] :
		    record->second[i - record->first_bytes];
}

static bool
copy_head(const smlm_mailbox_t *m, message_copy_t *out)
{
	smlm_mailbox_head_t head;

	if (smlm_mailbox_head(m, &head) != SMLM_MAILBOX_MESSAGE)
		return (false);
	copy_record(&head.record, out);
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
	smlm_mailbox_head_t head;
	smlm_firing_t firing;

	if (inbox == NULL || copy_head(&inbox->mailbox, &copy))
		return (copy);
	if (smlm_mailbox_head(&inbox->mailbox, &head) == SMLM_MAILBOX_MARKER &&
	    smlm_registrations_firing(&inbox->registrations, head.slot,
	    &firing)) {
		copy_record(&firing.record, &copy);
		copy.fired = true;
		copy.answers = firing.reply;
		copy.signals = smlm_registrations_watched(&inbox->registrations,
		    head.slot) != SMLM_REGISTRATION_NONE;
		copy.token = firing.token;
		copy.missed = firing.missed;
	}
	return (copy);
}

/*
 * What a receive that was given message did, unless it waits, goes on or
 * faults.
 */
static void
print_receipt(const smlm_peers_t *peers, uint32_t slot,
    const message_copy_t *message, smlm_receipt_t receipt)
{
	switch (receipt) {
	case SMLM_RECEIPT_TAKEN:
		print_actor(peers, slot);
		if (message->answers)
			printf("answer %" PRIu32 " ", message->token);
		else if (message->signals)
			printf("signal %" PRIu32 " ", message->token);
		else if (message->fired)
			printf("tick %" PRIu32 " %" PRIu32 " ", message->token,
			    message->missed);
		else
			fputs("receive ", stdout);
		print_message(message);
		break;
	case SMLM_RECEIPT_TIMED_OUT:
		print_actor(peers, slot);
		puts("gave_up");
		break;
	case SMLM_RECEIPT_REMOVED:
		print_actor(peers, slot);
		puts("removed");
		break;
	case SMLM_RECEIPT_BAD_MESSAGE:
	case SMLM_RECEIPT_WAITING:
	case SMLM_RECEIPT_GOES_ON:
	case SMLM_RECEIPT_BUILD_OPEN:
	case SMLM_RECEIPT_NO_ROOM:
		break;
	}
}

smlm_receipt_t
recorded_receive(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, smlm_receive_space_t space,
    uint32_t descriptor, uint32_t *to)
{
	const message_copy_t copy = waiting_message(peers, slot);
	smlm_receipt_t receipt;

	receipt = smlm_peers_receive(peers, slot, objects, pc, space,
	    descriptor, to);
	print_receipt(peers, slot, &copy, receipt);
	return (receipt);
}

smlm_receipt_t
recorded_receive_by(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor, uint32_t *at)
{
	const message_copy_t copy = waiting_message(peers, slot);
	smlm_receipt_t receipt;

	receipt = smlm_peers_receive_by(peers, slot, objects, pc, descriptor,
	    at);
	print_receipt(peers, slot, &copy, receipt);
	return (receipt);
}

bool
recorded_sleep(const smlm_peers_t *peers, uint32_t slot, uint64_t instant)
{
	const bool over = smlm_peers_sleep(peers, slot, instant);

	if (over && peers != NULL) {
		print_actor(peers, slot);
		puts("slept");
	}
	return (over);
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

/*
 * The number of the app's timer entry of the process's first registration slot:
 * those of its slots stand before that of its wait.
 */
static uint32_t
first_registration_timer(const smlm_process_slot_t *s)
{
	return (smlm_slot_wait_entry(s) - s->inbox->registrations.count);
}

/* When the timer that holds token, which the process has, is due. */
static uint64_t
due_of(const smlm_peers_t *peers, const smlm_process_slot_t *s, uint32_t token)
{
	const smlm_registrations_t *r = &s->inbox->registrations;

	for (uint32_t i = 0; i < r->count; i++)
		if (smlm_registrations_token(r, i) == token)
			return (smlm_timers_due(peers->timers, peers->app,
			    first_registration_timer(s) + i));
	abort();
}

smlm_enrollment_t
recorded_timer(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at)
{
	const smlm_enrollment_t how = smlm_peers_timer(peers, slot, objects, pc,
	    descriptor, message, at);

	if (how == SMLM_ENROLLED) {
		print_actor(peers, slot);
		printf("registered %" PRIu32 " %" PRIu64 "\n", *at,
		    due_of(peers, &peers->slots[slot], *at));
	}
	return (how);
}

smlm_enrollment_t
recorded_watch(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at)
{
	const uint32_t device = *at;
	const smlm_enrollment_t how = smlm_peers_watch(peers, slot, objects, pc,
	    descriptor, message, at);

	if (how == SMLM_ENROLLED) {
		print_actor(peers, slot);
		printf("watched %" PRIu32 " %" PRIu32 "\n", device, *at);
	}
	return (how);
}

bool
recorded_expect(const smlm_peers_t *peers, uint32_t slot, uint32_t *to)
{
	const bool opened = smlm_peers_expect(peers, slot, to);

	if (opened) {
		print_actor(peers, slot);
		printf("expected %" PRIu32 " %" PRIu64 " %" PRIu32 "\n", to[0],
		    to[1] | (uint64_t)to[2] << 32, to[3]);
	}
	return (opened);
}

/*
 * The firing that the registration slot of a target's word holds: the answer,
 * just after the reply that was accepted.
 */
static message_copy_t
answer_of(const smlm_peers_t *peers, uint32_t word)
{
	const smlm_inbox_t *inbox =
	    peers->slots[word / peers->registrations].inbox;
	message_copy_t copy = { .count = 0 };
	smlm_firing_t firing;

	if (!smlm_registrations_firing(&inbox->registrations,
	    word % peers->registrations, &firing))
		abort();
	copy_record(&firing.record, &copy);
	return (copy);
}

smlm_sending_t
recorded_reply(const smlm_peers_t *peers, smlm_objects_t *objects, uint32_t pc,
    uint32_t descriptor, const uint32_t *message, uint32_t *at)
{
	const uint32_t slot = slot_of_word(peers, at);
	const uint32_t word = at[0];
	const uint64_t serial = at[1] | (uint64_t)at[2] << 32;
	const smlm_sending_t sending = smlm_peers_reply(peers, objects, pc,
	    descriptor, message, at);
	message_copy_t copy;

	if (sending != SMLM_SENDING_DONE)
		return (sending);
	print_actor(peers, slot);
	printf("reply %" PRIu32 " %" PRIu64 " ", word, serial);
	switch (*at) {
	case SMLM_ISA_SEND_OUTCOME_SENT:
		copy = answer_of(peers, word);
		print_message(&copy);
		break;
	case SMLM_ISA_SEND_OUTCOME_CLOSED:
		puts("closed");
		break;
	case SMLM_ISA_SEND_OUTCOME_TOO_LARGE:
		puts("too_large");
		break;
	default:
		printf("outcome_%" PRIu32 "\n", *at);
		break;
	}
	return (sending);
}

void
recorded_cancel(const smlm_peers_t *peers, uint32_t slot, uint32_t token)
{
	smlm_peers_cancel(peers, slot, token);
	/* A process that is alone has no registration. */
	if (peers != NULL) {
		print_actor(peers, slot);
		printf("canceled %" PRIu32 "\n", token);
	}
}

void
recorded_serve_timer(const smlm_peers_t *peers, uint32_t slot, uint32_t number)
{
	const smlm_process_slot_t *s = &peers->slots[slot];
	const smlm_registration_t *registration = NULL;
	uint32_t before = 0;

	if (s->process != NULL && number != smlm_slot_wait_entry(s)) {
		registration = &s->inbox->registrations.slots[number -
		    first_registration_timer(s)];
		before = registration->firings;
	}
	smlm_peers_serve_timer(peers, slot, number);
	if (registration != NULL)
		printf("fired %" PRIu32 " %" PRIu32 " %" PRIu32 " %" PRIu32
		    "\n", slot, s->generation, registration->token,
		    registration->firings - before);
}

void
recorded_serve_watch(const smlm_peers_t *peers, const smlm_held_t *held)
{
	const smlm_process_slot_t *s = &peers->slots[held->process];

	if (s->process != NULL)
		printf("signaled %" PRIu32 " %" PRIu32 " %td %" PRIu32 "\n",
		    (uint32_t)held->process, s->generation, held - s->held,
		    smlm_registrations_token(&s->inbox->registrations,
		    held->watch - 1u));
	smlm_peers_serve_watch(peers, held);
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
