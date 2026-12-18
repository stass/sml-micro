/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine core (design sections 11 and 14): the checks of smlm_init()
 * on what the host passes, the placement of the engine in its arenas, the
 * funnel through which a load reserves, smlm_start(), and smlm_run(),
 * which drives the scheduler (sched.h) over the started processes.
 *
 * Everything the host passes is checked before anything is written: each
 * check is a pure function of the arguments that returns its refusal, and
 * smlm_init() writes the engine only once all have passed, from copies
 * of the host's structures that it checked.  Sizes are
 * computed with checked arithmetic against the largest size of the target,
 * so nothing wraps on a 32-bit target either.
 *
 * A run is the scheduler's loop (smlm_sched_run) with the engine as its
 * environment: the observation reads the port's clock and maps it to the
 * period, the poll reads the stop flag and the run's other reasons to
 * return, and the worker call is the interpreter on the slot's process,
 * whose answer is checked against the scheduler's contract before the
 * scheduler sees it.  The decisions are the scheduler's; this file applies
 * them and is the edge where the clock, the alarm and the stop flag are
 * read and written.
 *
 * This build is a stopgap behind the interfaces of sections 11 and 14
 * (plan item M2.4c): an app has at most one process, from a test
 * descriptor (engine.h), with weight 1 and no cap, since gate G8a decides
 * what an image's processes and an app's policy are; an ended process has
 * no cleanup, so its end is its slot's last unit; nothing makes mandatory
 * work and no service source exists, because no scope or halt does and
 * gate G8b decides how a queue is served.  Each queue has its ring
 * (ring.h), into which smlm_post_isr() posts and whose published records
 * every observation admits, in queue order; nothing in this build takes
 * them, so a ring takes queue_records posts and then counts losses.
 */

#include <stdatomic.h>
#include <stdckdint.h>
#include <stdint.h>

#include "defs.h"
#include "engine.h"
#include "interp.h"
#include "sched.h"
#include "smlmicro.h"
#include "smlm_isa.h"

/* The last clock value; a reading at or above it ends the engine's time. */
#define CLOCK_END	(((uint64_t)1 << 62) - 1)

/* The memory classes, which index the engine's spaces less 1. */
#define CLASSES		3

/* The bounds of a port's tick rate. */
#define TICK_HZ_MIN	1000u
#define TICK_HZ_MAX	1000000000u

#define OPTIONS		(SMLM_OPTION_SINGLE_STEP | SMLM_OPTION_NO_BLOCK_CHARGING)

typedef struct smlm_app_slot smlm_app_slot_t;
typedef struct smlm_space smlm_space_t;

/*
 * An app slot.  A zeroed slot holds no app; smlm_engine_load() fills one,
 * and smlm_start() activates it with the rest.  The scheduler's books of the
 * app are in the engine's books table at the same index; ready is the one
 * word of its rotation over its one process slot.
 */
struct smlm_app_slot {
	const smlm_code_t	*code;
	smlm_process_t		*process;	/* NULL: the app has none */
	const uint32_t		*stack;		/* the process's */
	bool			 ended;		/* its process has ended, by end */
	smlm_call_t		 end;
	uint32_t		 ready;
};

/* One arena as the engine takes from it: bytes [0, used) are taken. */
struct smlm_space {
	uint8_t		*base;
	size_t		 bytes;
	size_t		 used;
};

/*
 * An engine.  It sits at the base of its NORMAL arena, and all its state
 * is here or in its arenas.
 */
struct smlm_engine {
	smlm_config_t		 config;
	smlm_port_t		 port;
	/* The arenas by class less 1; one the host did not pass is empty. */
	smlm_space_t		 arenas[CLASSES];
	/*
	 * What each class, by class less 1, has left of its share of the
	 * configuration, exactly as configured: the padding that rounds an
	 * arena up is not room.  smlm_init() checked that each arena holds
	 * the shares of the classes it holds rounded up, and a load takes no
	 * more than these, so no space's used passes its bytes.
	 */
	size_t			 room[CLASSES];
	smlm_app_slot_t		*apps;
	/* The rings of the config.queues queues, ring_bytes apart. */
	uint8_t			*rings;
	size_t			 ring_bytes;
	/* The scheduler over the apps, whose books are a table in NORMAL. */
	smlm_sched_t		 sched;
	/* No service source exists in this build: the rotation is empty. */
	smlm_sched_service_t	 service;
	/* The largest clock reading so far, at most CLOCK_END. */
	uint64_t		 clock;
	/* smlm_start() has activated the apps; no load follows. */
	bool			 started;
	/* Nonzero: return to the host.  Set from any context. */
	_Atomic uint32_t	 stop;
};

static_assert(alignof(smlm_engine_t) <= SMLM_ARENA_ALIGN,
    "the engine sits at an arena's base");
static_assert(alignof(smlm_app_slot_t) <= SMLM_ARENA_ALIGN,
    "the app table follows the engine at an aligned offset");
static_assert(alignof(smlm_sched_app_t) <= SMLM_ARENA_ALIGN,
    "the books follow the app table at an aligned offset");
static_assert(__atomic_always_lock_free(sizeof(uint32_t), 0),
    "an interrupt handler stores the stop flag");

/* An address range [start, end) of the host's. */
typedef struct {
	uintptr_t	start;
	uintptr_t	end;
} range_t;

static bool		 grow(uint64_t *acc, uint64_t bytes, uint64_t limit);
static smlm_err		 check_config(const smlm_config_t *cfg,
    smlm_engine_t **out, smlm_layout_t *layout);
static smlm_err		 check_port(const smlm_port_t *port);
static smlm_err		 classify(const smlm_arena_t arenas[], size_t count,
    const smlm_config_t *cfg, const smlm_arena_t *by_class[CLASSES]);
static smlm_err		 check_align(const smlm_arena_t *by_class[CLASSES]);
static smlm_err		 check_overlap(const smlm_arena_t *by_class[CLASSES],
    const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
    const smlm_port_t *port, const void *ctx, smlm_engine_t **out);
static smlm_err		 check_size(const smlm_arena_t *by_class[CLASSES],
    const smlm_layout_t *layout);
static bool		 shares_byte(range_t a, range_t b);
static range_t		 object_range(const void *object, size_t bytes);
static void		 init_sched(smlm_engine_t *e, smlm_sched_app_t *books);

/*
 * Adds bytes, rounded up to SMLM_ARENA_ALIGN, to *acc; false, leaving *acc
 * alone, when the sum passes limit.
 */
static bool
grow(uint64_t *acc, uint64_t bytes, uint64_t limit)
{
	uint64_t rounded, sum;

	if (ckd_add(&rounded, bytes, (uint64_t)SMLM_ARENA_ALIGN - 1))
		return (false);
	rounded &= ~((uint64_t)SMLM_ARENA_ALIGN - 1);
	if (ckd_add(&sum, *acc, rounded) || sum > limit)
		return (false);
	*acc = sum;
	return (true);
}

bool
smlm_engine_layout(const smlm_config_t *cfg, size_t limit, smlm_layout_t *out)
{
	uint64_t apps_at, books, books_at, dma, fast, normal, normal_and_fast;
	uint64_t ring_bytes, rings, rings_at, table, tables_end;

	apps_at = 0;
	fast = 0;
	dma = 0;
	if (!grow(&apps_at, sizeof(smlm_engine_t), limit))
		return (false);
	if (ckd_mul(&table, (uint64_t)cfg->apps, sizeof(smlm_app_slot_t)))
		return (false);
	tables_end = apps_at;
	if (!grow(&tables_end, table, limit))
		return (false);
	if (ckd_mul(&books, (uint64_t)cfg->apps, sizeof(smlm_sched_app_t)))
		return (false);
	books_at = tables_end;
	if (!grow(&tables_end, books, limit))
		return (false);
	ring_bytes = 0;
	if (cfg->queues != 0)
		ring_bytes = smlm_ring_bytes(cfg->queue_records);
	if (ckd_mul(&rings, (uint64_t)cfg->queues, ring_bytes))
		return (false);
	rings_at = tables_end;
	if (!grow(&tables_end, rings, limit))
		return (false);
	normal = tables_end;
	if (!grow(&normal, cfg->normal_bytes, limit) ||
	    !grow(&fast, cfg->fast_bytes, limit) ||
	    !grow(&dma, cfg->dma_bytes, limit))
		return (false);
	normal_and_fast = normal;
	if (!grow(&normal_and_fast, fast, limit))
		return (false);
	*out = (smlm_layout_t){
		.apps_at = (size_t)apps_at,
		.books_at = (size_t)books_at,
		.rings_at = (size_t)rings_at,
		.ring_bytes = (size_t)ring_bytes,
		.tables_end = (size_t)tables_end,
		.fast = (size_t)fast,
		.normal = (size_t)normal,
		.normal_and_fast = (size_t)normal_and_fast,
		.dma = (size_t)dma,
	};
	return (true);
}

size_t
smlm_required(const smlm_config_t *cfg, smlm_memory_class cls)
{
	smlm_layout_t layout;

	if (cfg == NULL || !smlm_engine_layout(cfg, SIZE_MAX, &layout))
		return (SIZE_MAX);
	switch (cls) {
	case SMLM_MEMORY_FAST:
		return (layout.fast);
	case SMLM_MEMORY_NORMAL:
		return (layout.normal);
	case SMLM_MEMORY_DMA:
		return (layout.dma);
	default:
		return (SIZE_MAX);
	}
}

/*
 * The first row of the refusals of smlm_init(), and the layout of cfg.
 * queue_records is not checked while no queue is configured.
 */
static smlm_err
check_config(const smlm_config_t *cfg, smlm_engine_t **out,
    smlm_layout_t *layout)
{
	uint32_t records;

	if (out == NULL || cfg == NULL || cfg->apps == 0)
		return (SMLM_ERR_CONFIG);
	records = cfg->queue_records;
	if (cfg->queues != 0 && (records == 0 || (records & (records - 1))))
		return (SMLM_ERR_CONFIG);
	if (cfg->service_cap != 0 &&
	    (cfg->service_cap < SMLM_ISA_MAXSTEP || cfg->period == 0))
		return (SMLM_ERR_CONFIG);
	if (cfg->period > CLOCK_END || (cfg->options & ~(uint32_t)OPTIONS))
		return (SMLM_ERR_CONFIG);
	if (!smlm_engine_layout(cfg, SIZE_MAX, layout))
		return (SMLM_ERR_CONFIG);
	return (SMLM_OK);
}

static smlm_err
check_port(const smlm_port_t *port)
{
	if (port == NULL || port->now == NULL || port->alarm == NULL)
		return (SMLM_ERR_PORT);
	if (port->tick_hz < TICK_HZ_MIN || port->tick_hz > TICK_HZ_MAX)
		return (SMLM_ERR_PORT);
	return (SMLM_OK);
}

/*
 * Sorts the arenas by class into by_class, leaving a class with no arena
 * null; refuses a set that is not one NORMAL arena and at most one of each
 * other class, with a DMA arena if the configuration reserves in DMA.
 */
static smlm_err
classify(const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
    const smlm_arena_t *by_class[CLASSES])
{
	smlm_memory_class cls;

	if (arenas == NULL)
		count = 0;
	if (count > CLASSES)
		return (SMLM_ERR_ARENA_CLASS);
	for (size_t i = 0; i < count; i++) {
		cls = arenas[i].memory_class;
		if (cls < SMLM_MEMORY_FAST || cls > SMLM_MEMORY_DMA ||
		    by_class[cls - 1] != NULL)
			return (SMLM_ERR_ARENA_CLASS);
		by_class[cls - 1] = &arenas[i];
	}
	if (by_class[SMLM_MEMORY_NORMAL - 1] == NULL ||
	    (cfg->dma_bytes != 0 && by_class[SMLM_MEMORY_DMA - 1] == NULL))
		return (SMLM_ERR_ARENA_CLASS);
	return (SMLM_OK);
}

static smlm_err
check_align(const smlm_arena_t *by_class[CLASSES])
{
	uintptr_t base;

	for (size_t i = 0; i < CLASSES; i++) {
		if (by_class[i] == NULL)
			continue;
		base = (uintptr_t)by_class[i]->base;
		if (base == 0 || base % SMLM_ARENA_ALIGN != 0)
			return (SMLM_ERR_ARENA_ALIGN);
	}
	return (SMLM_OK);
}

/* Whether two ranges have a byte in common; an empty range has none. */
static bool
shares_byte(range_t a, range_t b)
{
	return (a.start < a.end && b.start < b.end && a.start < b.end &&
	    b.start < a.end);
}

/* The bytes of an object of the host's; one that wraps reaches the top. */
static range_t
object_range(const void *object, size_t bytes)
{
	range_t range = { .start = (uintptr_t)object };

	if (ckd_add(&range.end, range.start, bytes))
		range.end = UINTPTR_MAX;
	return (range);
}

/*
 * Refuses an arena that wraps, that shares a byte with another arena or
 * with what the host passed to the call, or that holds the port's ctx:
 * from the return the arenas are the engine's, and these are the host's.
 * arenas, cfg, port and out are the host's own objects; ctx is from the
 * copy of the port.
 */
static smlm_err
check_overlap(const smlm_arena_t *by_class[CLASSES],
    const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
    const smlm_port_t *port, const void *ctx, smlm_engine_t **out)
{
	range_t ranges[CLASSES], hosts[4];
	uintptr_t at;
	size_t n;

	n = 0;
	for (size_t i = 0; i < CLASSES; i++) {
		if (by_class[i] == NULL)
			continue;
		ranges[n].start = (uintptr_t)by_class[i]->base;
		if (ckd_add(&ranges[n].end, ranges[n].start,
		    by_class[i]->bytes))
			return (SMLM_ERR_ARENA_OVERLAP);
		n++;
	}
	hosts[0] = object_range(arenas, count * sizeof(arenas[0]));
	hosts[1] = object_range(cfg, sizeof(*cfg));
	hosts[2] = object_range(port, sizeof(*port));
	hosts[3] = object_range(out, sizeof(*out));
	at = (uintptr_t)ctx;
	for (size_t i = 0; i < n; i++) {
		for (size_t j = i + 1; j < n; j++)
			if (shares_byte(ranges[i], ranges[j]))
				return (SMLM_ERR_ARENA_OVERLAP);
		for (size_t j = 0; j < sizeof(hosts) / sizeof(hosts[0]); j++)
			if (shares_byte(ranges[i], hosts[j]))
				return (SMLM_ERR_ARENA_OVERLAP);
		if (at >= ranges[i].start && at < ranges[i].end)
			return (SMLM_ERR_ARENA_OVERLAP);
	}
	return (SMLM_OK);
}

/* Without a FAST arena, NORMAL holds what FAST would. */
static smlm_err
check_size(const smlm_arena_t *by_class[CLASSES], const smlm_layout_t *layout)
{
	const smlm_arena_t *dma, *fast, *normal;

	fast = by_class[SMLM_MEMORY_FAST - 1];
	normal = by_class[SMLM_MEMORY_NORMAL - 1];
	dma = by_class[SMLM_MEMORY_DMA - 1];
	if (normal->bytes <
	    (fast != NULL ? layout->normal : layout->normal_and_fast))
		return (SMLM_ERR_ARENA_SIZE);
	if (fast != NULL && fast->bytes < layout->fast)
		return (SMLM_ERR_ARENA_SIZE);
	if (dma != NULL && dma->bytes < layout->dma)
		return (SMLM_ERR_ARENA_SIZE);
	return (SMLM_OK);
}

smlm_err
smlm_init(smlm_engine_t **out, const smlm_arena_t arenas[], size_t count,
    const smlm_config_t *cfg, const smlm_port_t *port)
{
	const smlm_arena_t *by_class[CLASSES] = { NULL, NULL, NULL };
	smlm_arena_t descriptors[CLASSES];
	smlm_config_t config;
	smlm_layout_t layout;
	smlm_port_t ports;
	smlm_engine_t *e;
	uint8_t *base;
	smlm_err err;

	/*
	 * The checks read copies of the host's structures, and the engine is
	 * written from the copies, so what it keeps is what was checked.  A
	 * count above CLASSES is refused before a descriptor is read.
	 */
	if (cfg != NULL)
		config = *cfg;
	if (port != NULL)
		ports = *port;
	if (arenas != NULL && count <= CLASSES)
		for (size_t i = 0; i < count; i++)
			descriptors[i] = arenas[i];

	err = check_config(cfg != NULL ? &config : NULL, out, &layout);
	if (err == SMLM_OK)
		err = check_port(port != NULL ? &ports : NULL);
	if (err == SMLM_OK)
		err = classify(arenas != NULL ? descriptors : NULL, count,
		    &config, by_class);
	if (err == SMLM_OK)
		err = check_align(by_class);
	if (err == SMLM_OK)
		err = check_overlap(by_class, arenas, count, cfg, port,
		    ports.ctx, out);
	if (err == SMLM_OK)
		err = check_size(by_class, &layout);
	if (err != SMLM_OK)
		return (err);

	base = by_class[SMLM_MEMORY_NORMAL - 1]->base;
	/* The toolchain or the port supplies memset (design section 14). */
	__builtin_memset(base, 0, layout.tables_end);
	e = (void *)base;
	e->config = config;
	/* Member by member, so no padding of the host's reaches the arena. */
	e->port.ctx = ports.ctx;
	e->port.now = ports.now;
	e->port.alarm = ports.alarm;
	e->port.trace = ports.trace;
	e->port.poll = ports.poll;
	e->port.tick_hz = ports.tick_hz;
	for (size_t i = 0; i < CLASSES; i++)
		if (by_class[i] != NULL)
			e->arenas[i] = (smlm_space_t){ .base = by_class[i]->base,
			    .bytes = by_class[i]->bytes };
	e->arenas[SMLM_MEMORY_NORMAL - 1].used = layout.tables_end;
	e->room[SMLM_MEMORY_FAST - 1] = config.fast_bytes;
	e->room[SMLM_MEMORY_NORMAL - 1] = config.normal_bytes;
	e->room[SMLM_MEMORY_DMA - 1] = config.dma_bytes;
	e->apps = (void *)(base + layout.apps_at);
	/* Zeroed with the tables above, so every ring is empty. */
	e->rings = base + layout.rings_at;
	e->ring_bytes = layout.ring_bytes;
	init_sched(e, (void *)(base + layout.books_at));
	*out = e;
	return (SMLM_OK);
}

/*
 * Sets up the scheduler over every app slot, in slot order, with cost
 * profile 1's constants: each app of weight 1 and no cap with one process
 * slot, and no service source.  check_config() has checked the service cap
 * against the rules smlm_sched_init() applies and the other values are
 * constants, so it cannot refuse.
 */
static void
init_sched(smlm_engine_t *e, smlm_sched_app_t *books)
{
	const smlm_sched_config_t cfg = {
		.quantum = SMLM_ISA_TURN_SIZE,
		.maxstep = SMLM_ISA_MAXSTEP,
		.poll = SMLM_ISA_POLL,
		.single_step =
		    (e->config.options & SMLM_OPTION_SINGLE_STEP) != 0,
	};

	for (uint32_t i = 0; i < e->config.apps; i++)
		books[i] = (smlm_sched_app_t){ .weight = 1,
		    .slots = { .count = 1, .ready = &e->apps[i].ready } };
	e->service = (smlm_sched_service_t){ .cap = e->config.service_cap };
	if (!smlm_sched_init(&e->sched, &cfg, books, e->config.apps,
	    &e->service))
		__builtin_trap();
}

/* The space that holds class cls: NORMAL's for FAST without a FAST arena. */
static smlm_space_t *
space_of(smlm_engine_t *e, smlm_memory_class cls)
{
	if (cls == SMLM_MEMORY_FAST && e->arenas[cls - 1].base == NULL)
		cls = SMLM_MEMORY_NORMAL;
	return (&e->arenas[cls - 1]);
}

/*
 * Takes bytes, a multiple of SMLM_ARENA_ALIGN that the caller has checked
 * against the room of the class, from the front of what is free in space,
 * and clears them (design section 14, "Reservation").
 */
static void *
take(smlm_space_t *space, size_t bytes)
{
	uint8_t *at;

	at = space->base + space->used;
	__builtin_memset(at, 0, bytes);
	space->used += bytes;
	return (at);
}

smlm_err
smlm_engine_load(smlm_engine_t *e, const smlm_demand_t *demand,
    smlm_fill_t *fill, void *ctx)
{
	smlm_space_t *fast_space, *normal_space;
	smlm_admitted_t admitted;
	uint64_t fast, kept, scratch;
	size_t fast_mark, normal_mark, slot;
	smlm_grant_t grant;
	smlm_err err;

	/* An app added to a started engine is later work (design 14). */
	if (e->started)
		return (SMLM_ERR_UNSUPPORTED);
	/* The whole demand is checked before anything is taken. */
	slot = 0;
	while (slot < e->config.apps && e->apps[slot].code != NULL)
		slot++;
	if (slot == e->config.apps)
		return (SMLM_ERR_APPS);
	fast = 0;
	kept = 0;
	scratch = 0;
	if (!grow(&fast, demand->fast, e->room[SMLM_MEMORY_FAST - 1]) ||
	    !grow(&kept, demand->normal, e->room[SMLM_MEMORY_NORMAL - 1]))
		return (SMLM_ERR_MEMORY);
	if (!grow(&scratch, demand->scratch,
	    e->room[SMLM_MEMORY_NORMAL - 1] - (size_t)kept))
		return (SMLM_ERR_MEMORY);

	/*
	 * The marks are taken before either block, so giving back to them
	 * is right whether FAST has its own space or shares NORMAL's.  The
	 * working memory is taken last, so that keeping the rest gives back
	 * the end of NORMAL's space alone.
	 */
	fast_space = space_of(e, SMLM_MEMORY_FAST);
	normal_space = space_of(e, SMLM_MEMORY_NORMAL);
	fast_mark = fast_space->used;
	normal_mark = normal_space->used;
	grant.normal = take(normal_space, (size_t)kept);
	grant.fast = take(fast_space, (size_t)fast);
	grant.scratch = take(normal_space, (size_t)scratch);
	admitted = (smlm_admitted_t){ .code = NULL };
	err = fill(ctx, &grant, &admitted);
	/* A fill that names no code has loaded nothing: the slot shows it. */
	if (err == SMLM_OK && admitted.code == NULL)
		err = SMLM_ERR_IMAGE;
	if (err != SMLM_OK) {
		fast_space->used = fast_mark;
		normal_space->used = normal_mark;
		return (err);
	}
	normal_space->used -= (size_t)scratch;
	e->room[SMLM_MEMORY_FAST - 1] -= (size_t)fast;
	e->room[SMLM_MEMORY_NORMAL - 1] -= (size_t)kept;
	e->apps[slot].code = admitted.code;
	e->apps[slot].process = admitted.process;
	e->apps[slot].stack = admitted.stack;
	return (SMLM_OK);
}

bool
smlm_engine_charges_blocks(const smlm_engine_t *e)
{
	return ((e->config.options & SMLM_OPTION_NO_BLOCK_CHARGING) == 0);
}

bool
smlm_engine_overlaps(const smlm_engine_t *e, const void *bytes, size_t size)
{
	range_t image;

	image.start = (uintptr_t)bytes;
	if (ckd_add(&image.end, image.start, size))
		return (true);
	for (size_t i = 0; i < CLASSES; i++)
		if (shares_byte(image, object_range(e->arenas[i].base,
		    e->arenas[i].bytes)))
			return (true);
	return (false);
}

const smlm_code_t *
smlm_engine_app(const smlm_engine_t *e, uint32_t slot)
{
	return (slot < e->config.apps ? e->apps[slot].code : NULL);
}

bool
smlm_engine_ended(const smlm_engine_t *e, uint32_t slot, smlm_call_t *end,
    const uint32_t **stack)
{
	if (slot >= e->config.apps || !e->apps[slot].ended)
		return (false);
	*end = e->apps[slot].end;
	*stack = e->apps[slot].stack;
	return (true);
}

/*
 * Activates the loaded apps (design section 14, "Boot and update"): each
 * one's process, if it has one, becomes ready.  The loads reserved and
 * started everything the apps need, so nothing here can fail and no app
 * is half started.  A second call finds nothing to activate.
 */
smlm_err
smlm_start(smlm_engine_t *e)
{
	if (e->started)
		return (SMLM_OK);
	e->started = true;
	for (uint32_t i = 0; i < e->config.apps; i++)
		if (e->apps[i].process != NULL)
			(void)smlm_sched_wake(&e->sched, i, 0);
	return (SMLM_OK);
}

/*
 * A run in progress, the scheduler's environment: the reason its poll
 * found, and whether its first hand-out has armed the alarm.
 */
typedef struct {
	smlm_engine_t	*e;
	uint64_t	 deadline;
	uint32_t	 reason;	/* ENDED, STOP or DEADLINE */
	bool		 armed;
} run_t;

/*
 * An observation (design section 11).  It reads the port's clock once,
 * keeps the larger of the reading and the clock value, at most CLOCK_END,
 * and returns the period of that value; the scheduler restores the
 * allowances when the period is a later one.  Then it admits, in queue
 * order, what each queue's producer has published, by one load of the
 * ring's published index; it processes nothing.
 */
static uint64_t
observe(void *ctx)
{
	run_t *run = ctx;
	smlm_engine_t *e = run->e;
	uint64_t reading;

	reading = e->port.now(e->port.ctx);
	if (reading > CLOCK_END)
		reading = CLOCK_END;
	if (reading > e->clock)
		e->clock = reading;
	for (uint32_t q = 0; q < e->config.queues; q++)
		(void)smlm_ring_admit(smlm_engine_ring(e, q),
		    e->config.queue_records);
	return (e->config.period != 0 ? e->clock / e->config.period : 0);
}

/*
 * A poll: the reasons a poll returns for, in their order (design section
 * 11, "Results").  The end of the engine's time and the deadline are those
 * of the clock value of the last observation, and no unit lies between
 * the two: an observation is made at the entry and at the end of a turn,
 * and the scheduler polls before the next step that hands anything out.
 */
static bool
poll(void *ctx)
{
	run_t *run = ctx;
	smlm_engine_t *e = run->e;

	if (e->clock == CLOCK_END)
		run->reason = SMLM_RUN_ENDED;
	else if (atomic_load_explicit(&e->stop, memory_order_relaxed) != 0)
		run->reason = SMLM_RUN_STOP;
	else if (e->clock >= run->deadline)
		run->reason = SMLM_RUN_DEADLINE;
	else
		return (false);
	return (true);
}

/* Nothing in this build makes mandatory work (the file comment). */
static bool
no_mandatory(void *ctx SMLM_UNUSED)
{
	return (false);
}

/*
 * The worker call: the interpreter on the slot's process, with its answer
 * checked against what the scheduler trusts and does not check (sched.h),
 * so that a break of that contract stops the engine instead of
 * overdrawing the books.  The only workers ever ready are the process
 * slots that smlm_start() woke, and a slot stops being ready when its
 * process ends.  The scheduler has no hook at a hand-out, so the first call
 * with fuel, which is the run's first hand-out, arms the alarm for its
 * deadline.  An end answers WAITING: with no cleanup, the step that ends
 * the process is its slot's last unit, and the slot keeps the call that
 * ended it.
 */
static smlm_sched_answer_t
call(void *ctx, smlm_sched_worker_t worker, smlm_fuel_t quantum)
{
	run_t *run = ctx;
	smlm_engine_t *e = run->e;
	smlm_app_slot_t *slot;
	smlm_call_t c;
	uint32_t spent;

	if (worker.kind != SMLM_SCHED_SLOT || worker.app >= e->config.apps ||
	    worker.index != 0 || e->apps[worker.app].process == NULL ||
	    e->apps[worker.app].ended)
		__builtin_trap();
	slot = &e->apps[worker.app];
	if (quantum.raw != 0 && !run->armed && run->deadline != SMLM_NEVER) {
		e->port.alarm(e->port.ctx, run->deadline);
		run->armed = true;
	}
	c = smlm_interpret(slot->process, quantum);
	if (c.left.raw > quantum.raw)
		__builtin_trap();
	spent = quantum.raw - c.left.raw;
	switch (c.result) {
	case SMLM_ISA_RESULT_OUT_OF_FUEL:
		if (c.needed.raw <= c.left.raw ||
		    c.needed.raw > SMLM_ISA_MAXSTEP)
			__builtin_trap();
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_OUT_OF_FUEL,
		    .spent = smlm_fuel(spent), .cost = c.needed });
	case SMLM_ISA_RESULT_YIELDED:
		if (spent == 0)
			__builtin_trap();
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_YIELDED,
		    .spent = smlm_fuel(spent) });
	case SMLM_ISA_RESULT_HALTED:
	case SMLM_ISA_RESULT_RETURNED:
	case SMLM_ISA_RESULT_FAULTED:
		if (spent == 0)
			__builtin_trap();
		slot->ended = true;
		slot->end = c;
		return ((smlm_sched_answer_t){ .kind = SMLM_SCHED_WAITING,
		    .spent = smlm_fuel(spent) });
	}
	__builtin_trap();
}

/*
 * Whether anything is runnable at a return (design section 11, "Results"):
 * a turn in flight, which the pass judged before its poll, so that its
 * worker is ready, or a turn that can be dispatched.  The scheduler's next
 * step from the state, with the mandatory queue's work as env says, is
 * IDLE exactly when none holds.
 */
static bool
runnable(const smlm_engine_t *e, const smlm_sched_env_t *env)
{
	return (smlm_sched_next(&e->sched, UINT32_MAX, true,
	    env->mandatory(env->ctx)).kind != SMLM_SCHED_IDLE);
}

/*
 * The loop of design section 11, which is the scheduler's (sched.h), over
 * the engine as its environment.  Once the engine's time has ended a run
 * does nothing else.  Every return disarms the alarm if the run armed it
 * and consumes the stop flag, whatever the reason.  Nothing outstanding
 * gives a later wake time in this build: a return is runnable now or
 * never.
 */
smlm_result_t
smlm_run(smlm_engine_t *e, uint32_t fuel, uint64_t deadline)
{
	run_t run = { .e = e, .deadline = deadline };
	const smlm_sched_env_t env = { .ctx = &run, .call = call,
	    .observe = observe, .poll = poll, .mandatory = no_mandatory };
	smlm_result_t result = { .wake = SMLM_NEVER };
	smlm_sched_result_t r;

	if (e->clock == CLOCK_END) {
		result.reason = SMLM_RUN_ENDED;
	} else {
		r = smlm_sched_run(&e->sched, &env, smlm_fuel(fuel));
		result.spent = r.spent.raw;
		switch (r.reason) {
		case SMLM_SCHED_RETURN_STOP:
			result.reason = run.reason;
			break;
		case SMLM_SCHED_RETURN_IDLE:
			result.reason = SMLM_RUN_IDLE;
			break;
		case SMLM_SCHED_RETURN_GRANT:
			result.reason = SMLM_RUN_GRANT;
			result.needed = r.needed.raw;
			break;
		}
		if (result.reason != SMLM_RUN_ENDED && runnable(e, &env))
			result.wake = 0;
	}
	if (run.armed)
		e->port.alarm(e->port.ctx, SMLM_NEVER);
	atomic_exchange_explicit(&e->stop, 0, memory_order_relaxed);
	return (result);
}

void
smlm_request_stop(smlm_engine_t *e)
{
	atomic_store_explicit(&e->stop, 1, memory_order_relaxed);
}

smlm_ring_t *
smlm_engine_ring(smlm_engine_t *e, uint32_t queue)
{
	if (queue >= e->config.queues)
		return (NULL);
	return ((smlm_ring_t *)(void *)(e->rings + (size_t)queue *
	    e->ring_bytes));
}

/*
 * From an interrupt handler.  It reads only the configuration and the
 * place of the rings, which smlm_init() wrote before any producer could
 * run and which never change, and the ring of queue.
 */
bool
smlm_post_isr(smlm_engine_t *e, uint32_t queue, const smlm_event_t *event)
{
	smlm_ring_t *ring = smlm_engine_ring(e, queue);

	if (ring == NULL)
		return (false);
	return (smlm_ring_post(ring, e->config.queue_records, event));
}
