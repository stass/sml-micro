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
 *
 * A message goes from the slots of its sender into the ring of its receiver
 * and from there into the slots and the object memory of the receiver, each in
 * one step and whole or not at all, so neither process ever holds a word that
 * names a place of the other.  Every record in a ring was written by a send
 * that named the mailbox's own descriptor, the one a receive must name too.
 *
 * SMLM_PEERS_SEED_GENERATION_KEPT, SMLM_PEERS_SEED_ANY_GENERATION,
 * SMLM_PEERS_SEED_ANY_DESCRIPTOR, SMLM_PEERS_SEED_NO_WAKE,
 * SMLM_PEERS_SEED_PUBLISHED_EARLY, SMLM_PEERS_SEED_OUTCOMES_EXCHANGED,
 * SMLM_PEERS_SEED_ORIGIN_OVER_MESSAGE, SMLM_PEERS_SEED_ORIGIN_PARTS_EXCHANGED,
 * SMLM_PEERS_SEED_NO_SENDER, SMLM_PEERS_SEED_TAKEN_STAYS_ARMED,
 * SMLM_PEERS_SEED_ARMED_WHEN_PAST, SMLM_PEERS_SEED_OUTCOME_UNWRITTEN,
 * SMLM_PEERS_SEED_REGISTRATIONS_STAY, SMLM_PEERS_SEED_TIMERS_STAY,
 * SMLM_PEERS_SEED_RING_STAYS, SMLM_PEERS_SEED_HEAP_STAYS,
 * SMLM_PEERS_SEED_DISCARDS_UNCOUNTED, SMLM_PEERS_SEED_ENDED_ANSWERED,
 * SMLM_PEERS_SEED_RING_AT_ONCE, SMLM_PEERS_SEED_CANCELED_STAYS_ARMED,
 * SMLM_PEERS_SEED_FIRING_WAKES_NOBODY, SMLM_PEERS_SEED_ENDED_REPEATS,
 * SMLM_PEERS_SEED_DEAD_WAITS, SMLM_PEERS_SEED_ANY_DEVICE,
 * SMLM_PEERS_SEED_TIMEOUT_LEAVES_TARGET, SMLM_PEERS_SEED_REPLY_WAKES_NOBODY,
 * SMLM_PEERS_SEED_SERIAL_WRAPS, SMLM_PEERS_SEED_HALTED_REACHED,
 * SMLM_PEERS_SEED_CLOSED_FIRST, SMLM_PEERS_SEED_STACK_STAYS,
 * SMLM_PEERS_SEED_DEADLINE_LAST,
 * SMLM_PEERS_SEED_RESTART_IN_WAIT,
 * SMLM_PEERS_SEED_WAIT_STAYS and SMLM_PEERS_SEED_SERIAL_AFRESH plant a fault
 * that the tests must catch.
 */

#ifndef SMLM_PEERS_H
#define SMLM_PEERS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "bound.h"
#include "interp.h"
#include "mailbox.h"
#include "object.h"
#include "registrations.h"
#include "restarts.h"
#include "scheduler.h"
#include "timers.h"
#include "watches.h"

/*
 * The mailbox of a process whose class has one: its ring, its registration
 * slots, whose markers the ring holds, and the number of the message descriptor
 * that every record in the ring and every message in a slot follows.
 */
typedef struct smlm_inbox smlm_inbox_t;

struct smlm_inbox {
	smlm_mailbox_t		 mailbox;
	smlm_registrations_t	 registrations;
	uint32_t		 descriptor;
};

/*
 * What the engine keeps of a process outside its block: the process while it
 * has steps to run, NULL once it has ended, by the call end; home, where every
 * process of the slot has its record; its stack, whose
 * words stay as the end left them; its mailbox, in its block, or NULL; and the
 * generation, which counts the ends of the slot's processes, so that no
 * address of an ended one names what the slot holds later.  serial is the last
 * that a reply target of the slot was given, by whichever of its processes, and
 * nothing sets it back: so no two targets of a slot share one, and once the
 * serials are spent the slot opens no further target.  timers_end is one
 * past the number of its last timer entry in the app: those of its registrations
 * come first, then that of the wait that its process is in, a receive's deadline
 * or a sleep (smlm_slot_wait_entry), and then, in a slot with restarts, NULL for
 * a class that never does, that of the wait before a restart, which is armed only
 * while the slot is empty and waits (smlm_slot_restart_entry).
 * objects is the object memory in its block, or NULL before its first process.
 * cleanup is the units that the cleanup of its last process still owes, 0 once
 * the slot is empty, and discarded what that cleanup has counted, saturating:
 * the messages, firings and answers that the process never took.  While units
 * are owed, nothing but they changes the mailbox, the registrations or the
 * object memory.
 * starting is what a live process owes before its first instruction, 0 once it
 * has run one: SMLM_STARTING_CLEARED, and above that the units that clear its
 * stack.
 * held is the devices of whichever process the slot has, the first of their rows
 * in the engine's record, or NULL.  class_index is the class of a slot whose
 * process the load started, and end_pc the place of the instruction by which the
 * last process ended, in the frame that starts at the word end_base of the stack.
 */
typedef struct smlm_process_slot smlm_process_slot_t;

struct smlm_process_slot {
	smlm_process_t	*process;
	smlm_process_t	*home;
	smlm_restarts_t	*restarts;
	const uint32_t	*stack;
	smlm_inbox_t	*inbox;
	smlm_objects_t	*objects;
	const smlm_held_t	*held;
	uint64_t	 serial;
	uint32_t	 generation;
	uint32_t	 timers_end;
	uint32_t	 class_index;
	uint32_t	 end_pc;
	uint32_t	 cleanup;
	uint32_t	 starting;
	uint32_t	 discarded;
	uint32_t	 end_base;
	smlm_call_t	 end;
};

/* The serials of a slot are those from 1 to this. */
#define	SMLM_LAST_SERIAL	UINT64_MAX

/* No process has this generation: a slot that has come to it is retired. */
#define	SMLM_LAST_GENERATION	UINT32_MAX

/*
 * What a slot owes of a cleanup, from the last unit down: one for the object
 * memory, and before it, where there is a mailbox, one or more for its ring, and
 * before them one for each registration slot, the last slot first.
 */
#define	SMLM_CLEANUP_MEMORY	1u
#define	SMLM_CLEANUP_RING	2u

/* The stack of a live process that has run nothing is clear. */
#define	SMLM_STARTING_CLEARED	1u

/* The number of the timer entry of the wait that the process in s is in. */
static inline uint32_t
smlm_slot_wait_entry(const smlm_process_slot_t *s)
{
#ifndef SMLM_PEERS_SEED_DEADLINE_LAST
	return (s->timers_end - 1 - (s->restarts != NULL));
#else
	/* Seeded fault: a process's wait is armed where the restart's is. */
	return (s->timers_end - 1);
#endif
}

/* The number of the timer entry of the wait before a restart of s, which has one. */
static inline uint32_t
smlm_slot_restart_entry(const smlm_process_slot_t *s)
{
	return (s->timers_end - 1);
}

static_assert(SMLM_IMAGE_FIRST_GENERATION == 0,
    "a cleared slot has the generation of its first process");

/*
 * The slots of an app, those without a process included, and the slot of each
 * of its services; registrations, the most registration slots of a class of
 * the app, at least one; and what the engine sets once the app is loaded: the
 * app's number, the scheduler that wakes a receiver, the engine's clock, its
 * ticks a second, its due times, whose source is the scheduler's source
 * timer_source, and the watches of the engine's devices.  halted says that the
 * app has halted, for good: no process of it runs from then on and nothing
 * reaches one, though the engine ends them one after another.
 */
struct smlm_peers {
	alignas(smlm_process_slot_t)
	smlm_process_slot_t	*slots;
	const uint32_t		*services;
	uint32_t		 slot_count;
	uint32_t		 service_count;
	uint32_t		 registrations;
	uint32_t		 app;
	smlm_sched_t		*sched;
	const uint64_t		*clock;
	uint32_t		 tick_hz;
	smlm_timers_t		*timers;
	uint32_t		 timer_source;
	smlm_watches_t		*watches;
	bool			 halted;
};

/*
 * The slot, one of the app's, if it has a live process and the app has not
 * halted, else NULL.  Every path into a process makes this one test: a send, a
 * reply, a due time and the engine that runs it.  Within a run the mandatory
 * queue ends every process of a halted app before any of these comes to it; the
 * test is what holds between the halt and that end, and for whatever calls from
 * outside a run.
 */
static inline smlm_process_slot_t *
smlm_peer_live(const smlm_peers_t *peers, uint32_t slot)
{
	smlm_process_slot_t *s = &peers->slots[slot];

#ifndef SMLM_PEERS_SEED_HALTED_REACHED
	return (s->process != NULL && !peers->halted ? s : NULL);
#else
	/* Seeded fault: a process is reached until its halted app ends it. */
	return (s->process != NULL ? s : NULL);
#endif
}

/* The slot whose live process has the address, or NULL. */
static inline smlm_process_slot_t *
smlm_peer_at(const smlm_peers_t *peers, uint32_t slot, uint32_t generation)
{
	smlm_process_slot_t *s;

	if (peers == NULL || slot >= peers->slot_count)
		return (NULL);
	s = smlm_peer_live(peers, slot);
#ifndef SMLM_PEERS_SEED_ANY_GENERATION
	return (s != NULL && s->generation == generation ? s : NULL);
#else
	/* Seeded fault: an address reaches whatever process the slot has. */
	(void)generation;
	return (s);
#endif
}

/*
 * The device that word names to the process in slot slot, or NULL for a word
 * past its devices and for a process that is alone, whose peers are NULL.
 */
static inline const smlm_held_t *
smlm_peer_device(const smlm_peers_t *peers, uint32_t slot, uint32_t word)
{
	const smlm_held_t *held;

	if (peers == NULL)
		return (NULL);
	held = peers->slots[slot].held;
#ifdef SMLM_PEERS_SEED_ANY_DEVICE
	/* Seeded fault: a word past the devices names one of them. */
	if (held != NULL)
		word %= held->devices;
#endif
	if (held == NULL || word >= held->devices)
		return (NULL);
	return (&held[word]);
}

/* The slot of the live process of the service, or NULL. */
static inline smlm_process_slot_t *
smlm_peer_of_service(const smlm_peers_t *peers, uint32_t service)
{
	if (peers == NULL || service >= peers->service_count)
		return (NULL);
	return (smlm_peer_live(peers, peers->services[service]));
}

/* Whether no process can begin in the slot: its generations or serials are spent. */
static inline bool
smlm_process_slot_retired(const smlm_process_slot_t *s)
{
	return (s->generation == SMLM_LAST_GENERATION ||
	    s->serial == SMLM_LAST_SERIAL);
}

/*
 * Whether a process may begin in the slot: it has none, the cleanup of its last
 * one is done, and it is not retired.
 */
static inline bool
smlm_process_slot_can_begin(const smlm_process_slot_t *s)
{
	return (s->process == NULL && s->cleanup == 0 &&
	    !smlm_process_slot_retired(s));
}

/*
 * Ends the process of the slot by the call end, which it keeps, in constant
 * work: no address names the process from here on, and nothing that others send,
 * answer or fire reaches it.  What it held stays until its cleanup, which the
 * slot owes from now on (smlm_peers_clean).
 */
static inline void
smlm_process_slot_end(smlm_process_slot_t *s, smlm_call_t end)
{
	s->end_pc = smlm_process_pc(s->process).raw;
	s->end_base = smlm_process_base(s->process).raw;
	s->process = NULL;
	s->end = end;
#ifndef SMLM_PEERS_SEED_GENERATION_KEPT
	/* Seeded fault: without this, an address reaches the next process. */
	s->generation++;
#endif
	s->starting = 0;
	s->discarded = 0;
	s->cleanup = s->inbox == NULL ? SMLM_CLEANUP_MEMORY :
	    SMLM_CLEANUP_RING + s->inbox->registrations.count;
}

/*
 * A unit of the cleanup that slot slot owes, in the memory of an app of code:
 * it clears one registration slot and takes its due time out, or removes at most
 * SMLM_SCHED_CLEANUP_RECORDS records of the ring, or resets the object memory.
 * The last one arms the wait of a slot whose restart is decided, in an app that
 * has not halted, and drops the restart in one that has.  Returns whether the
 * slot owes more; without, a process can begin in it with nothing of an earlier
 * one: its generation, its serial and the tokens of its
 * registration slots go on, and its stack is as the end left it.
 */
[[nodiscard]] bool	smlm_peers_clean(const smlm_peers_t *peers,
    uint32_t slot, const smlm_code_t *code);

/*
 * Begins the next process in slot slot, in which one may
 * (smlm_process_slot_can_begin), and wakes it, in constant work: everything that
 * finds a process finds this one from here on, and its first units are those of
 * smlm_peers_clear().  It takes over the cleanup's object memory, ring and
 * registration slots as they are.
 */
void	smlm_peers_begin(const smlm_peers_t *peers, uint32_t slot);

/*
 * A unit of the start of the live process in s, whose stack is not clear: clears
 * SMLM_SCHED_CLEARING_WORDS words of it, or what is left.  Returns whether more
 * are to be cleared; without, the process can run.
 */
[[nodiscard]] bool	smlm_peers_clear(smlm_process_slot_t *s);

/*
 * Drops the restart that slot slot, without a process and of an app that has
 * halted, waits for, and takes its due time out.  Changes nothing in a slot that
 * waits for none.
 */
void	smlm_peers_cancel_restart(const smlm_peers_t *peers, uint32_t slot);

/*
 * Writes to the two words at to the address of the process in slot slot, zeros
 * for one that is alone.
 */
void	smlm_peers_self(const smlm_peers_t *peers, uint32_t slot,
    uint32_t *to);

/*
 * Writes to the three words at to 1 and the address of the live process of the
 * service, or zeros.
 */
void	smlm_peers_whereis(const smlm_peers_t *peers,
    uint32_t service, uint32_t *to);

/* What a step of a send came to. */
typedef enum smlm_sending {
	/* The send has its outcome. */
	SMLM_SENDING_DONE = 1,
	/* The walk of the message is pending: the instruction runs again. */
	SMLM_SENDING_GOES_ON,
	/* The sender's fault. */
	SMLM_SENDING_BAD_MESSAGE,
} smlm_sending_t;

/*
 * A step of the send of the message in the slots at message to the process of
 * slot to, or to none where it is NULL, by the instruction at pc of the process
 * whose object memory is objects, NULL only for one that is alone and so finds
 * no receiver.  Its first step begins the walk of the message, and each later
 * one, for which the caller finds the receiver anew, goes on with it; the slots
 * and the objects of the message are as they were. The first of these decides:
 * to is NULL (closed); the process has no mailbox of the descriptor, or the
 * value fails a check of the walk, a bad message; the encoding passes the
 * message limit (too large); the units of the step do not pay for the rest of
 * the walk and the commit, and the send goes on; the ring has no room (full);
 * sent, which wakes the receiver.
 *
 * Done, the smlm_isa_send_outcome_t is in *outcome, which may be a slot of the
 * message; else nothing is written there.  Until a step has answered sent,
 * nothing of the receiver has changed.
 */
[[nodiscard]] smlm_sending_t	smlm_peers_send(const smlm_peers_t *peers,
    const smlm_process_slot_t *to, smlm_objects_t *objects, uint32_t pc,
    uint32_t descriptor, const uint32_t *message, uint32_t *outcome);

/*
 * Whether a receive of the process in slot slot that names the descriptor would
 * find a message at the head of its ring, or the marker of a registration that
 * has one to deliver.  False for a process that is alone, whose peers are NULL.
 */
bool		smlm_peers_pending(const smlm_peers_t *peers, uint32_t slot,
    uint32_t descriptor);

/* Where a receive puts the objects of a message. */
typedef enum smlm_receive_space {
	SMLM_RECEIVE_HEAP = 1,
	SMLM_RECEIVE_REGION,
	/* A receive into a region while none is open. */
	SMLM_RECEIVE_NO_REGION,
} smlm_receive_space_t;

/* What a step of a receive made of the ring, in the order of the tests. */
typedef enum smlm_receipt {
	/* The mailbox is not of the descriptor, or there is none. */
	SMLM_RECEIPT_BAD_MESSAGE = 1,
	/* The ring is empty. */
	SMLM_RECEIPT_WAITING,
	/* A canceled marker stood at the head and is gone; nothing else is done. */
	SMLM_RECEIPT_REMOVED,
	/* A build is open where the objects of a message would go. */
	SMLM_RECEIPT_BUILD_OPEN,
	/* The words of the largest message are not free, or no region is open. */
	SMLM_RECEIPT_NO_ROOM,
	/* The decode of the message is pending: the instruction runs again. */
	SMLM_RECEIPT_GOES_ON,
	/* The message and its origin are in the slots, and its record is gone. */
	SMLM_RECEIPT_TAKEN,
	/* The ring is empty and the deadline has come: the slots are zero. */
	SMLM_RECEIPT_TIMED_OUT,
} smlm_receipt_t;

/*
 * A step of the receive by the instruction at pc of the process in slot slot,
 * whose object memory is objects: it takes the message at the head of the ring
 * into the slots at to, and after it the words of its origin.  A canceled
 * marker at the head it removes, no more than one, for the receive to run
 * again.  A long message takes several steps, whose first makes every test and
 * whose last alone gives it its objects and its origin, with the firings that
 * a registration has counted by then, and takes the record out of the ring;
 * until then the record stays at the head, and the slots hold part of the
 * message, which nothing may read (GOES_ON).  Whatever else a step answers, it
 * has written no slot and left the record in the ring, but for a record that no
 * send wrote, which is BAD_MESSAGE after some slots are written and must end
 * the process.
 */
[[nodiscard]] smlm_receipt_t	smlm_peers_receive(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc,
    smlm_receive_space_t space, uint32_t descriptor, uint32_t *to);

/*
 * smlm_peers_receive() into the heap with a deadline, the instant in the two
 * words at at, and after them any word, which may be the token of a reply
 * target.  It writes 1 to *at and the message with its origin after it (TAKEN).
 * Only an empty ring makes it look at the deadline: at or after it, it closes
 * the target and writes zero to all of those words (TIMED_OUT); before it, it
 * writes nothing and arms the deadline (WAITING).  The step that finds a
 * record, though the message takes more of them, or times out takes the deadline
 * out.
 */
[[nodiscard]] smlm_receipt_t	smlm_peers_receive_by(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    uint32_t *at);

/*
 * What a step of the registration of a timer or a watch did; its tests come in
 * this order.
 */
typedef enum smlm_enrollment {
	/* The process has no device of the word: of a watch alone. */
	SMLM_ENROLLING_NO_DEVICE,
	/* The mailbox is not of the descriptor, or a check of the walk failed. */
	SMLM_ENROLLING_BAD_MESSAGE = 1,
	/* The walk of the message has steps left, and its place is kept. */
	SMLM_ENROLLING_GOES_ON,
	/* The message is above the app's limit, or every slot is taken. */
	SMLM_ENROLLING_QUOTA,
	SMLM_ENROLLED,
} smlm_enrollment_t;

/*
 * A step of the registration by the instruction at pc of a timer of the process
 * in slot slot: the message in the slots at message is delivered to the process
 * itself once a duration has passed, the microseconds in the two words at at,
 * and again after each further one where the word after them is not zero.  The
 * duration is at least a tick, and starts at the engine's clock value at the
 * last step.  The message is walked over as many steps as a send's, and the
 * last one alone takes a slot, arms the due time and writes the token to *at,
 * which may be a slot of the message.  Whatever else a step answers, it has
 * changed nothing but the place of the walk.
 */
[[nodiscard]] smlm_enrollment_t	smlm_peers_timer(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at);

/*
 * A step of the instruction at pc that sets the watch of a device of the
 * process in slot slot, whose word is at at: the message in the slots at
 * message is delivered to the process itself once now, and again whenever an
 * observation finds that the device has signaled, deliveries that nobody has
 * taken being one.  The walk is a timer's.  The last step alone changes
 * anything else: it ends the watch that the device had, whose slot the new one
 * takes, or else takes a free slot, and writes the token to *at.
 */
[[nodiscard]] smlm_enrollment_t	smlm_peers_watch(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at);

/*
 * Delivers the signal of the device of row held, one of the app's that has a
 * watch: the watch fires, and its process is woken.  Nothing happens for a
 * process that has ended and whose cleanup is still to end the watch.
 */
void	smlm_peers_serve_watch(const smlm_peers_t *peers,
	    const smlm_held_t *held);

/*
 * Ends the registration of the process in slot slot that token names: what has
 * fired and is not delivered never is, and its due time or its watch is taken
 * out.  Changes
 * nothing for any other word.
 */
void	smlm_peers_cancel(const smlm_peers_t *peers, uint32_t slot,
    uint32_t token);

/* Keeps that the driver of device, a row of the record, has lent bytes. */
void		smlm_peers_lent(const smlm_peers_t *peers,
    const smlm_held_t *device, uint32_t bytes);

/*
 * Opens a reply target of the process in slot slot: writes its address to the
 * three words at to and its token to the word after them.  False, writing
 * nothing, where no registration slot is free, a process without a mailbox and
 * one that is alone among those, or the slot's serials are spent.
 */
[[nodiscard]] bool	smlm_peers_expect(const smlm_peers_t *peers,
    uint32_t slot, uint32_t *to);

/*
 * A step of the reply by the instruction at pc of the process whose object
 * memory is objects, with the message in the slots at message, to the target
 * whose address is in the three words at at, any words.  It walks the message as
 * smlm_peers_send() does, and answers as that does, by the first of these: the
 * address names no process slot whose mailbox is of the descriptor, or the value
 * fails a check of the walk, a bad message; the encoding passes the message
 * limit (too large); the reply goes on; the target does not wait (closed); sent,
 * which wakes the owner.  Done, the smlm_isa_send_outcome_t is in *at.  Until a
 * step has answered sent, nothing of the owner has changed.
 */
[[nodiscard]] smlm_sending_t	smlm_peers_reply(const smlm_peers_t *peers,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at);

/*
 * Serves timer entry number of the app, which is due and belongs to the process
 * slot slot, in constant work and one arming.  That of a wait is taken out.  A
 * timer fires once with the count of its due times that the clock has reached,
 * and its entry goes to the first later one, or out where it fires once.
 * Either wakes the process; where that has ended or its app has halted, the
 * entry is taken out and nothing else happens.  The end of the wait before a
 * restart begins the process.
 */
void	smlm_peers_serve_timer(const smlm_peers_t *peers, uint32_t slot,
    uint32_t number);

/*
 * Whether the engine's clock is later than instant, any word pair, for the
 * process in slot slot, which waits for that and nothing else.  Where it is not,
 * the entry of the slot's wait is armed for the first tick later, or for the
 * clock's end, which wakes nothing; where it is, the entry is taken out.  A
 * message that waits or arrives changes neither.  True for a process that is
 * alone, whose peers are NULL: it has no clock to wait for.
 */
[[nodiscard]] bool	smlm_peers_sleep(const smlm_peers_t *peers,
    uint32_t slot, uint64_t instant);

/*
 * The instant that lies us microseconds after the engine's clock, at most the
 * clock's end; 0 for a process that is alone, whose peers are NULL: it has no
 * clock, and no mailbox to wait at.
 */
uint64_t	smlm_peers_instant(const smlm_peers_t *peers, uint64_t us);

/*
 * Gives timer entry number of the app the due time due, later than the clock,
 * or removes it with SMLM_DUE_NEVER: the one way to change a due time.  It
 * settles whether the source of timers is still ready, so the source never has
 * a turn without an entry that is due.  One comparison where the entry has that
 * due time already.
 */
void	smlm_peers_set_timer(const smlm_peers_t *peers, uint32_t number,
    uint64_t due);

/*
 * Arms the wait of the process in slot slot, the deadline of a receive or a
 * sleep, at due, later than the clock, in place of one it had.  Once the
 * clock has reached it the process is woken, and nothing else happens.  A due
 * time past the clock's end is its end, which wakes nothing.
 */
void	smlm_peers_arm_deadline(const smlm_peers_t *peers, uint32_t slot,
    uint64_t due);

/*
 * Removes the due time of the wait of the process in slot slot: it wakes
 * nothing from here on.  One comparison where none is armed.
 */
void	smlm_peers_remove_deadline(const smlm_peers_t *peers, uint32_t slot);

/* The slot, below count, whose process has timer entry number of the app. */
uint32_t	smlm_peers_timer_slot(const smlm_peers_t *peers, uint32_t count,
    uint32_t number);

#endif /* !SMLM_PEERS_H */
