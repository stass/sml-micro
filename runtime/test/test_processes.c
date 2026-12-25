/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Several processes of an app, and of several apps, under the engine.
 *
 * A crew is an app of processes of the test's choosing: each a class of one
 * slot and the memory class of its block.  It is loaded through the
 * engine's one funnel by a fill of the test's own, laid out and started by the
 * functions the loader uses.  What a process does alone, its end, its stack and
 * the fuel it spends, is what it must do beside every other, whoever ends or
 * faults and wherever a turn ends or a stop falls.  The fuel of each process is
 * read from the engine's trace, which names the worker of every turn.
 *
 * SMLM_SHORT_TURNS builds the file over an engine whose turn is that of the
 * cases of spec/sched, with the replay of its processes against their states.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "cleanup_fuel.h"
#include "defs.h"
#include "engine.h"
#include "interp.h"
#include "least_quotas.h"
#include "object.h"
#include "process_block.h"
#include "scheduler.h"
#include "smlm_budget.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_process_vectors.h"
#include "smlm_trace.h"
#include "smlmicro.h"
#include "trace_reader.h"
#include "unit.h"
#ifdef SMLM_SHORT_TURNS
#include "smlm_sched_vectors.h"
#endif

/* More processes than a word has ready bits. */
#define	CREW_MAX	40
#define	APPS		2
/* The words of a stack that are compared: every one of these processes'. */
#define	WORDS_MAX	256
#define	MAPS_MAX	4
#define	SINK_BYTES	(1u << 20)
#define	GRANT		1000000

/* No stop, for the fuel from which a poll finds one. */
#define	NO_STOP		UINT32_MAX

/* The sanitizers find nothing more at every stop, and slow each run. */
#ifdef SMLM_SANITIZED
#define	STRIDE		13
#else
#define	STRIDE		1
#endif

/* A process of a crew. */
typedef struct {
	smlm_class_t		class;
	smlm_memory_class	memory;
} member_t;

/* An app of the test: a program and the processes that run it. */
typedef struct {
	smlm_isa_role_t		 role;
	smlm_sections_t		 sections;
	const member_t		*members;
	uint32_t		 count;
	smlm_err		 fail;	/* what the fill answers once all started */
} crew_t;

/* What became of a process. */
typedef struct {
	bool		ended;
	smlm_call_t	end;
	uint32_t	spent;
	uint32_t	stack[WORDS_MAX];
	smlm_process_health_t health;
} fate_t;

/*
 * An engine with its host.  stop_from is the fuel of a run from which its
 * polls find a stop.
 */
typedef struct {
	smlm_engine_t	*e;
	smlm_config_t	 cfg;
	uint8_t		*fast, *normal;
	uint32_t	 stop_from;
	uint8_t		*sink;
	size_t		 sink_bytes;
	uint32_t	 spent;		/* over the runs */
} host_t;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static bool
take(void *ctx, const void *bytes, size_t count)
{
	host_t *h = ctx;

	if (count > SINK_BYTES - h->sink_bytes)
		abort();
	memcpy(h->sink + h->sink_bytes, bytes, count);
	h->sink_bytes += count;
	return (true);
}

static void
poll(void *ctx, uint32_t spent)
{
	host_t *h = ctx;

	if (spent >= h->stop_from)
		smlm_request_stop(h->e);
}

/* ------------------------------------------------------------- loading */

static size_t
round_up(size_t n)
{
	return ((n + SMLM_ARENA_ALIGN - 1) / SMLM_ARENA_ALIGN *
	    SMLM_ARENA_ALIGN);
}

/* The timer entries of the crew. */
static uint32_t
crew_timers(const crew_t *c)
{
	uint32_t n = 0;

	for (uint32_t i = 0; i < c->count; i++)
		n += smlm_class_timers(&c->members[i].class, false);
	return (n);
}

/*
 * Lays out crew c behind its admitted code and the start map of its constants:
 * the block of each member in blocks and its place in at.
 */
static smlm_app_layout_t
lay_out(const crew_t *c, smlm_process_block_t blocks[], size_t at[])
{
	const size_t tables = round_up(sizeof(smlm_code_storage_t)) +
	    smlm_admission_start_words(c->sections.constants_bytes) *
	    sizeof(uint32_t);
	smlm_app_layout_t l;
	smlm_block_run_t run;

	if (c->count > CREW_MAX || !smlm_app_layout(tables, c->count, 0, crew_timers(c), 0, &l))
		abort();
	for (uint32_t i = 0; i < c->count; i++) {
		if (!smlm_process_block(&c->members[i].class, 0, &blocks[i]) ||
		    !smlm_app_layout_class(&l, c->members[i].memory,
		    blocks[i].bytes, 1, &run))
			abort();
		at[i] = run.at;
	}
	return (l);
}

static smlm_demand_t
demand_of(const crew_t *c)
{
	smlm_process_block_t blocks[CREW_MAX];
	size_t at[CREW_MAX];
	smlm_app_layout_t l = lay_out(c, blocks, at);

	return ((smlm_demand_t){ .fast = l.fast, .normal = l.normal,
	    .scratch = smlm_admission_scratch_bytes(&c->sections) });
}

/* Admits the crew's code and starts each member in its block. */
static smlm_err
fill(void *ctx, const smlm_grant_t *grant, smlm_admitted_t *out)
{
	const crew_t *c = ctx;
	smlm_process_block_t blocks[CREW_MAX];
	size_t at[CREW_MAX];
	const smlm_app_layout_t l = lay_out(c, blocks, at);
	smlm_sections_t sections = c->sections;
	uint8_t *normal = grant->normal, *base;
	smlm_refusal_t refusal;
	uint32_t timers = 0;

	sections.starts = (void *)(normal +
	    round_up(sizeof(smlm_code_storage_t)));
	sections.start_words =
	    smlm_admission_start_words(sections.constants_bytes);
	if (smlm_admit(c->role, &sections, grant->scratch,
	    smlm_admission_scratch_bytes(&sections), grant->normal,
	    &out->code, &refusal) != SMLM_ADMITTED)
		return (SMLM_ERR_IMAGE);
	out->peers = smlm_app_peers(&l, normal, c->count);
	out->ready = (void *)(normal + l.ready_at);
	out->count = c->count;
	out->timers = smlm_due_times(normal + l.timers_at, crew_timers(c));
	for (uint32_t i = 0; i < c->count; i++) {
		base = (c->members[i].memory == SMLM_MEMORY_FAST ?
		    (uint8_t *)grant->fast : normal) + at[i];
		if (!smlm_process_block_start(&blocks[i], base,
		    &c->members[i].class, out->code, out->peers, i).started)
			return (SMLM_ERR_IMAGE);
		timers += smlm_class_timers(&c->members[i].class, false);
		out->peers->slots[i].timers_end = timers;
	}
	return (c->fail);
}

static smlm_err
load(host_t *h, const crew_t *c)
{
	smlm_demand_t demand = demand_of(c);
	crew_t copy = *c;

	return (smlm_engine_load(h->e, &demand, fill, &copy));
}

/*
 * An engine of cfg, with a FAST arena or without one; its arenas are exactly
 * the sizes the engine asks for.
 */
static void
host_open(smlm_unit_t *unit, host_t *h, smlm_config_t cfg, bool with_fast)
{
	const smlm_port_t port = { .ctx = h, .now = now, .alarm = alarm,
	    .trace = take, .poll = poll, .tick_hz = 1000000 };
	smlm_arena_t arenas[2] = {
		{ .memory_class = SMLM_MEMORY_NORMAL },
		{ .memory_class = SMLM_MEMORY_FAST },
	};
	const size_t count = with_fast ? 2 : 1;

	*h = (host_t){ .cfg = cfg, .stop_from = NO_STOP };
	h->sink = smlm_unit_alloc(SINK_BYTES);
	SMLM_CHECK_EQ(unit, smlm_size_arenas(arenas, count, &cfg), SMLM_OK);
	h->normal = smlm_unit_alloc(arenas[0].bytes);
	h->fast = with_fast ? smlm_unit_alloc(arenas[1].bytes) : NULL;
	arenas[0].base = h->normal;
	arenas[1].base = h->fast;
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, arenas, count, &cfg, &port),
	    SMLM_OK);
}

static void
host_close(host_t *h)
{
	free(h->normal);
	free(h->fast);
	free(h->sink);
}

/* The shares that hold exactly the crews, loaded in order. */
static smlm_config_t
config_of(const crew_t crews[], uint32_t count, uint32_t options)
{
	smlm_config_t cfg = { .apps = count, .options = options };
	smlm_demand_t demand;
	size_t normal = 0, room = 0;

	for (uint32_t i = 0; i < count; i++) {
		demand = demand_of(&crews[i]);
		cfg.fast_bytes += (uint32_t)round_up(demand.fast);
		normal += round_up(demand.normal);
		if (normal + round_up(demand.scratch) > room)
			room = normal + round_up(demand.scratch);
	}
	cfg.normal_bytes = (uint32_t)(room > normal ? room : normal);
	return (cfg);
}

/* ------------------------------------------------------------- running */

static void
host_start(smlm_unit_t *unit, host_t *h, const crew_t crews[], uint32_t count,
    uint32_t options)
{
	host_open(unit, h, config_of(crews, count, options), true);
	for (uint32_t i = 0; i < count; i++)
		SMLM_CHECK_EQ(unit, load(h, &crews[i]), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h->e), SMLM_OK);
}

static smlm_result_t
run(host_t *h, uint32_t grant)
{
	smlm_result_t r = smlm_run(h->e, grant, SMLM_NEVER);

	h->spent += r.spent;
	return (r);
}

/* Runs on grants of grant, or of the next step's cost where that is more. */
static void
run_out(smlm_unit_t *unit, host_t *h, uint32_t grant)
{
	smlm_result_t r;
	uint32_t next = grant;

	do {
		r = run(h, next);
		next = r.needed > grant ? r.needed : grant;
	} while (r.reason == SMLM_RUN_GRANT || r.reason == SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK(unit, r.wake == SMLM_NEVER);
}

static uint64_t
required(void *ctx SMLM_UNUSED, const uint8_t *init SMLM_UNUSED)
{
	return (0);
}

static uint32_t
get_le(const uint8_t *at)
{
	return ((uint32_t)at[0] | (uint32_t)at[1] << 8 |
	    (uint32_t)at[2] << 16 | (uint32_t)at[3] << 24);
}

/*
 * Charges each process with the fuel the trace shows it spent: what passes
 * from the record that gives it the turn to the one that takes it.
 */
static void
read_fuel(smlm_unit_t *unit, const host_t *h, fate_t fates[APPS][CREW_MAX])
{
	static const smlm_trace_limits_t limits = { .bytes = UINT64_MAX,
	    .records = UINT64_MAX, .memory = UINT64_MAX, .fuel = UINT64_MAX,
	    .loads = UINT64_MAX };
	static const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t), .required = required };
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	uint32_t *spender = NULL;
	uint64_t since = 0;
	uint32_t app = 0;

	smlm_trace_reader_init(&r, SMLM_TRACE_MODE_TRACE, h->sink,
	    h->sink_bytes, &limits, &engine);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD) {
		if (spender != NULL)
			*spender += (uint32_t)(rec.fuel - since);
		else
			SMLM_CHECK(unit, rec.fuel == since);
		since = rec.fuel;
		if (rec.kind == SMLM_TRACE_KIND_DISPATCH) {
			app = get_le(rec.payload +
			    SMLM_TRACE_DISPATCH_OWNER_OFFSET);
			spender = &fates[app][get_le(rec.payload +
			    SMLM_TRACE_DISPATCH_WORKER_OFFSET)].spent;
		} else if (rec.kind == SMLM_TRACE_KIND_PASS) {
			spender = &fates[app][get_le(rec.payload +
			    SMLM_TRACE_PASS_WORKER_OFFSET)].spent;
		} else if (rec.kind == SMLM_TRACE_KIND_TURN_END) {
			spender = NULL;
		}
	}
	SMLM_CHECK_EQ(unit, r.status, SMLM_TRACE_STATUS_COMPLETE);
}

/* What became of every process of the crews. */
static void
read_fates(smlm_unit_t *unit, const host_t *h, const crew_t crews[],
    uint32_t count, fate_t fates[APPS][CREW_MAX])
{
	const uint32_t *stack;
	uint32_t words, sum = 0;
	fate_t *f;

	memset(fates, 0, sizeof(fate_t[APPS][CREW_MAX]));
	read_fuel(unit, h, fates);
	for (uint32_t a = 0; a < count; a++) {
		SMLM_CHECK_EQ(unit, smlm_engine_processes(h->e, a),
		    crews[a].count);
		for (uint32_t p = 0; p < crews[a].count; p++) {
			f = &fates[a][p];
			sum += f->spent;
			f->ended = smlm_engine_ended(h->e, a, p, &f->end,
			    &stack);
			SMLM_CHECK(unit, smlm_health_process(h->e,
			    (smlm_app_id_t){ .number = a + 1 }, p,
			    &f->health));
			SMLM_CHECK(unit, (f->health.state ==
			    SMLM_PROCESS_STOPPED) == f->ended);
			if (!f->ended)
				continue;
			f->end.left = smlm_fuel(0);
			words = crews[a].members[p].class.stack_bytes / 4;
			if (words > WORDS_MAX)
				words = WORDS_MAX;
			memcpy(f->stack, stack, words * sizeof(uint32_t));
		}
	}
	SMLM_CHECK_EQ(unit, sum, h->spent);
}

static bool
same_fate(const fate_t *a, const fate_t *b)
{
	return (a->ended && b->ended && a->end.result == b->end.result &&
	    a->end.value == b->end.value && a->spent == b->spent &&
	    memcmp(a->stack, b->stack, sizeof(a->stack)) == 0);
}

/* What each process of crew c does as its app's and its engine's only one. */
static void
alone(smlm_unit_t *unit, const crew_t *c, fate_t want[CREW_MAX])
{
	fate_t fates[APPS][CREW_MAX];
	host_t h;
	crew_t one = *c;

	one.count = 1;
	for (uint32_t i = 0; i < c->count; i++) {
		one.members = &c->members[i];
		host_start(unit, &h, &one, 1, 0);
		run_out(unit, &h, GRANT);
		read_fates(unit, &h, &one, 1, fates);
		SMLM_CHECK(unit, fates[0][0].ended);
		want[i] = fates[0][0];
		host_close(&h);
	}
}

/*
 * Runs the crews beside each other on grants of grant, with a stop from the
 * fuel stop_from of the first run.  Returns whether each process's fate is the
 * one in want; *spent is the fuel they spent.
 */
static bool
beside(smlm_unit_t *unit, const crew_t crews[], uint32_t count,
    fate_t want[APPS][CREW_MAX], uint32_t options, uint32_t grant,
    uint32_t stop_from, uint32_t *spent)
{
	fate_t fates[APPS][CREW_MAX];
	bool same = true;
	host_t h;

	host_start(unit, &h, crews, count, options);
	if (stop_from != NO_STOP) {
		h.stop_from = stop_from;
		(void)run(&h, GRANT);
		h.stop_from = NO_STOP;
	}
	run_out(unit, &h, grant);
	read_fates(unit, &h, crews, count, fates);
	for (uint32_t a = 0; a < count; a++)
		for (uint32_t p = 0; p < crews[a].count; p++)
			same = same && same_fate(&fates[a][p], &want[a][p]);
	*spent = h.spent;
	host_close(&h);
	return (same);
}

/* ------------------------------------------------------------ programs */

/* The functions of the hand-made program. */
typedef enum {
	CHURN,		/* builds strings, which collections move, and reads them */
	GROW,		/* builds ever longer strings until the heap is full */
	SPIN,		/* sums, with a step of a higher price each round */
	BREAK,		/* divides by zero */
	COUNT,		/* sums on steps of the least price, and halts */
	WEIGH,		/* SPIN, but halts */
	FUNCTIONS,
} function_t;

#define	FRAME		10
#define	CHURN_ROUNDS	6
#define	SPIN_ROUNDS	90
/* The zero bits of a string of CHURN, more than one step appends. */
#define	ZEROS		800

typedef struct {
	smlm_asm_t	code;
	uint8_t		table[4 * FUNCTIONS];
	uint8_t		maps[8 * MAPS_MAX];
	uint32_t	map_count, functions;
} program_t;

static void
put_le(uint8_t *at, uint32_t value)
{
	for (int i = 0; i < 4; i++)
		at[i] = (uint8_t)(value >> 8 * i);
}

static uint32_t
image_field(smlm_image_word_field_t f, uint32_t value)
{
	smlm_image_word_field_info_t info = { .shift = 0 };

	(void)smlm_image_word_field_lookup(f, &info);
	return (value << info.shift);
}

/* The next instruction is a collection point whose live slots are roots. */
static void
emit_map(program_t *p, uint32_t roots)
{
	if (p->map_count == MAPS_MAX)
		abort();
	put_le(p->maps + 8 * p->map_count,
	    image_field(SMLM_IMAGE_WORD_FIELD_MAP_PC,
	    smlm_asm_next_pc(&p->code)) |
	    image_field(SMLM_IMAGE_WORD_FIELD_MAP_WINDOW, 0));
	put_le(p->maps + 8 * p->map_count + 4, roots);
	p->map_count++;
}

static void
begin_function(program_t *p)
{
	put_le(p->table + 4 * p->functions,
	    image_field(SMLM_IMAGE_WORD_FIELD_ENTRY,
	    smlm_asm_next_pc(&p->code)) |
	    image_field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, FRAME - 1));
	p->functions++;
}

/*
 * Reads the 32 bits at the view that begins at slot from into to and adds
 * them to the sum in r2.
 */
static void
emit_read(program_t *p, uint32_t to, uint32_t from)
{
	smlm_op_ldw(&p->code, to, from, 32, 0);
	smlm_op_add(&p->code, 2, to);
}

/*
 * A function that sums the numbers from rounds down to 1, as f says: BREAK
 * divides by zero in its first round, and COUNT and WEIGH halt.
 */
static void
emit_sum(program_t *p, function_t f, uint32_t rounds)
{
	smlm_label_t loop;

	begin_function(p);
	smlm_op_li(&p->code, 0, rounds);
	smlm_op_li(&p->code, 1, 1);
	smlm_op_li(&p->code, 2, 0);
	smlm_op_li(&p->code, 3, f == BREAK ? 0 : 1);
	loop = smlm_asm_here(&p->code);
	smlm_op_add(&p->code, 2, 0);
	if (f != COUNT)
		smlm_op_divu(&p->code, 2, 3);
	smlm_op_sub(&p->code, 0, 1);
	smlm_op_jnz(&p->code, 0, loop);
	if (f == COUNT || f == WEIGH)
		smlm_op_halt(&p->code, 2);
	else
		smlm_op_ret(&p->code, 2, 1);
}

/*
 * CHURN: for r0 from its rounds down, a string of r0 and ZEROS zero bits, and
 * with that one live a string of r0 alone; then the sum of both numbers read
 * back.  GROW: strings of zeros of 32 bits, 64, and so on.
 */
static program_t *
program(void)
{
	program_t *p = smlm_unit_alloc(sizeof(*p));
	smlm_label_t loop;

	begin_function(p);		/* CHURN */
	smlm_op_li(&p->code, 0, CHURN_ROUNDS);
	smlm_op_li(&p->code, 1, 1);
	smlm_op_li(&p->code, 2, 0);
	loop = smlm_asm_here(&p->code);
	smlm_op_li(&p->code, 3, 32 + ZEROS);
	emit_map(p, 0);
	smlm_op_build(&p->code, 3, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
	smlm_op_put(&p->code, 0, 31);
	smlm_op_li(&p->code, 3, ZEROS);
	smlm_op_putz(&p->code, 3);
	smlm_op_seal(&p->code, 4);
	smlm_op_li(&p->code, 3, 32);
	emit_map(p, 1u << 4);
	smlm_op_build(&p->code, 3, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
	smlm_op_put(&p->code, 0, 31);
	smlm_op_seal(&p->code, 7);
	emit_read(p, 3, 4);
	emit_read(p, 3, 7);
	smlm_op_sub(&p->code, 0, 1);
	smlm_op_jnz(&p->code, 0, loop);
	smlm_op_ret(&p->code, 2, 1);

	begin_function(p);		/* GROW */
	smlm_op_li(&p->code, 3, 32);
	loop = smlm_asm_here(&p->code);
	emit_map(p, 0);
	smlm_op_build(&p->code, 3, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
	smlm_op_putz(&p->code, 3);
	smlm_op_seal(&p->code, 4);
	smlm_op_add(&p->code, 3, 3);
	smlm_op_jmp(&p->code, loop);

	for (uint32_t f = SPIN; f < FUNCTIONS; f++)
		emit_sum(p, (function_t)f, SPIN_ROUNDS);
	return (p);
}

/* The crew of count members over program p. */
static crew_t
crew_of(program_t *p, const member_t *members, uint32_t count)
{
	return ((crew_t){ .role = SMLM_ISA_ROLE_TEST, .members = members,
	    .count = count, .sections = {
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.code = p->code.bytes,
		.code_bytes = smlm_asm_finish(&p->code),
		.table = p->table, .table_bytes = 4 * p->functions,
		.root_maps = p->maps, .root_maps_bytes = 8 * p->map_count,
	    } });
}

/* The words of heap in which CHURN runs to its end. */
#define	CHURN_HEAP	48

#define	MEMBER(function, heap_words, where)				\
	{ .class = { .entry = (function), .stack_bytes = 4 * FRAME,	\
	    .heap_space_bytes = 4 * (heap_words) }, .memory = (where) }

/* Processes that fault, fill their heaps and end, beside others that go on. */
static const member_t mixed[] = {
	MEMBER(CHURN, CHURN_HEAP, SMLM_MEMORY_FAST),
	MEMBER(GROW, CHURN_HEAP, SMLM_MEMORY_FAST),
	MEMBER(SPIN, 1, SMLM_MEMORY_NORMAL),
	MEMBER(BREAK, 1, SMLM_MEMORY_NORMAL),
	MEMBER(CHURN, CHURN_HEAP + 1, SMLM_MEMORY_NORMAL),
};
static const member_t others[] = {
	MEMBER(CHURN, CHURN_HEAP, SMLM_MEMORY_NORMAL),
	MEMBER(BREAK, 1, SMLM_MEMORY_FAST),
};
#define	COUNT_OF(array)	(sizeof(array) / sizeof((array)[0]))

/* --------------------------------------------------------------- cases */

/*
 * Runs of blocks of every size lie apart, in order and aligned, behind the
 * tables, and so do the blocks of each; and a layout whose size passes the
 * target's is refused whole, one block or many making it.
 */
static void
test_layout(smlm_unit_t *unit)
{
	size_t end[2], *past;
	smlm_app_layout_t l, before;
	smlm_block_run_t run;

	for (uint32_t slots = 0; slots < 70; slots++) {
		SMLM_CHECK(unit, smlm_app_layout(4, slots, slots / 2, slots,
		    slots * sizeof(smlm_restarts_t), &l));
		SMLM_CHECK(unit, l.peers_at % SMLM_ARENA_ALIGN == 0 &&
		    l.peers_at >= 4 && l.fast == 0);
		SMLM_CHECK(unit, l.slots_at >= l.peers_at +
		    sizeof(smlm_peers_t) &&
		    l.slots_at % alignof(smlm_process_slot_t) == 0);
		SMLM_CHECK(unit, l.ready_at >= l.slots_at +
		    slots * sizeof(smlm_process_slot_t));
		SMLM_CHECK(unit, l.normal >= l.ready_at +
		    (size_t)smlm_sched_ready_words(slots) * sizeof(uint32_t));
		SMLM_CHECK(unit, l.timers_at % alignof(uint64_t) == 0 &&
		    l.timers_at >= l.services_at +
		    slots / 2 * sizeof(uint32_t));
		SMLM_CHECK(unit, l.restarts_at % alignof(smlm_restarts_t) == 0 &&
		    l.restarts_at >= l.timers_at + slots * SMLM_DUE_TIME_BYTES &&
		    l.normal == l.restarts_at + slots * sizeof(smlm_restarts_t));
	}
	end[0] = l.normal;
	end[1] = 0;
	for (size_t i = 0; i < 64; i++) {
		size_t bytes = 200 + 4 * (i % 7);
		uint32_t slots = 1 + (uint32_t)i % 5;
		bool fast = i % 3 == 0;

		past = &end[fast];
		SMLM_CHECK(unit, smlm_app_layout_class(&l, fast ?
		    SMLM_MEMORY_FAST : SMLM_MEMORY_NORMAL, bytes, slots,
		    &run));
		SMLM_CHECK(unit, run.at % SMLM_ARENA_ALIGN == 0 &&
		    run.stride % SMLM_ARENA_ALIGN == 0);
		SMLM_CHECK(unit, run.stride >= bytes &&
		    run.stride - bytes < SMLM_ARENA_ALIGN);
		SMLM_CHECK(unit, run.at >= *past &&
		    run.at - *past < SMLM_ARENA_ALIGN);
		*past = run.at + slots * run.stride;
		SMLM_CHECK(unit, (fast ? l.fast : l.normal) == *past);
	}
	before = l;
	run.at = 1;
	SMLM_CHECK(unit, !smlm_app_layout_class(&l, SMLM_MEMORY_NORMAL,
	    SIZE_MAX - 8, 1, &run));
	SMLM_CHECK(unit, !smlm_app_layout_class(&l, SMLM_MEMORY_NORMAL,
	    SIZE_MAX, 1, &run));
	SMLM_CHECK(unit, !smlm_app_layout_class(&l, SMLM_MEMORY_FAST,
	    SIZE_MAX / 2 + 1, 2, &run));
	SMLM_CHECK(unit, run.at == 1 && memcmp(&l, &before, sizeof(l)) == 0);
	SMLM_CHECK(unit, !smlm_app_layout(SIZE_MAX - 2, 1, 0, 0, 0, &l));
	SMLM_CHECK(unit, memcmp(&l, &before, sizeof(l)) == 0);
}

/* Whether end, stack and, but for the cleanup, fuel are spec/isa's of v. */
static bool
as_specified(const smlm_process_vector_t *v, const fate_t *f)
{
	const smlm_vector_point_t *last = &v->points[v->point_count - 1];
	const size_t words = last->word_count < WORDS_MAX ? last->word_count :
	    WORDS_MAX;

	if (!f->ended || f->spent != last->spent + CLEANUP_ALONE ||
	    memcmp(f->stack, last->words, words * sizeof(uint32_t)) != 0)
		return (false);
	return (f->end.result == SMLM_ISA_RESULT_FAULTED ?
	    f->end.fault == v->fault : v->fault == 0 &&
	    f->end.value == v->value);
}

/* Whether a class can state the process of v, and the test read it whole. */
static bool
can_join(const smlm_process_vector_t *v)
{
	return (v->points[v->point_count - 1].status !=
	    SMLM_ISA_STATUS_READY && v->stack_words <= WORDS_MAX &&
	    v->scratch <= 1024 && v->scratch % 4 == 0);
}

/*
 * The processes that spec/isa runs on one program, as the processes of one
 * app, in both memories: each ends as the specification says, with the stack
 * and on the fuel it says, at every size of grant and in single steps.
 */
static void
test_specified_processes(smlm_unit_t *unit)
{
	const smlm_process_vector_t *const all = smlm_process_vectors, *v;
	const smlm_process_vector_t *joined[CREW_MAX];
	const size_t total = COUNT_OF(smlm_process_vectors);
	static const uint32_t grants[] = { 1, 7, 40, GRANT };
	fate_t fates[APPS][CREW_MAX];
	member_t members[CREW_MAX];
	uint32_t crews = 0;
	host_t h;

	for (size_t i = 0; i < total; i++) {
		crew_t c = { .members = members };

		v = &all[i];
		if (i > 0 && all[i - 1].program == v->program)
			continue;
		for (size_t j = i; j < total && all[j].program == v->program &&
		    c.count < CREW_MAX; j++) {
			if (!can_join(&all[j]))
				continue;
			joined[c.count] = &all[j];
			members[c.count] = (member_t){ .class = {
			    .entry = all[j].entry,
			    .stack_bytes = 4 * all[j].stack_words,
			    .heap_space_bytes = 4,
			    .scratch_bytes = all[j].scratch },
			    .memory = c.count % 2 == 0 ? SMLM_MEMORY_FAST :
			    SMLM_MEMORY_NORMAL };
			c.count++;
		}
		if (c.count < 2)
			continue;
		crews++;
		c.role = v->program->role;
		c.sections = (smlm_sections_t){
			.quotas = smlm_least_quotas,
			.quotas_bytes = sizeof(smlm_least_quotas),
			.code = v->program->code,
			.code_bytes = v->program->code_bytes,
			.table = v->program->table,
			.table_bytes = v->program->table_bytes,
			.shapes = v->program->shapes,
			.shapes_bytes = v->program->shapes_bytes,
			.constants = v->program->constants,
			.constants_bytes = v->program->constants_bytes,
			.root_maps = v->program->root_maps,
			.root_maps_bytes = v->program->root_maps_bytes,
		};
		for (size_t g = 0; g < 2 * COUNT_OF(grants); g++) {
			host_start(unit, &h, &c, 1, g % 2 == 0 ? 0 :
			    SMLM_OPTION_SINGLE_STEP);
			run_out(unit, &h, grants[g / 2]);
			read_fates(unit, &h, &c, 1, fates);
			for (uint32_t p = 0; p < c.count; p++)
				SMLM_CHECK(unit, as_specified(joined[p],
				    &fates[0][p]));
			host_close(&h);
		}
	}
	SMLM_CHECK(unit, crews >= 8);
}

/*
 * A process that faults, one that fills its heap and one that returns end
 * beside others of their app and of another, which go on to what each does
 * alone; so at every size of grant, and with a stop after every fuel count.
 */
static void
test_each_as_alone(smlm_unit_t *unit)
{
	program_t *p = program();
	const crew_t crews[APPS] = { crew_of(p, mixed, COUNT_OF(mixed)),
	    crew_of(p, others, COUNT_OF(others)) };
	fate_t want[APPS][CREW_MAX];
	uint32_t spent, total;

	for (uint32_t a = 0; a < APPS; a++)
		alone(unit, &crews[a], want[a]);
	SMLM_CHECK(unit, want[0][0].end.result == SMLM_ISA_RESULT_RETURNED &&
	    want[0][0].stack[0] == CHURN_ROUNDS * (CHURN_ROUNDS + 1));
	SMLM_CHECK(unit, want[0][1].end.result == SMLM_ISA_RESULT_FAULTED &&
	    want[0][1].end.fault == SMLM_ISA_FAULT_HEAP_LIMIT);
	SMLM_CHECK(unit, want[0][2].end.result == SMLM_ISA_RESULT_RETURNED &&
	    want[0][2].stack[0] == SPIN_ROUNDS * (SPIN_ROUNDS + 1) / 2);
	SMLM_CHECK(unit, want[0][3].end.result == SMLM_ISA_RESULT_FAULTED &&
	    want[0][3].end.fault != SMLM_ISA_FAULT_HEAP_LIMIT);
	/* What a host is told of them: the fault, and the DIVU that made it. */
	SMLM_CHECK_EQ(unit, want[0][0].health.end, SMLM_END_RETURNED);
	SMLM_CHECK(unit, want[0][0].health.fault == NULL);
	SMLM_CHECK(unit, strcmp(want[0][1].health.fault, "heap_limit") == 0);
	SMLM_CHECK(unit, strcmp(want[0][3].health.fault,
	    "divide_by_zero") == 0);
	SMLM_CHECK_EQ(unit, crews[0].sections.code[want[0][3].health.fault_at],
	    SMLM_ISA_OPCODE_DIVU);

	SMLM_CHECK(unit, beside(unit, crews, 1, want, 0, GRANT, NO_STOP,
	    &spent));
	SMLM_CHECK(unit, beside(unit, crews, APPS, want, 0, GRANT, NO_STOP,
	    &total));
	for (uint32_t grant = 1; grant <= 64; grant++) {
		SMLM_CHECK(unit, beside(unit, crews, APPS, want, 0, grant,
		    NO_STOP, &spent));
		SMLM_CHECK(unit, beside(unit, crews, APPS, want,
		    SMLM_OPTION_SINGLE_STEP, grant, NO_STOP, &spent));
	}
	for (uint32_t stop = 0; stop < total; stop += STRIDE) {
		SMLM_CHECK(unit, beside(unit, crews, APPS, want, 0, GRANT,
		    stop, &spent));
		SMLM_CHECK(unit, beside(unit, crews, APPS, want,
		    SMLM_OPTION_SINGLE_STEP, GRANT, stop, &spent));
	}
	free(p);
}

/*
 * Heaps of every size from the least, the blocks in FAST, which they fill to
 * its last byte: a process either does what it does in an ample heap, on
 * whatever fuel its collections take, or ends for want of heap, and the one
 * beside it is as it is alone.
 */
static void
test_block_limits(smlm_unit_t *unit)
{
	program_t *p = program();
	uint32_t full = 0, spent;

	for (uint32_t heap = 1; heap <= CHURN_HEAP; heap++) {
		const member_t pair[] = {
			MEMBER(CHURN, heap, SMLM_MEMORY_FAST),
			MEMBER(CHURN, CHURN_HEAP, SMLM_MEMORY_FAST),
			MEMBER(CHURN, heap, SMLM_MEMORY_FAST),
		};
		const crew_t c = crew_of(p, pair, COUNT_OF(pair));
		fate_t want[APPS][CREW_MAX];

		alone(unit, &c, want[0]);
		SMLM_CHECK(unit, beside(unit, &c, 1, want, 0, GRANT, NO_STOP,
		    &spent));
		if (want[0][0].end.result == SMLM_ISA_RESULT_FAULTED) {
			SMLM_CHECK_EQ(unit, want[0][0].end.fault,
			    SMLM_ISA_FAULT_HEAP_LIMIT);
			full++;
		} else {
			SMLM_CHECK_EQ(unit, want[0][0].stack[0],
			    want[0][1].stack[0]);
		}
	}
	SMLM_CHECK(unit, full > 0 && full < CHURN_HEAP);
	free(p);
}

/*
 * An app whose project file states no figure: one class of the sizes that a
 * build writes, with a mailbox, timers and a service.  What it takes of an
 * arena is within the share of one app of four.
 */
static void
test_default_class(smlm_unit_t *unit)
{
	const uint32_t share = 18944;
	const smlm_class_t class = {
		.stack_bytes = SMLM_BUDGET_DEFAULT_STACK_BYTES,
		.heap_space_bytes = SMLM_BUDGET_DEFAULT_HEAP_SPACE_BYTES,
		.scratch_bytes = SMLM_BUDGET_DEFAULT_SCRATCH_BYTES,
		.mailbox = 1,
		.mailbox_bytes = SMLM_BUDGET_DEFAULT_MAILBOX_BYTES,
		.registrations = SMLM_BUDGET_DEFAULT_REGISTRATIONS,
	};
	smlm_process_block_t block;
	smlm_block_run_t run;
	smlm_app_layout_t l;

	SMLM_CHECK(unit, smlm_process_block(&class,
	    SMLM_BUDGET_DEFAULT_MAX_MESSAGE_BYTES, &block));
	SMLM_CHECK(unit, smlm_app_layout(0, SMLM_BUDGET_DEFAULT_START, 1,
	    class.registrations + 1, 0, &l));
	SMLM_CHECK(unit, smlm_app_layout_class(&l, SMLM_MEMORY_NORMAL,
	    block.bytes, SMLM_BUDGET_DEFAULT_START, &run));
	SMLM_CHECK(unit, l.normal <= share);
}

/*
 * A load whose blocks one arena is a unit short of, FAST with an arena of its
 * own or in NORMAL's, or NORMAL, and one that fails with every process
 * started, leave every byte of the engine's tables as it was, and the next
 * load finds the whole share.
 */
static void
test_refused_load(smlm_unit_t *unit)
{
	program_t *p = program();
	const crew_t good = crew_of(p, mixed, COUNT_OF(mixed));
	const smlm_config_t exact = config_of(&good, 1, 0);
	crew_t bad = good;
	uint8_t *tables;
	smlm_layout_t layout;
	host_t h;

	bad.fail = SMLM_ERR_IMAGE;
	for (uint32_t i = 0; i < 6; i++) {
		const uint32_t shorter = i / 2;
		smlm_config_t cfg = exact;

		if (shorter == 1)
			cfg.fast_bytes -= SMLM_ARENA_ALIGN;
		if (shorter == 2)
			cfg.normal_bytes -= SMLM_ARENA_ALIGN;
		SMLM_CHECK(unit, smlm_engine_layout(&cfg, SIZE_MAX, &layout));
		tables = smlm_unit_alloc(layout.tables_end);
		host_open(unit, &h, cfg, i % 2 == 0);
		memcpy(tables, h.normal, layout.tables_end);
		SMLM_CHECK_EQ(unit, load(&h, shorter == 0 ? &bad : &good),
		    shorter == 0 ? SMLM_ERR_IMAGE : SMLM_ERR_MEMORY);
		SMLM_CHECK(unit, memcmp(tables, h.normal,
		    layout.tables_end) == 0);
		SMLM_CHECK_EQ(unit, smlm_engine_processes(h.e, 0), 0);
		if (shorter == 0) {
			SMLM_CHECK_EQ(unit, load(&h, &good), SMLM_OK);
			SMLM_CHECK_EQ(unit, smlm_engine_processes(h.e, 0),
			    good.count);
		}
		SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
		run_out(unit, &h, GRANT);
		SMLM_CHECK(unit, (h.spent != 0) == (shorter == 0));
		host_close(&h);
		free(tables);
	}
	free(p);
}

#ifdef SMLM_SHORT_TURNS
/* An app's columns of a state of spec/sched, as the engine's books are. */
typedef struct {
	uint32_t	d, a, m, k, l, q;
} columns_t;

static int
compare_states(const void *a, const void *b)
{
	const smlm_sched_state_t *x = a, *y = b;
	const uint32_t fx[] = { x->ph, x->me, x->dx, x->ax, x->mx, x->kx,
	    x->lx, x->qx, x->dy, x->ay, x->my, x->ky, x->ly, x->qy, x->px,
	    x->cr, x->ex };
	const uint32_t fy[] = { y->ph, y->me, y->dx, y->ax, y->mx, y->kx,
	    y->lx, y->qx, y->dy, y->ay, y->my, y->ky, y->ly, y->qy, y->px,
	    y->cr, y->ex };

	for (size_t i = 0; i < COUNT_OF(fx); i++)
		if (fx[i] != fy[i])
			return (fx[i] < fy[i] ? -1 : 1);
	return (0);
}

/*
 * The books of app: a slot is ready until its process has ended and is cleaned
 * up, by the engine's own account of the ends, and last is the slot of the app's last
 * step.  Without a cap the allowance is the turn.
 */
static columns_t
columns_of(const host_t *h, uint32_t app, uint32_t last)
{
	const smlm_sched_t *s = smlm_engine_scheduler(h->e);
	const smlm_process_slot_t *slots;
	columns_t c = { .d = s->apps[app].deficit, .a = s->config.quantum,
	    .k = s->apps[app].slots.cursor, .l = last,
	    .q = s->config.quantum };

	if (smlm_engine_peers(h->e, app) == NULL)
		return (c);
	slots = smlm_engine_peers(h->e, app)->slots;
	for (uint32_t p = 0; p < smlm_engine_processes(h->e, app); p++)
		if (slots[p].process != NULL || slots[p].cleanup != 0)
			c.m |= 1u << p;
	return (c);
}

/*
 * Whether the engine's books are a state of the case, between two steps of a
 * turn or, with none in flight, before the next dispatch.
 */
static bool
is_state(const host_t *h, const smlm_sched_case_t *c, const uint32_t last[2])
{
	const smlm_sched_t *s = smlm_engine_scheduler(h->e);
	const bool turn = s->phase != SMLM_SCHED_NONE;
	const uint32_t me = turn ? s->turn.worker.app : s->ring;
	const columns_t x = columns_of(h, me, last[me]);
	const columns_t y = columns_of(h, 1 - me, last[1 - me]);
	const smlm_sched_state_t state = {
		.ph = turn ? SMLM_SCHED_RUN : SMLM_SCHED_PICK, .me = me,
		.dx = x.d, .ax = x.a, .mx = x.m, .kx = x.k, .lx = x.l, .qx = x.q,
		.dy = y.d, .ay = y.a, .my = y.m, .ky = y.k, .ly = y.l, .qy = y.q,
		.px = turn ? s->turn.worker.index : 0,
		.cr = turn ? s->turn.credit : 0,
	};

	return (bsearch(&state, c->states, c->state_count, sizeof(state),
	    compare_states) != NULL);
}

/* The app and slot whose process spent the last run's fuel, from the trace. */
static bool
last_spender(smlm_unit_t *unit, const host_t *h,
    fate_t before[APPS][CREW_MAX], uint32_t last[2])
{
	fate_t after[APPS][CREW_MAX] = { 0 };
	uint32_t found = 0;

	read_fuel(unit, h, after);
	for (uint32_t a = 0; a < APPS; a++)
		for (uint32_t p = 0; p < CREW_MAX; p++)
			if (after[a][p].spent != before[a][p].spent) {
				last[a] = p;
				found++;
			}
	memcpy(before, after, sizeof(after));
	return (found == 1);
}

/*
 * Processes that the interpreter runs, on a grant of one step at a time under
 * a case of spec/sched: after every step the engine's books are one of the
 * states the case's model reaches, whichever of them have ended.
 */
static void
replay(smlm_unit_t *unit, const char *name, const crew_t crews[],
    uint32_t count)
{
	const smlm_sched_case_t *c = NULL;
	uint32_t last[2] = { crews[0].count - 1, count == 2 ?
	    crews[1].count - 1 : 0 };
	fate_t before[APPS][CREW_MAX] = { 0 };
	smlm_config_t cfg;
	smlm_result_t r;
	host_t h;

	for (size_t i = 0; i < COUNT_OF(smlm_sched_cases); i++)
		if (strcmp(smlm_sched_cases[i].name, name) == 0)
			c = &smlm_sched_cases[i];
	if (c == NULL)
		abort();
	/* A case has two apps: without a second crew, its slot is empty. */
	cfg = config_of(crews, count, 0);
	cfg.apps = APPS;
	host_open(unit, &h, cfg, true);
	for (uint32_t i = 0; i < count; i++)
		SMLM_CHECK_EQ(unit, load(&h, &crews[i]), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h.e), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_scheduler(h.e)->config.quantum,
	    c->quantum);
	r = run(&h, 0);
	while (r.reason == SMLM_RUN_GRANT) {
		SMLM_CHECK(unit, is_state(&h, c, last));
		r = run(&h, r.needed);
		SMLM_CHECK(unit, last_spender(unit, &h, before, last));
	}
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	host_close(&h);
}

/*
 * An app of three processes beside an app of one, on steps of one price, and
 * an app of two alone, on steps of two: each process sums its own count of
 * rounds and halts, so that every order of their ends comes up.
 */
static void
test_replay(smlm_unit_t *unit)
{
	static const uint32_t rounds[][4] = {
		{ 1, 1, 1, 1 }, { 1, 30, 9, 12 }, { 12, 1, 30, 7 },
		{ 30, 20, 1, 40 }, { 9, 10, 11, 1 }, { 40, 3, 21, 2 },
	};
	const member_t members[] = {
		MEMBER(0, 1, SMLM_MEMORY_FAST),
		MEMBER(1, 1, SMLM_MEMORY_NORMAL),
		MEMBER(2, 1, SMLM_MEMORY_FAST),
		MEMBER(3, 1, SMLM_MEMORY_NORMAL),
	};

	for (size_t i = 0; i < COUNT_OF(rounds); i++) {
		program_t *count = smlm_unit_alloc(sizeof(*count));
		program_t *weigh = smlm_unit_alloc(sizeof(*weigh));
		crew_t apart[APPS], pair;

		for (uint32_t f = 0; f < 4; f++) {
			emit_sum(count, COUNT, rounds[i][f]);
			emit_sum(weigh, WEIGH, rounds[i][f]);
		}
		apart[0] = crew_of(count, members, 3);
		apart[1] = crew_of(count, &members[3], 1);
		pair = crew_of(weigh, members, 2);
		replay(unit, "uncapped_two_apps", apart, 2);
		replay(unit, "uncapped_remainder", &pair, 1);
		free(count);
		free(weigh);
	}
}
#endif

static const smlm_unit_case_t cases[] = {
#ifdef SMLM_SHORT_TURNS
	SMLM_UNIT_CASE(test_replay),
#endif
	SMLM_UNIT_CASE(test_layout),
	SMLM_UNIT_CASE(test_specified_processes),
	SMLM_UNIT_CASE(test_each_as_alone),
	SMLM_UNIT_CASE(test_block_limits),
	SMLM_UNIT_CASE(test_default_class),
	SMLM_UNIT_CASE(test_refused_load),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT_OF(cases), argc, argv));
}
