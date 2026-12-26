/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The watches of devices: programs written by hand that watch a device and
 * attempt its operation at each message, over drivers that this test controls.
 * A driver's context, an interrupt handler or another thread, acts between any
 * two steps of an observation, of the host's loop and of the operation, whole
 * or act by act, and the model's exported executions are replayed.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "bound.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "peers.h"
#include "sample_devices.h"
#include "smlm_isa.h"
#include "smlm_sched.h"
#include "smlm_watch_traces.h"
#include "smlmicro.h"
#include "unit.h"
#include "watches.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
#define	WORD		SMLM_EXCHANGE_WORD
#define	GRANT		100000u
#define	TRANCHE		SMLM_SCHED_WATCH_TRANCHE
#define	NEVER		UINT32_MAX

enum { FIRST, SECOND, DEVICES };

/* ------------------------------------------- the driver and its contexts */

/*
 * A stream's driver as the model has it: have bytes, a loss behind gap of them
 * unless that is -1, and a program that takes frames of frame bytes, or that
 * sends them into the room where takes is false.
 */
typedef struct {
	uint32_t	have, cap, frame;
	int32_t		gap;
	bool		takes;
	bool		signals_always;	/* at each attempt */
	bool		ends;		/* the program faults at its next attempt */
	uint32_t	resets;
	uint32_t	attempts;
	uint32_t	given[3];	/* the last: message, origin's kind, word */
	uint32_t	answer;		/* the last */
} driver_t;

static driver_t drivers[DEVICES];
static smlm_ready_t ready[DEVICES];
static bool bell;
static uint64_t the_clock;

typedef enum { PUBLISH, FLAG, RING, ACTS } act_t;

/* An act of the first device's context; what was set before it, or was lost. */
static bool
act(act_t a)
{
	driver_t *d = &drivers[FIRST];
	bool was = false;

	switch (a) {
	case PUBLISH:
		was = d->have == d->cap;
		if (was)
			d->gap = (int32_t)d->cap;
		else
			d->have++;
		break;
	case FLAG:
		was = ready[FIRST].signaled != 0;
		smlm_device_ready(&ready[FIRST]);
		break;
	case RING:
		was = bell;
		bell = true;
		break;
	case ACTS:
		abort();
	}
	return (was);
}

/*
 * The points at which a context can act, counted from the start of a run, and
 * the acts planned, each at its point, in order.
 */
static uint32_t points;
static uint32_t plan[2 * ACTS];
static uint32_t planned, done;

static void
point(void)
{
	while (done < planned && plan[done] == points) {
		(void)act((act_t)(done % ACTS));
		done++;
	}
	points++;
}

void	smlm_watches_interrupted(void);

void
smlm_watches_interrupted(void)
{
	point();
}

/* ---------------------------------------------------- the model's replay */

/* The trace being replayed, or NULL, and the line it has come to. */
static const smlm_watch_trace_t *trace;
static uint32_t line;
static smlm_unit_t *judge;

/* Carries out the acts of the driver's context that come next, if any do. */
static void
replay_context(void)
{
	static const act_t acts[] = { [SMLM_WATCH_PUBLISH] = PUBLISH,
	    [SMLM_WATCH_SETFLAG] = FLAG, [SMLM_WATCH_RING] = RING };

	while (line < trace->count &&
	    trace->lines[line].action <= SMLM_WATCH_RING) {
		if (act(acts[trace->lines[line].action]) !=
		    (trace->lines[line].value != 0))
			smlm_unit_fail(judge, __FILE__, __LINE__, trace->name);
		line++;
	}
}

/* Passes the host's and the engine's lines. */
static void
replay_pass(void)
{
	while (line < trace->count &&
	    trace->lines[line].action > SMLM_WATCH_RING &&
	    trace->lines[line].action != SMLM_WATCH_ATTEMPT)
		line++;
}

/* The attempt that answered answer is the next one of the trace. */
static bool
replay_attempt(uint32_t answer)
{
	replay_pass();
	if (line == trace->count ||
	    trace->lines[line].action != SMLM_WATCH_ATTEMPT ||
	    trace->lines[line].value != answer) {
		smlm_unit_fail(judge, __FILE__, __LINE__, trace->name);
		return (false);
	}
	line++;
	if (line < trace->count &&
	    trace->lines[line].action == SMLM_WATCH_RESTART) {
		line++;
		return (true);
	}
	replay_context();
	return (false);
}

/* ------------------------------------------------------------ operations */

static uint32_t
take(driver_t *d)
{
	const bool gap = d->gap >= 0;
	const uint32_t front = gap ? (uint32_t)d->gap : d->have;
	uint32_t answer;
	bool owes = d->signals_always;

	if (front >= d->frame) {
		d->have -= d->frame;
		if (gap)
			d->gap -= (int32_t)d->frame;
		owes = owes || (d->takes && (d->have > 0 || gap));
		answer = SMLM_WATCH_FRAME;
	} else if (gap && front > 0) {
		d->have -= front;
		d->gap = 0;
		owes = true;
		answer = SMLM_WATCH_TOOLITTLE;
	} else if (gap) {
		d->gap = -1;
		owes = owes || d->have > 0;
		answer = SMLM_WATCH_LOST;
	} else {
		answer = d->have == 0 ? SMLM_WATCH_NOTHING :
		    SMLM_WATCH_TOOLITTLE;
	}
	if (owes) {
		smlm_device_ready(&ready[d - drivers]);
		bell = true;
	}
	return (answer);
}

/* The operation of every program here, whose first result ends it with a 0. */
static uint64_t
attempt(void *state, uint32_t message, uint32_t kind, uint32_t word)
{
	driver_t *d = state;
	bool ends = d->ends;

	point();
	d->attempts++;
	d->given[0] = message;
	d->given[1] = kind;
	d->given[2] = word;
	d->answer = take(d);
	if (trace != NULL)
		ends = replay_attempt(d->answer);
	point();
	return (ends ? 0 : 1);
}

static void
reset(void *state)
{
	driver_t *d = state;

	d->resets++;
	d->ends = false;
	d->gap = -1;
	if (d->takes)
		d->have = 0;
	if (trace != NULL)
		replay_context();
}

static void
configure(void *state SMLM_UNUSED, const int64_t values[] SMLM_UNUSED,
    const uint8_t strings[] SMLM_UNUSED, uint32_t end SMLM_UNUSED)
{
}

static smlm_device_call_t *const calls[BUS_OPERATIONS] = { attempt, attempt,
    attempt };

#define	DEVICE(at, printed)						\
	SAMPLE_DEVICE(BUS, printed, calls, configure, reset, &drivers[at], 1), \
	    .admits = bus_admits, .places = 1, .unit = (at), .ready = &ready[at]

static const smlm_device_t devices[DEVICES] = {
	[FIRST] = { DEVICE(FIRST, "D0") },
	[SECOND] = { DEVICE(SECOND, "D1") } };
static const smlm_unit_t units[DEVICES] = { { .firmware = 0 },
    { .firmware = 0 } };
static const smlm_board_t board = { .devices = devices, .units = units,
    .device_count = DEVICES, .unit_count = DEVICES };
static const smlm_binding_t bindings[DEVICES] = { BIND_BUS("rx", 0, FIRST),
    BIND_BUS("rx", 1, SECOND) };
static const smlm_sample_need_t needs[DEVICES] = {
    { .kind = BUS_BYTES, .field = "rx" },
    { .kind = BUS_BYTES, .field = "rx" } };

/* -------------------------------------------------------------- programs */

/* An app: a function for each class, each a process that holds one device. */
typedef struct {
	smlm_asm_t	code;
	uint32_t	functions[DEVICES];
	smlm_class_t	classes[DEVICES];
	uint32_t	count;
	uint32_t	restart_limit;
	uint32_t	service_cap;
	uint64_t	period;
} app_t;

/* The slots of a function: its word, the message, what it receives, spare. */
enum { TOKEN = 0, VALUE = 1, GOT = 2, WORD_AT = 6, PAIR = 7, SLOTS = 12 };

static void
begins(app_t *a, uint32_t registrations)
{
	a->functions[a->count] = SMLM_EXCHANGE_FUNCTION(
	    smlm_asm_next_pc(&a->code), SLOTS);
	a->classes[a->count] = (smlm_class_t){ .entry = a->count,
	    .stack_bytes = 128, .heap_space_bytes = 512, .scratch_bytes = 128,
	    SMLM_STARTS(1), .mailbox = WORD + 1, .mailbox_bytes = 64,
	    .registrations = registrations, .needs = 1 };
	a->count++;
}

/* Watches the device of word with value as its message. */
static void
watches(app_t *a, uint32_t word, uint32_t value)
{
	smlm_op_li(&a->code, TOKEN, word);
	smlm_op_li(&a->code, VALUE, value);
	smlm_op_watch(&a->code, TOKEN, VALUE, WORD);
}

/* Receives a message and attempts with it and its origin; a 0 faults. */
static void
receives(app_t *a)
{
	smlm_op_recv(&a->code, GOT, WORD);
	smlm_op_li(&a->code, WORD_AT, 0);
	smlm_op_device(&a->code, GOT, WORD_AT, a->count - 1, BUS_ALL);
	smlm_op_li(&a->code, PAIR, 1);
	smlm_op_divu(&a->code, PAIR, GOT);
}

static void
loops(app_t *a)
{
	const smlm_label_t again = smlm_asm_here(&a->code);

	receives(a);
	smlm_op_jmp(&a->code, again);
}

/* Registers a timer of us microseconds, below 2^16, with value. */
static void
times(app_t *a, uint32_t us, bool repeats, uint32_t value)
{
	smlm_op_li(&a->code, PAIR, us);
	smlm_op_li(&a->code, PAIR + 1, 0);
	smlm_op_li(&a->code, PAIR + 2, repeats);
	smlm_op_li(&a->code, VALUE, value);
	smlm_op_timer(&a->code, PAIR, VALUE, WORD);
}

/* A process that attempts at each signal of its device. */
static void
attempter(app_t *a, uint32_t value)
{
	begins(a, 1);
	watches(a, 0, value);
	loops(a);
}

/* -------------------------------------------------------------- the host */

typedef struct {
	smlm_engine_t	*e;
	uint8_t		*normal;
	uint8_t		 image[SMLM_SAMPLE_MAX];
	smlm_app_id_t	 app;
} host_t;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	point();
	return (the_clock);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* An engine whose app a has started, at the clock value 0, with no act done. */
static void
host_open(smlm_unit_t *unit, host_t *h, app_t *a)
{
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1u << 15,
	    .kinds = sample_kinds, .kind_count = SAMPLE_KINDS, .board = &board,
	    .period = a->period, .service_cap = a->service_cap };
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	uint8_t table[4 * DEVICES];
	size_t size;

	for (uint32_t i = 0; i < DEVICES; i++) {
		drivers[i] = (driver_t){ .cap = 8, .frame = 1, .gap = -1,
		    .takes = true };
		ready[i] = (smlm_ready_t){ 0 };
	}
	bell = false;
	the_clock = 0;
	planned = done = 0;
	trace = NULL;
	for (uint32_t i = 0; i < 4 * a->count; i++)
		table[i] = (uint8_t)(a->functions[i / 4] >> 8 * (i % 4));
	size = smlm_sample_messaging_devices_app(a->code.bytes,
	    smlm_asm_finish(&a->code), table, 4 * a->count, a->classes, a->count,
	    smlm_exchange_schemas, SMLM_EXCHANGE_SCHEMA_WORDS, needs,
	    a->restart_limit, h->image);
	SMLM_CHECK(unit, size != 0);
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	arena.base = h->normal = smlm_unit_alloc(arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_load(h->e,
	    &(smlm_image_t){ .bytes = h->image, .size = size },
	    &(smlm_policy_t){ .bindings = bindings,
	    .binding_count = a->count }, &h->app), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h->e), SMLM_OK);
	points = 0;
}

/*
 * The host's loop, on grants of grant or of the next step's cost where that is
 * more, until it sleeps with no act to come; an act that no point came for is
 * done while it sleeps.  Returns the wake time.
 */
static uint64_t
rest(smlm_unit_t *unit, const host_t *h, uint32_t grant)
{
	uint32_t next = grant;
	smlm_result_t r;

	for (uint32_t runs = 0; runs < 10000; runs++) {
		point();
		bell = false;
		point();
		r = smlm_run(h->e, next, SMLM_NEVER);
		next = r.needed > grant ? r.needed : grant;
		point();
		if (r.wake == 0 || bell)
			continue;
		while (!bell && done < planned) {
			plan[done] = points;
			(void)act((act_t)(done % ACTS));
			done++;
		}
		if (!bell)
			return (r.wake);
	}
	smlm_unit_fail(unit, __FILE__, __LINE__, "the host never sleeps");
	return (0);
}

static const smlm_process_slot_t *
slot_of(const host_t *h, uint32_t process)
{
	return (&smlm_engine_peers(h->e, 0)->slots[process]);
}

/* ----------------------------------------------------------------- races */

/*
 * One life of a program that attempts at each signal, with the acts of the
 * count points at at: whatever the points, it comes to rest having taken all
 * that was published.  points is then how many there were.
 */
static void
interrupted(smlm_unit_t *unit, const uint32_t *at, uint32_t count,
    uint32_t grant)
{
	app_t a = { 0 };
	host_t h;

	attempter(&a, 7);
	host_open(unit, &h, &a);
	for (uint32_t i = 0; i < count; i++)
		plan[i] = at[i];
	planned = count;
	(void)rest(unit, &h, grant);
	SMLM_CHECK_EQ(unit, done, count);
	SMLM_CHECK_EQ(unit, drivers[FIRST].have, 0);
	/* The watch's own message, and at most one for each signal. */
	SMLM_CHECK(unit, drivers[FIRST].attempts <= 1 + count / ACTS);
	free(h.normal);
}

/* The acts of one context at every three points in order. */
static void
test_acts_at_every_point(smlm_unit_t *unit)
{
	uint32_t last;

	interrupted(unit, NULL, 0, GRANT);
	last = points;
	SMLM_CHECK(unit, last > 10);
	for (uint32_t i = 0; i < last; i++)
		for (uint32_t j = i; j < last; j++)
			for (uint32_t k = j; k < last; k++)
				interrupted(unit,
				    (const uint32_t[]){ i, j, k }, ACTS, GRANT);
}

/* Two handlers, each whole, at every two points in order. */
static void
test_two_handlers(smlm_unit_t *unit)
{
	uint32_t last;

	interrupted(unit, NULL, 0, GRANT);
	last = points;
	for (uint32_t i = 0; i < last + 8; i++)
		for (uint32_t j = i; j < last + 8; j++)
			interrupted(unit,
			    (const uint32_t[]){ i, i, i, j, j, j }, 2 * ACTS,
			    GRANT);
}

/* A handler at every point, with an observation before every step. */
static void
test_handler_at_every_step(smlm_unit_t *unit)
{
	uint32_t last;

	interrupted(unit, NULL, 0, 1);
	last = points;
	SMLM_CHECK(unit, last > 30);
	for (uint32_t i = 0; i < last; i++) {
		interrupted(unit, (const uint32_t[]){ i, i, i }, ACTS, 1);
		if (i + 1 < last)
			interrupted(unit,
			    (const uint32_t[]){ i, i, i + 1 }, ACTS, 1);
	}
}

/* The model's executions: the same answers, in the same order, and no other. */
static void
test_model_traces(smlm_unit_t *unit)
{
	uint64_t wake;
	app_t a;
	host_t h;

	for (uint32_t t = 0; t < COUNT(smlm_watch_traces); t++) {
		a = (app_t){ .restart_limit = 3 };
		attempter(&a, 7);
		host_open(unit, &h, &a);
		judge = unit;
		trace = &smlm_watch_traces[t];
		line = 0;
		drivers[FIRST].cap = trace->cap;
		drivers[FIRST].frame = trace->frame;
		drivers[FIRST].takes = trace->takes;
		do {
			const uint32_t from = line;

			wake = rest(unit, &h, GRANT);
			if (wake != SMLM_NEVER) {
				the_clock = wake;
				continue;
			}
			replay_pass();
			replay_context();
			if (line == from) {
				smlm_unit_fail(unit, __FILE__, __LINE__,
				    trace->name);
				break;
			}
		} while (line < trace->count);
		trace = NULL;
		free(h.normal);
	}
}

/* ----------------------------------------------------------------- order */

/*
 * The record of more devices than a word has bits, all signaling: each is
 * served once before any is served again, in the record's order from behind
 * the last.
 */
static void
test_order(smlm_unit_t *unit)
{
	enum { ROWS = 70 };
	static smlm_ready_t flags[ROWS];
	static smlm_held_t rows[ROWS];
	const smlm_bound_t bound = { .rows = rows, .count = ROWS };
	uint32_t owed[3] = { 0 };
	smlm_watches_t w = { .bound = &bound, .owed = owed };

	SMLM_CHECK_EQ(unit, smlm_watches_words(ROWS), COUNT(owed));
	for (uint32_t i = 0; i < ROWS; i++) {
		/* One device never signals. */
		rows[i] = (smlm_held_t){ .ready = i == 5 ? NULL : &flags[i] };
		flags[i] = (smlm_ready_t){ .signaled = 1 };
	}
	/* A signal that nobody watches is taken and owed to nobody. */
	SMLM_CHECK(unit, !smlm_watches_observe(&w));
	SMLM_CHECK_EQ(unit, flags[69].signaled, 0);
	SMLM_CHECK_EQ(unit, flags[5].signaled, 1);
	for (uint32_t i = 0; i < ROWS; i++)
		smlm_watches_set(&w, &rows[i], i);
	for (uint32_t served = 0; served < 3 * ROWS; served++) {
		for (uint32_t i = 0; i < ROWS; i++)
			if (i != 5)
				smlm_device_ready(&flags[i]);
		SMLM_CHECK(unit, smlm_watches_observe(&w));
		SMLM_CHECK_EQ(unit, w.count, ROWS - 1);
		SMLM_CHECK_EQ(unit, smlm_watches_take(&w) - rows,
		    served % (ROWS - 1) + (served % (ROWS - 1) >= 5));
	}
	/* Only the end of the watch's own registration takes what is owed. */
	SMLM_CHECK_EQ(unit, w.count, ROWS - 2);
	smlm_watches_end(&w, &rows[0], 1);
	SMLM_CHECK_EQ(unit, w.count, ROWS - 2);
	smlm_watches_end(&w, &rows[0], 0);
	SMLM_CHECK_EQ(unit, w.count, ROWS - 3);
	SMLM_CHECK_EQ(unit, rows[0].watch, 0);
	SMLM_CHECK_EQ(unit, smlm_watches_take(&w) - rows, 3);
}

/*
 * A device that signals at each attempt, a timer that is due at each tick and a
 * process that both must not hold back.
 */
static void
test_sources_take_turns(smlm_unit_t *unit)
{
	app_t a = { .service_cap = 64, .period = 100 };
	host_t h;

	attempter(&a, 7);
	begins(&a, 1);
	times(&a, 1, true, 8);
	loops(&a);
	host_open(unit, &h, &a);
	drivers[FIRST].signals_always = true;
	for (uint32_t i = 0; i < 1000; i++) {
		the_clock += 10;
		(void)smlm_run(h.e, 200, SMLM_NEVER);
	}
	SMLM_CHECK(unit, drivers[FIRST].attempts > 100);
	SMLM_CHECK(unit, drivers[SECOND].attempts > 100);
	free(h.normal);
}

/*
 * The cap of the service work: what it leaves over waits for the next period,
 * which is the wake time, and the periods that left some over are counted.
 */
static void
test_overruns(smlm_unit_t *unit)
{
	app_t a = { .service_cap = SMLM_ISA_MAXSTEP, .period = 1000 };
	smlm_result_t r;
	host_t h;

	attempter(&a, 7);
	host_open(unit, &h, &a);
	drivers[FIRST].signals_always = true;
	for (uint32_t period = 0; period < 4; period++) {
		the_clock = 1000 * period;
		r = smlm_run(h.e, GRANT, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
		SMLM_CHECK(unit, r.wake == 1000 * (period + 1));
		SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 2 + period);
		SMLM_CHECK_EQ(unit, smlm_engine_overruns(h.e), period);
	}
	/* The last delivery that was left over, and then periods with room. */
	drivers[FIRST].signals_always = false;
	for (uint32_t period = 4; period < 7; period++) {
		if (period > 4)
			smlm_device_ready(&ready[FIRST]);
		the_clock = 1000 * period;
		r = smlm_run(h.e, GRANT, SMLM_NEVER);
		SMLM_CHECK(unit, r.wake == SMLM_NEVER);
		SMLM_CHECK_EQ(unit, smlm_engine_overruns(h.e), 4);
	}
	SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 8);
	free(h.normal);
}

/* Without a cap a period that ends with work under way is no overrun. */
static void
test_overrun_of_no_cap(smlm_unit_t *unit)
{
	app_t a = { .period = 10 };
	uint32_t grant = 1;
	host_t h;

	attempter(&a, 7);
	host_open(unit, &h, &a);
	drivers[FIRST].signals_always = true;
	for (uint32_t steps = 0; steps < 200; steps++) {
		the_clock += 10;
		grant = smlm_run(h.e, grant, SMLM_NEVER).needed;
	}
	SMLM_CHECK(unit, drivers[FIRST].attempts > 2);
	SMLM_CHECK_EQ(unit, smlm_engine_overruns(h.e), 0);
	free(h.normal);
}

/* --------------------------------------------------------- registrations */

/* The message, its origin, and that a second watch takes the first's slot. */
static void
test_second_watch(smlm_unit_t *unit)
{
	app_t a = { 0 };
	host_t h;
	uint32_t token;

	begins(&a, 1);
	watches(&a, 0, 7);
	smlm_op_mov(&a.code, SLOTS - 1, TOKEN);
	watches(&a, 0, 9);
	/* The first's token names nothing any more. */
	smlm_op_cancel(&a.code, SLOTS - 1);
	loops(&a);
	host_open(unit, &h, &a);
	SMLM_CHECK(unit, rest(unit, &h, GRANT) == SMLM_NEVER);
	token = slot_of(&h, 0)->inbox->registrations.slots[0].token;
	for (uint32_t signals = 0; signals < 3; signals++) {
		SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 1 + signals);
		SMLM_CHECK_EQ(unit, drivers[FIRST].given[0], 9);
		SMLM_CHECK_EQ(unit, drivers[FIRST].given[1],
		    SMLM_ISA_ORIGIN_KIND_DEVICE);
		SMLM_CHECK_EQ(unit, drivers[FIRST].given[2], token);
		smlm_device_ready(&ready[FIRST]);
		(void)rest(unit, &h, GRANT);
	}
	free(h.normal);
}

/* A canceled watch leaves its slot to a timer, which no signal fires. */
static void
test_canceled(smlm_unit_t *unit)
{
	app_t a = { 0 };
	host_t h;

	begins(&a, 1);
	watches(&a, 0, 7);
	receives(&a);
	smlm_op_cancel(&a.code, TOKEN);
	times(&a, 1000, false, 8);
	loops(&a);
	host_open(unit, &h, &a);
	SMLM_CHECK(unit, rest(unit, &h, GRANT) == 1000);
	SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 1);
	smlm_device_ready(&ready[FIRST]);
	SMLM_CHECK(unit, rest(unit, &h, GRANT) == 1000);
	SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 1);
	SMLM_CHECK_EQ(unit, ready[FIRST].signaled, 0);
	the_clock = 1000;
	SMLM_CHECK(unit, rest(unit, &h, GRANT) == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 2);
	SMLM_CHECK_EQ(unit, drivers[FIRST].given[1], SMLM_ISA_ORIGIN_KIND_TIMER);
	free(h.normal);
}

/* The source of the signals has a turn to take only while one is owed. */
static bool
ready_with_work(const host_t *h)
{
	const smlm_peers_t *peers = smlm_engine_peers(h->e, 0);

	return (peers->watches->count != 0 ||
	    peers->sched->service->sources.ready_count == 0);
}

/*
 * A watch that is canceled, or replaced, by the turn that an observation cuts
 * in two, while the delivery it found waits: nothing is owed to it any more.
 */
static void
test_ended_while_owed(smlm_unit_t *unit)
{
	for (uint32_t replaced = 0; replaced < 2; replaced++) {
		const smlm_process_slot_t *s;
		app_t a = { 0 };
		uint32_t grant = 1, owed = 0;
		host_t h;

		begins(&a, 1);
		watches(&a, 0, 7);
		smlm_op_li(&a.code, VALUE, 0);
		if (replaced != 0)
			watches(&a, 0, 9);
		else
			smlm_op_cancel(&a.code, TOKEN);
		loops(&a);
		host_open(unit, &h, &a);
		s = slot_of(&h, 0);
		/* The signal that is owed when the first watch ends. */
		while (s->held[0].watch == 0)
			grant = smlm_run(h.e, grant, SMLM_NEVER).needed;
		smlm_device_ready(&ready[FIRST]);
		for (uint32_t steps = 0; steps < 20; steps++) {
			grant = smlm_run(h.e, grant, SMLM_NEVER).needed;
			owed += smlm_engine_peers(h.e, 0)->watches->count;
			SMLM_CHECK(unit, ready_with_work(&h));
		}
		SMLM_CHECK(unit, owed != 0);
		SMLM_CHECK(unit, rest(unit, &h, GRANT) == SMLM_NEVER);
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 0);
		SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, replaced);
		free(h.normal);
	}
}

/* An app that is stopped with a delivery owed: nobody attempts any more. */
static void
test_stopped_while_owed(smlm_unit_t *unit)
{
	app_t a = { .service_cap = SMLM_ISA_MAXSTEP, .period = 1000 };
	host_t h;

	attempter(&a, 7);
	host_open(unit, &h, &a);
	drivers[FIRST].signals_always = true;
	/* The cap has paid one delivery, and the next is owed. */
	SMLM_CHECK(unit, smlm_run(h.e, GRANT, SMLM_NEVER).wake == 1000);
	SMLM_CHECK_EQ(unit, smlm_engine_peers(h.e, 0)->watches->count, 1);
	SMLM_CHECK_EQ(unit, smlm_stop(h.e, h.app), SMLM_OK);
	SMLM_CHECK(unit, rest(unit, &h, GRANT) == SMLM_NEVER);
	SMLM_CHECK(unit, ready_with_work(&h));
	SMLM_CHECK_EQ(unit, slot_of(&h, 0)->held[0].watch, 0);
	SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 2);
	SMLM_CHECK_EQ(unit, drivers[FIRST].resets, 1);
	free(h.normal);
}

/*
 * A word that names no device of the process, though the engine's record has a
 * second device: the step faults, and every registration is as it was.
 */
static void
test_word_of_no_device(smlm_unit_t *unit)
{
	const smlm_process_slot_t *s;
	app_t a = { 0 };
	uint32_t grant = 1;
	host_t h;

	begins(&a, 2);
	watches(&a, 0, 7);
	watches(&a, 1, 8);
	loops(&a);
	attempter(&a, 9);
	host_open(unit, &h, &a);
	s = slot_of(&h, 0);
	while (s->process != NULL && drivers[FIRST].attempts == 0)
		grant = smlm_run(h.e, grant, SMLM_NEVER).needed;
	SMLM_CHECK_EQ(unit, s->end.result, SMLM_ISA_RESULT_FAULTED);
	SMLM_CHECK_EQ(unit, s->end.fault, SMLM_ISA_FAULT_BOUNDS);
	SMLM_CHECK(unit, s->inbox->registrations.slots[0].open);
	SMLM_CHECK(unit, !s->inbox->registrations.slots[1].open);
	SMLM_CHECK_EQ(unit, s->held[0].watch, 1);
	(void)rest(unit, &h, GRANT);
	SMLM_CHECK_EQ(unit, s->held[0].watch, 0);
	/* The other process's watch is its own. */
	SMLM_CHECK_EQ(unit, slot_of(&h, 1)->held[0].watch, 1);
	smlm_device_ready(&ready[SECOND]);
	(void)rest(unit, &h, GRANT);
	SMLM_CHECK_EQ(unit, drivers[SECOND].attempts, 2);
	free(h.normal);
}

/* A signal does not end a sleep, and its message waits for the receive. */
static void
test_sleeping(smlm_unit_t *unit)
{
	app_t a = { 0 };
	host_t h;

	begins(&a, 1);
	watches(&a, 0, 7);
	receives(&a);
	smlm_op_li(&a.code, PAIR, 100);
	smlm_op_li(&a.code, PAIR + 1, 0);
	smlm_op_due(&a.code, PAIR, PAIR);
	smlm_op_sleep(&a.code, PAIR);
	loops(&a);
	host_open(unit, &h, &a);
	SMLM_CHECK(unit, rest(unit, &h, GRANT) == 101);
	the_clock = 50;
	for (uint32_t i = 0; i < 2; i++) {
		smlm_device_ready(&ready[FIRST]);
		SMLM_CHECK(unit, rest(unit, &h, GRANT) == 101);
		SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 1);
	}
	the_clock = 101;
	SMLM_CHECK(unit, rest(unit, &h, GRANT) == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 2);
	free(h.normal);
}

/*
 * What a signal costs: an observation looks once at the flag of each device
 * that is held, two signals before one are one tranche, and a signal that
 * comes while the message waits adds no marker.
 */
static void
test_costs(smlm_unit_t *unit)
{
	app_t a = { 0 };
	host_t h;
	uint32_t before;

	attempter(&a, 7);
	attempter(&a, 7);
	host_open(unit, &h, &a);
	(void)rest(unit, &h, GRANT);
	/* The clock's reading, a look at each flag and the end. */
	before = points;
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).spent, 0);
	SMLM_CHECK_EQ(unit, points - before, 1 + DEVICES + 1);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 0);
	smlm_device_ready(&ready[FIRST]);
	smlm_device_ready(&ready[FIRST]);
	(void)rest(unit, &h, GRANT);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == TRANCHE);
	SMLM_CHECK_EQ(unit, drivers[FIRST].attempts, 2);
	free(h.normal);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_acts_at_every_point),
	SMLM_UNIT_CASE(test_two_handlers),
	SMLM_UNIT_CASE(test_handler_at_every_step),
	SMLM_UNIT_CASE(test_model_traces),
	SMLM_UNIT_CASE(test_order),
	SMLM_UNIT_CASE(test_sources_take_turns),
	SMLM_UNIT_CASE(test_overruns),
	SMLM_UNIT_CASE(test_overrun_of_no_cap),
	SMLM_UNIT_CASE(test_second_watch),
	SMLM_UNIT_CASE(test_canceled),
	SMLM_UNIT_CASE(test_ended_while_owed),
	SMLM_UNIT_CASE(test_stopped_while_owed),
	SMLM_UNIT_CASE(test_word_of_no_device),
	SMLM_UNIT_CASE(test_sleeping),
	SMLM_UNIT_CASE(test_costs),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
