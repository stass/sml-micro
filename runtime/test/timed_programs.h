/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Programs in logical time, for the tests of what an app does with the clock:
 * images written by hand, run by the engine's own entries on a clock that the
 * test moves to the wake time each run returns.
 */

#ifndef TIMED_PROGRAMS_H
#define TIMED_PROGRAMS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "peers.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

#define	IMAGE_MAX	4096
#define	GRANT		100000u
/* A tick is a microsecond, but where a test says otherwise. */
#define	TICK_HZ		1000000u

#define	FUNCTION	SMLM_EXCHANGE_FUNCTION
#define	WORD		SMLM_EXCHANGE_WORD
#define	BYTES		SMLM_EXCHANGE_BYTES
#define	BYTES_WORDS	SMLM_EXCHANGE_BYTES_WORDS

/* ------------------------------------------------------------- images */

/* The code of an image as it is laid out, and where its functions start. */
typedef struct {
	smlm_asm_t	code;
	uint32_t	functions[4];
	uint32_t	function_count;
	smlm_class_t	classes[4];
	uint32_t	class_count;
	/* The descriptors and the message limit, where not the samples' own. */
	const uint32_t	*schemas;
	uint32_t	schema_words;
	uint32_t	limit;
	smlm_restart_t	restarts[4];
	uint32_t	restart_count;
} program_t;

/* Slot a becomes value, in two instructions. */
static inline void
word_in(program_t *p, uint32_t a, uint32_t value)
{
	smlm_op_li(&p->code, a, value & UINT16_MAX);
	smlm_op_lih(&p->code, a, value >> 16);
}

static inline void
pair_in(program_t *p, uint32_t a, uint64_t value)
{
	word_in(p, a, (uint32_t)value);
	word_in(p, a + 1, (uint32_t)(value >> 32));
}

/* A send of the word value to service, in slots 5 and 6. */
static inline void
send_word(program_t *p, uint32_t service, uint32_t value)
{
	word_in(p, 5, value);
	word_in(p, 6, service);
	smlm_op_sends(&p->code, 6, 5, WORD);
}

/* Starts a function of slots slots, and a class of one process that enters it. */
static inline void
function(program_t *p, uint32_t slots, uint32_t descriptor, uint32_t ring)
{
	p->functions[p->function_count] = FUNCTION(smlm_asm_next_pc(&p->code),
	    slots);
	p->classes[p->class_count++] = (smlm_class_t){
	    .entry = p->function_count++, .stack_bytes = 64,
	    .heap_space_bytes = 512, .scratch_bytes = 128, SMLM_STARTS(1),
	    .mailbox = descriptor + 1, .mailbox_bytes = ring };
}

/* A function that enters a class with a mailbox of words and registrations. */
static inline void
registering(program_t *p, uint32_t slots, uint32_t registrations)
{
	function(p, slots, WORD, 64);
	p->classes[p->class_count - 1].registrations = registrations;
}

/*
 * A timer of us microseconds with the word value, by way of slot via: its
 * request is made in the three slots from a, the first of which becomes the
 * token.
 */
static inline void
timer(program_t *p, uint32_t a, uint32_t via, uint64_t us, bool repeats,
    uint32_t value)
{
	pair_in(p, a, us);
	word_in(p, a + 2, repeats);
	word_in(p, via, value);
	smlm_op_timer(&p->code, a, via, WORD);
}

/* A function whose class has no mailbox. */
static inline void
without_mailbox(program_t *p, uint32_t slots)
{
	function(p, slots, WORD, 32);
	p->classes[p->class_count - 1].mailbox = 0;
	p->classes[p->class_count - 1].mailbox_bytes = 0;
}

#define	SLEEPER_SLOTS	8u

/* Waits until the clock has gone past us ticks from now, in slots 0 and 1. */
static inline void
sleep_past(program_t *p, uint64_t us)
{
	pair_in(p, 0, us);
	smlm_op_due(&p->code, 0, 0);
	smlm_op_sleep(&p->code, 0);
}

/* The next message and its origin, in the four slots from a. */
static inline void
receive(program_t *p, uint32_t a)
{
	smlm_op_recv(&p->code, a, WORD);
}

/* A byte string of bytes zeros in slots 0 to 2, by way of slot 3. */
static inline void
zeros_in(program_t *p, uint32_t bytes)
{
	word_in(p, 0, bytes * 8);
	smlm_op_build(&p->code, 0, 0);
	word_in(p, 3, bytes * 8);
	smlm_op_putz(&p->code, 3);
	smlm_op_seal(&p->code, 0);
}

/* A function whose class has no mailbox. */
static inline void
without_mailbox(program_t *p, uint32_t slots)
{
	function(p, slots, WORD, 32);
	p->classes[p->class_count - 1].mailbox = 0;
	p->classes[p->class_count - 1].mailbox_bytes = 0;
}

/*
 * Waits until the clock has gone past us microseconds from now,
 * in slots 0 and 1.
 */
static inline void
sleep_past(program_t *p, uint64_t us)
{
	pair_in(p, 0, us);
	smlm_op_due(&p->code, 0, 0);
	smlm_op_sleep(&p->code, 0);
}

/* ------------------------------------------------------------ engines */

/* The engine, and the clock its port reads, which gains step at each reading. */
typedef struct {
	smlm_engine_t	*e;
	uint8_t		*normal, *image;
	uint64_t	 clock;
	uint64_t	 step;
	/* A poll of a run that has spent this much finds a stop; 0 for none. */
	uint32_t	 stop_at;
} host_t;

static inline uint64_t
now(void *ctx)
{
	host_t *h = ctx;
	const uint64_t reading = h->clock;

	h->clock += h->step;
	return (reading);
}

static inline void
polled(void *ctx, uint32_t spent)
{
	const host_t *h = ctx;

	if (h->stop_at != 0 && spent >= h->stop_at)
		smlm_request_stop(h->e);
}

static inline void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static inline size_t
image_of(program_t *p, uint8_t *out)
{
	const bool own = p->schemas != NULL;
	const smlm_exchange_t x = { p->code.bytes,
	    smlm_asm_finish(&p->code), p->functions, p->function_count,
	    own ? p->schemas : smlm_exchange_schemas,
	    own ? p->schema_words : SMLM_EXCHANGE_SCHEMA_WORDS, p->classes,
	    p->class_count, NULL, 0 };

	return (smlm_restarting_exchange_image(&x, p->restarts,
	    p->restart_count, own ? p->limit : SMLM_EXCHANGE_LIMIT, out,
	    IMAGE_MAX));
}

/*
 * An engine at hz ticks a second with an app of each of the programs, whose
 * memory config completes; *loaded says whether it took them all.
 */
static inline void
hosts_load(smlm_unit_t *unit, host_t *h, program_t *p, uint32_t apps,
    uint32_t hz, smlm_config_t cfg, bool *loaded)
{
	const smlm_port_t port = { .ctx = h, .now = now, .alarm = alarm,
	    .poll = polled, .tick_hz = hz };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_image_t image;

	cfg.apps = apps;
	cfg.normal_bytes = 1 << 17;
	*h = (host_t){ .image = smlm_unit_alloc((size_t)IMAGE_MAX * apps) };
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	h->normal = smlm_unit_alloc(arena.bytes);
	arena.base = h->normal;
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
	*loaded = true;
	for (uint32_t a = 0; a < apps; a++) {
		image.bytes = h->image + (size_t)IMAGE_MAX * a;
		image.size = image_of(&p[a], h->image + (size_t)IMAGE_MAX * a);
		*loaded = *loaded &&
		    smlm_load(h->e, &image, NULL, NULL) == SMLM_OK;
	}
}

static inline void
host_load(smlm_unit_t *unit, host_t *h, program_t *p, uint32_t hz,
    uint32_t options, bool *loaded)
{
	hosts_load(unit, h, p, 1, hz, (smlm_config_t){ .options = options },
	    loaded);
}

static inline void
host_open(smlm_unit_t *unit, host_t *h, program_t *p, uint32_t hz,
    uint32_t options)
{
	bool loaded = false;

	host_load(unit, h, p, hz, options, &loaded);
	SMLM_CHECK(unit, loaded);
	SMLM_CHECK_EQ(unit, smlm_start(h->e), SMLM_OK);
}

static inline void
host_close(host_t *h)
{
	free(h->normal);
	free(h->image);
}

/*
 * Runs h at the clock value at, on grants of grant or of the next step's cost
 * where that is more, until nothing is ready.  Adds the fuel to *spent and
 * returns the wake time.
 */
static inline uint64_t
run_out(smlm_unit_t *unit, host_t *h, uint64_t at, uint32_t grant,
    uint32_t *spent)
{
	uint32_t next = grant, here = 0;
	smlm_result_t r;

	h->clock = at;
	do {
		r = smlm_run(h->e, next, SMLM_NEVER);
		here += r.spent;
		next = r.needed > grant ? r.needed : grant;
	} while (r.reason == SMLM_RUN_GRANT && here < GRANT);
	if (r.reason != SMLM_RUN_IDLE)
		smlm_unit_fail(unit, __FILE__, __LINE__, "the run is not idle");
	*spent += here;
	return (r.wake);
}

/*
 * Runs h from the clock value at to each wake time, late ticks past it, until
 * nothing is to come, and returns the fuel spent.  One tick before a wake time
 * a run does nothing.
 */
static inline uint32_t
run_through(smlm_unit_t *unit, host_t *h, uint64_t at, uint64_t late,
    uint32_t grant)
{
	uint32_t spent = 0, before, runs = 0;
	uint64_t wake;

	while ((wake = run_out(unit, h, at, grant, &spent)) != SMLM_NEVER) {
		if (++runs > 16 || wake <= at) {
			smlm_unit_fail(unit, __FILE__, __LINE__, "wake time");
			break;
		}
		before = spent;
		if (wake - 1 > at && (run_out(unit, h, wake - 1, grant,
		    &spent) != wake || spent != before))
			smlm_unit_fail(unit, __FILE__, __LINE__, "a wait's cost");
		at = wake + late;
	}
	return (spent);
}

/* The frame of process p, whether it waits or has ended. */
static inline const uint32_t *
frame_of(const host_t *h, uint32_t p)
{
	return (smlm_engine_peers(h->e, 0)->slots[p].stack);
}

static inline bool
holds(const host_t *h, uint32_t p, const uint32_t *want, uint32_t words)
{
	return (memcmp(frame_of(h, p), want, words * sizeof(want[0])) == 0);
}

static inline bool
returned(const host_t *h, uint32_t p)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(h->e, 0, p, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_RETURNED);
}

static inline bool
faulted(const host_t *h, uint32_t p, smlm_isa_fault_t f)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(h->e, 0, p, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_FAULTED && end.fault == f);
}

#endif /* !TIMED_PROGRAMS_H */
