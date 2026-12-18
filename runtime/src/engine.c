/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine core (design sections 11 and 14): the checks of smlm_init()
 * on what the host passes, the placement of the engine in its arenas, the
 * funnel through which a load reserves, and smlm_run() over an engine with
 * no worker.
 *
 * Everything the host passes is checked before anything is written: each
 * check is a pure function of the arguments that returns its refusal, and
 * smlm_init() writes the engine only once all have passed, from copies
 * of the host's structures that it checked.  Sizes are
 * computed with checked arithmetic against the largest size of the target,
 * so nothing wraps on a 32-bit target either.
 *
 * This build loads apps but starts none, so no worker ever becomes ready:
 * smlm_start() is unsupported, a run finds nothing runnable, and a run's
 * grant is never handed out, so the alarm is never armed.  Queues are not
 * offered either.
 */

#include <stdatomic.h>
#include <stdckdint.h>
#include <stdint.h>

#include "defs.h"
#include "engine.h"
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

/* An app slot.  A zeroed slot holds no app; smlm_engine_load() fills one. */
struct smlm_app_slot {
	const smlm_code_t	*code;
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
	 * configuration.  smlm_init() checked that each arena holds the shares
	 * of the classes it holds, and a load takes no more than these, so no
	 * space's used passes its bytes.
	 */
	size_t			 room[CLASSES];
	smlm_app_slot_t		*apps;
	/* The largest clock reading so far, at most CLOCK_END. */
	uint64_t		 clock;
	/* Nonzero: return to the host.  Set from any context. */
	_Atomic uint32_t	 stop;
};

static_assert(alignof(smlm_engine_t) <= SMLM_ARENA_ALIGN,
    "the engine sits at an arena's base");
static_assert(alignof(smlm_app_slot_t) <= SMLM_ARENA_ALIGN,
    "the app table follows the engine at an aligned offset");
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
	uint64_t apps_at, dma, fast, normal, normal_and_fast, table, tables_end;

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
		return (cfg->queues == 0 ? layout.normal : SIZE_MAX);
	case SMLM_MEMORY_DMA:
		return (layout.dma);
	default:
		return (SIZE_MAX);
	}
}

/*
 * The first row of the refusals of smlm_init(), and the layout of cfg.
 * The size of a ring's record is not checked while no queue is configured.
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
	if (err == SMLM_OK && config.queues != 0)
		err = SMLM_ERR_UNSUPPORTED;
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
	e->room[SMLM_MEMORY_FAST - 1] = layout.fast;
	e->room[SMLM_MEMORY_NORMAL - 1] = layout.normal - layout.tables_end;
	e->room[SMLM_MEMORY_DMA - 1] = layout.dma;
	e->apps = (void *)(base + layout.apps_at);
	*out = e;
	return (SMLM_OK);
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
	const smlm_code_t *code;
	smlm_space_t *fast_space, *normal_space;
	uint64_t fast, kept, scratch;
	size_t fast_mark, normal_mark, slot;
	smlm_grant_t grant;
	smlm_err err;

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
	code = NULL;
	err = fill(ctx, &grant, &code);
	/* A fill that names no code has loaded nothing: the slot shows it. */
	if (err == SMLM_OK && code == NULL)
		err = SMLM_ERR_IMAGE;
	if (err != SMLM_OK) {
		fast_space->used = fast_mark;
		normal_space->used = normal_mark;
		return (err);
	}
	normal_space->used -= (size_t)scratch;
	e->room[SMLM_MEMORY_FAST - 1] -= (size_t)fast;
	e->room[SMLM_MEMORY_NORMAL - 1] -= (size_t)kept;
	e->apps[slot].code = code;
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

/*
 * An observation (design section 11).  It reads the port's clock once and
 * keeps the larger of the reading and the clock value, at most CLOCK_END.
 * With no app there is no allowance to restore, and with no queue no
 * publication to read.
 */
static void
observe(smlm_engine_t *e)
{
	uint64_t reading;

	reading = e->port.now(e->port.ctx);
	if (reading > CLOCK_END)
		reading = CLOCK_END;
	if (reading > e->clock)
		e->clock = reading;
}

/*
 * The loop of design section 11 over an engine with no worker: the entry
 * observation, then the reasons in their order.  ENDED takes precedence;
 * STOP comes from the poll that precedes the first hand-out; nothing is
 * ever runnable, so with no deadline reached the run is IDLE, and nothing
 * outstanding gives a wake time.  Nothing is handed out, so the alarm is
 * left alone and nothing is spent.  The return consumes the stop flag,
 * whatever the reason.
 */
smlm_result_t
smlm_run(smlm_engine_t *e, uint32_t fuel SMLM_UNUSED, uint64_t deadline)
{
	smlm_result_t result = { .wake = SMLM_NEVER };

	observe(e);
	if (e->clock == CLOCK_END)
		result.reason = SMLM_RUN_ENDED;
	else if (atomic_load_explicit(&e->stop, memory_order_relaxed) != 0)
		result.reason = SMLM_RUN_STOP;
	else if (e->clock >= deadline)
		result.reason = SMLM_RUN_DEADLINE;
	else
		result.reason = SMLM_RUN_IDLE;
	atomic_exchange_explicit(&e->stop, 0, memory_order_relaxed);
	return (result);
}

void
smlm_request_stop(smlm_engine_t *e)
{
	atomic_store_explicit(&e->stop, 1, memory_order_relaxed);
}

/* No queue is offered, so every queue number is outside the configuration. */
bool
smlm_post_isr(smlm_engine_t *e SMLM_UNUSED, uint32_t queue SMLM_UNUSED,
    const smlm_event_t *event SMLM_UNUSED)
{
	return (false);
}

smlm_err
smlm_start(smlm_engine_t *e SMLM_UNUSED)
{
	return (SMLM_ERR_UNSUPPORTED);
}
