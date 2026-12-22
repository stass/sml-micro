/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine core:
 * the sizes smlm_required() reports, every refusal of smlm_init() with
 * nothing written, where the engine and its reservations are placed, and
 * smlm_run() on an engine that has no app.
 *
 * Arenas are carved from one pool filled with a pattern, so a write the
 * engine should not have made shows as a changed byte; the sanitizer build
 * catches a write past the pool.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "defs.h"
#include "engine.h"
#include "ring.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

#define POOL		4096
#define PATTERN		0xa5
#define GAP		64	/* bytes the pattern keeps between arenas */
#define CLOCK_END	(((uint64_t)1 << 62) - 1)

/* A port whose clock reads what the test sets, counting the engine's calls. */
typedef struct {
	uint64_t	reading;
	unsigned	now_calls;
	unsigned	alarm_calls;
} fake_t;

/* Everything a call of smlm_init() takes, the host's objects outside pool. */
typedef struct {
	uint8_t		*pool;
	smlm_arena_t	 arenas[4];
	size_t		 count;
	smlm_config_t	 cfg;
	smlm_port_t	 port;
	fake_t		 fake;
	smlm_engine_t	*out;
} fixture_t;

static uint64_t
fake_now(void *ctx)
{
	fake_t *fake = ctx;

	fake->now_calls++;
	return (fake->reading);
}

static void
fake_alarm(void *ctx, uint64_t at SMLM_UNUSED)
{
	fake_t *fake = ctx;

	fake->alarm_calls++;
}

/* The base configuration: two apps and room in every class. */
static smlm_config_t
base_config(void)
{
	return ((smlm_config_t){
		.period = 1000,
		.fast_bytes = 32,
		.normal_bytes = 64,
		.dma_bytes = 16,
		.apps = 2,
	});
}

/*
 * A fixture whose three arenas are exactly the required sizes, NORMAL, FAST
 * and DMA in that order through the pool, GAP bytes apart.  free(f->pool)
 * releases it.
 */
static void
fixture_init(fixture_t *f, smlm_config_t cfg)
{
	static const smlm_memory_class classes[] = { SMLM_MEMORY_NORMAL,
	    SMLM_MEMORY_FAST, SMLM_MEMORY_DMA };
	size_t at;

	*f = (fixture_t){ .cfg = cfg, .count = 3 };
	f->pool = smlm_unit_alloc(POOL);
	memset(f->pool, PATTERN, POOL);
	at = GAP;
	for (size_t i = 0; i < 3; i++) {
		f->arenas[i] = (smlm_arena_t){ .base = f->pool + at,
		    .bytes = smlm_required(&f->cfg, classes[i]),
		    .memory_class = classes[i] };
		at += f->arenas[i].bytes + GAP;
	}
	f->port = (smlm_port_t){ .ctx = &f->fake, .now = fake_now,
	    .alarm = fake_alarm, .tick_hz = 1000000 };
}

/* Starts f over, releasing its pool. */
static void
fixture_again(fixture_t *f, smlm_config_t cfg)
{
	free(f->pool);
	fixture_init(f, cfg);
}

/* What smlm_init() must leave in *out when it refuses. */
#define SENTINEL	((smlm_engine_t *)(uintptr_t)8)

static smlm_err
fixture_call(fixture_t *f)
{
	return (smlm_init(&f->out, f->arenas, f->count, &f->cfg, &f->port));
}

/* Whether the pool still holds only the pattern. */
static bool
pool_untouched(const fixture_t *f)
{
	for (size_t i = 0; i < POOL; i++)
		if (f->pool[i] != PATTERN)
			return (false);
	return (true);
}

/*
 * Calls smlm_init() on f, which should refuse with want, and checks that it
 * wrote nothing to the pool and left the engine pointer as it was.
 */
static void
check_refused(smlm_unit_t *unit, fixture_t *f, smlm_err want)
{
	f->out = SENTINEL;
	SMLM_CHECK_EQ(unit, fixture_call(f), want);
	SMLM_CHECK(unit, f->out == SENTINEL);
	SMLM_CHECK(unit, pool_untouched(f));
}

/* An arena that starts at or below object, aligned, and covers it. */
static smlm_arena_t
arena_over(const void *object, size_t bytes)
{
	uintptr_t at = (uintptr_t)object;

	return ((smlm_arena_t){
		.base = (void *)(at - at % SMLM_ARENA_ALIGN),
		.bytes = bytes + SMLM_ARENA_ALIGN,
		.memory_class = SMLM_MEMORY_DMA,
	});
}

/* The NORMAL size of a configuration with apps app slots and nothing else. */
static size_t
tables_alone(uint32_t apps)
{
	smlm_config_t cfg = { .apps = apps };

	return (smlm_required(&cfg, SMLM_MEMORY_NORMAL));
}

/*
 * Each class's room rounds up to SMLM_ARENA_ALIGN, and NORMAL adds the
 * engine's tables, which depend on the app slots alone.
 */
static void
test_required_figures(smlm_unit_t *unit)
{
	smlm_config_t a = { .apps = 3, .normal_bytes = 100 };
	smlm_config_t b = { .apps = 1, .normal_bytes = 7, .fast_bytes = 100,
	    .dma_bytes = 64 };

	SMLM_CHECK(unit, tables_alone(1) % SMLM_ARENA_ALIGN == 0);
	SMLM_CHECK(unit, tables_alone(3) >= tables_alone(1));
	SMLM_CHECK(unit, smlm_required(&a, SMLM_MEMORY_NORMAL) ==
	    tables_alone(3) + 104);
	SMLM_CHECK(unit, smlm_required(&a, SMLM_MEMORY_FAST) == 0);
	SMLM_CHECK(unit, smlm_required(&a, SMLM_MEMORY_DMA) == 0);
	SMLM_CHECK(unit, smlm_required(&b, SMLM_MEMORY_NORMAL) ==
	    tables_alone(1) + 8);
	SMLM_CHECK(unit, smlm_required(&b, SMLM_MEMORY_FAST) == 104);
	SMLM_CHECK(unit, smlm_required(&b, SMLM_MEMORY_DMA) == 64);
	/* Each queue adds a ring of queue_records events to NORMAL. */
	a.queues = 2;
	a.queue_records = 4;
	SMLM_CHECK(unit, smlm_required(&a, SMLM_MEMORY_NORMAL) ==
	    tables_alone(3) + 2 * smlm_ring_bytes(4) + 104);
	SMLM_CHECK(unit, smlm_required(&a, SMLM_MEMORY_FAST) == 0);
}

/* What smlm_required() cannot give a size for. */
static void
test_required_refusals(smlm_unit_t *unit)
{
	smlm_config_t cfg = base_config();

	SMLM_CHECK(unit, smlm_required(NULL, SMLM_MEMORY_NORMAL) == SIZE_MAX);
	SMLM_CHECK(unit, smlm_required(&cfg, 0) == SIZE_MAX);
	SMLM_CHECK(unit, smlm_required(&cfg, SMLM_MEMORY_DMA + 1) == SIZE_MAX);
}

/*
 * smlm_size_arenas() gives each arena of a set of classes exactly what
 * smlm_init() accepts: one byte less in any arena is refused, and without a
 * FAST arena NORMAL holds FAST's figure too.
 */
static void
test_size_arenas(smlm_unit_t *unit)
{
	static const uint32_t sets[] = {
		1u << SMLM_MEMORY_NORMAL,
		1u << SMLM_MEMORY_NORMAL | 1u << SMLM_MEMORY_FAST,
		1u << SMLM_MEMORY_NORMAL | 1u << SMLM_MEMORY_DMA,
		1u << SMLM_MEMORY_NORMAL | 1u << SMLM_MEMORY_FAST |
		    1u << SMLM_MEMORY_DMA,
	};
	smlm_arena_t arenas[3];
	smlm_config_t cfg;
	smlm_engine_t *e;
	size_t count, want;
	fixture_t f;

	fixture_init(&f, base_config());
	for (size_t s = 0; s < sizeof(sets) / sizeof(sets[0]); s++) {
		cfg = base_config();
		if ((sets[s] & 1u << SMLM_MEMORY_DMA) == 0)
			cfg.dma_bytes = 0;
		count = 0;
		for (smlm_memory_class c = SMLM_MEMORY_FAST;
		    c <= SMLM_MEMORY_DMA; c++)
			if ((sets[s] & 1u << c) != 0)
				arenas[count++] = (smlm_arena_t){
				    .memory_class = c };
		SMLM_CHECK_EQ(unit, smlm_size_arenas(arenas, count, &cfg),
		    SMLM_OK);
		for (size_t i = 0; i < count; i++) {
			want = smlm_required(&cfg, arenas[i].memory_class);
			if (arenas[i].memory_class == SMLM_MEMORY_NORMAL &&
			    (sets[s] & 1u << SMLM_MEMORY_FAST) == 0)
				want += smlm_required(&cfg, SMLM_MEMORY_FAST);
			SMLM_CHECK(unit, arenas[i].bytes == want);
			arenas[i].base = smlm_unit_alloc(arenas[i].bytes);
		}
		for (size_t i = 0; i < count; i++) {
			arenas[i].bytes--;
			SMLM_CHECK_EQ(unit, smlm_init(&e, arenas, count, &cfg,
			    &f.port), SMLM_ERR_ARENA_SIZE);
			arenas[i].bytes++;
		}
		SMLM_CHECK_EQ(unit, smlm_init(&e, arenas, count, &cfg, &f.port),
		    SMLM_OK);
		for (size_t i = 0; i < count; i++)
			free(arenas[i].base);
	}
	free(f.pool);
}

/* What smlm_size_arenas() refuses, as smlm_init() would, changing nothing. */
static void
test_size_arenas_refusals(smlm_unit_t *unit)
{
	smlm_arena_t arenas[2] = { { .memory_class = SMLM_MEMORY_FAST },
	    { .memory_class = SMLM_MEMORY_NORMAL, .bytes = 5 } };
	smlm_config_t cfg = base_config();

	SMLM_CHECK_EQ(unit, smlm_size_arenas(arenas, 2, NULL), SMLM_ERR_CONFIG);
	/* No DMA arena while the configuration reserves in DMA. */
	SMLM_CHECK_EQ(unit, smlm_size_arenas(arenas, 2, &cfg),
	    SMLM_ERR_ARENA_CLASS);
	/* No NORMAL arena. */
	cfg.dma_bytes = 0;
	SMLM_CHECK_EQ(unit, smlm_size_arenas(arenas, 1, &cfg),
	    SMLM_ERR_ARENA_CLASS);
	SMLM_CHECK_EQ(unit, smlm_size_arenas(NULL, 0, &cfg),
	    SMLM_ERR_ARENA_CLASS);
	SMLM_CHECK(unit, arenas[0].bytes == 0 && arenas[1].bytes == 5);
}

/*
 * The arithmetic of a target whose sizes reach 2^32 - 1, checked on any
 * host: a size, the app table and the sum of NORMAL and FAST each overflow
 * alone, and a limit of exactly the largest figure is enough.
 */
static void
test_layout_overflow(smlm_unit_t *unit)
{
	smlm_config_t cfg = { .apps = 1 };
	smlm_layout_t layout;
	size_t largest;

	cfg.normal_bytes = UINT32_MAX;
	SMLM_CHECK(unit, !smlm_engine_layout(&cfg, UINT32_MAX, &layout));
	cfg.normal_bytes = UINT32_MAX - 8192;
	cfg.fast_bytes = 8192;
	SMLM_CHECK(unit, !smlm_engine_layout(&cfg, UINT32_MAX, &layout));
	cfg = (smlm_config_t){ .apps = UINT32_MAX };
	SMLM_CHECK(unit, !smlm_engine_layout(&cfg, UINT32_MAX, &layout));
	cfg = (smlm_config_t){ .apps = 1, .queues = 1,
	    .queue_records = (uint32_t)1 << 31 };
	SMLM_CHECK(unit, !smlm_engine_layout(&cfg, UINT32_MAX, &layout));
	cfg = (smlm_config_t){ .apps = 1, .queues = UINT32_MAX,
	    .queue_records = 1 };
	SMLM_CHECK(unit, !smlm_engine_layout(&cfg, UINT32_MAX, &layout));
	/* Without queues, queue_records is not looked at. */
	cfg = (smlm_config_t){ .apps = 1, .queue_records = UINT32_MAX };
	SMLM_CHECK(unit, smlm_engine_layout(&cfg, UINT32_MAX, &layout));

	cfg = base_config();
	SMLM_CHECK(unit, smlm_engine_layout(&cfg, SIZE_MAX, &layout));
	largest = layout.normal_and_fast;
	SMLM_CHECK(unit, largest == layout.normal + layout.fast);
	SMLM_CHECK(unit, smlm_engine_layout(&cfg, largest, &layout));
	SMLM_CHECK(unit, !smlm_engine_layout(&cfg, largest - 1, &layout));
}

/*
 * A size that overflows the target: only a target whose sizes are 32 bits
 * reaches it, so only the 32-bit build checks it end to end.
 */
static void
test_init_refuses_overflow(smlm_unit_t *unit)
{
#if SIZE_MAX == UINT32_MAX
	fixture_t f;

	fixture_init(&f, base_config());
	f.cfg.normal_bytes = UINT32_MAX;
	SMLM_CHECK(unit, smlm_required(&f.cfg, SMLM_MEMORY_NORMAL) == SIZE_MAX);
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	free(f.pool);
#else
	SMLM_CHECK(unit, unit != NULL);
#endif
}

static void
test_init_refuses_config(smlm_unit_t *unit)
{
	fixture_t f;

	fixture_init(&f, base_config());
	f.out = SENTINEL;
	SMLM_CHECK_EQ(unit, smlm_init(&f.out, f.arenas, f.count, NULL,
	    &f.port), SMLM_ERR_CONFIG);
	SMLM_CHECK(unit, f.out == SENTINEL && pool_untouched(&f));
	SMLM_CHECK_EQ(unit, smlm_init(NULL, f.arenas, f.count, &f.cfg,
	    &f.port), SMLM_ERR_CONFIG);
	SMLM_CHECK(unit, pool_untouched(&f));

	f.cfg.apps = 0;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	/* The first refusal in the order of the table wins. */
	f.port.now = NULL;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	f.port.now = fake_now;
	f.cfg = base_config();
	f.cfg.queues = 1;
	f.cfg.queue_records = 3;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	f.cfg.queue_records = 0;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	f.cfg = base_config();
	f.cfg.service_cap = SMLM_ISA_MAXSTEP - 1;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	f.cfg.service_cap = SMLM_ISA_MAXSTEP;
	f.cfg.period = 0;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	f.cfg = base_config();
	f.cfg.period = (uint64_t)1 << 62;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	f.cfg = base_config();
	f.cfg.options = SMLM_OPTION_NO_BLOCK_CHARGING << 1;
	check_refused(unit, &f, SMLM_ERR_CONFIG);
	free(f.pool);
}

/*
 * With queues, the rings follow the apps' books in NORMAL, one after
 * another, zeroed, which is empty, and nothing past them is written.
 */
static void
test_init_places_rings(smlm_unit_t *unit)
{
	smlm_config_t cfg = base_config();
	smlm_layout_t layout;
	uint8_t *normal;
	fixture_t f;

	cfg.queues = 2;
	cfg.queue_records = 4;
	fixture_init(&f, cfg);
	SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
	normal = f.arenas[0].base;
	SMLM_CHECK(unit, smlm_engine_layout(&f.cfg, SIZE_MAX, &layout));
	SMLM_CHECK(unit, layout.rings_at > layout.books_at);
	SMLM_CHECK(unit, layout.tables_end ==
	    layout.rings_at + 2 * smlm_ring_bytes(4));
	SMLM_CHECK(unit, (uint8_t *)smlm_engine_ring(f.out, 0) ==
	    normal + layout.rings_at);
	SMLM_CHECK(unit, (uint8_t *)smlm_engine_ring(f.out, 1) ==
	    normal + layout.rings_at + smlm_ring_bytes(4));
	for (size_t i = 0; i < POOL; i++) {
		uint8_t *at = &f.pool[i];

		if (at < normal || at >= normal + layout.tables_end)
			SMLM_CHECK_EQ(unit, *at, PATTERN);
		else if (at >= normal + layout.rings_at)
			SMLM_CHECK_EQ(unit, *at, 0);
	}
	free(f.pool);
}

static void
test_init_refuses_port(smlm_unit_t *unit)
{
	fixture_t f;

	fixture_init(&f, base_config());
	f.out = SENTINEL;
	SMLM_CHECK_EQ(unit, smlm_init(&f.out, f.arenas, f.count, &f.cfg,
	    NULL), SMLM_ERR_PORT);
	SMLM_CHECK(unit, f.out == SENTINEL && pool_untouched(&f));
	f.port.now = NULL;
	check_refused(unit, &f, SMLM_ERR_PORT);
	f.port.now = fake_now;
	f.port.alarm = NULL;
	check_refused(unit, &f, SMLM_ERR_PORT);
	f.port.alarm = fake_alarm;
	f.port.tick_hz = 999;
	check_refused(unit, &f, SMLM_ERR_PORT);
	f.port.tick_hz = 1000000001;
	f.arenas[0].memory_class = 0;
	check_refused(unit, &f, SMLM_ERR_PORT);
	free(f.pool);
}

static void
test_init_refuses_classes(smlm_unit_t *unit)
{
	fixture_t f;

	fixture_init(&f, base_config());
	f.arenas[3] = f.arenas[2];
	f.count = 4;
	check_refused(unit, &f, SMLM_ERR_ARENA_CLASS);
	f.count = 3;
	f.arenas[2].memory_class = 0;
	check_refused(unit, &f, SMLM_ERR_ARENA_CLASS);
	f.arenas[2].memory_class = SMLM_MEMORY_DMA + 1;
	check_refused(unit, &f, SMLM_ERR_ARENA_CLASS);
	f.arenas[2].memory_class = SMLM_MEMORY_NORMAL;
	check_refused(unit, &f, SMLM_ERR_ARENA_CLASS);
	/* FAST and DMA only. */
	f.arenas[0] = f.arenas[1];
	f.arenas[1].memory_class = SMLM_MEMORY_DMA;
	f.count = 2;
	check_refused(unit, &f, SMLM_ERR_ARENA_CLASS);
	/* NORMAL and FAST, with room asked for in DMA. */
	fixture_again(&f, base_config());
	f.count = 2;
	check_refused(unit, &f, SMLM_ERR_ARENA_CLASS);
	f.out = SENTINEL;
	SMLM_CHECK_EQ(unit, smlm_init(&f.out, NULL, 3, &f.cfg, &f.port),
	    SMLM_ERR_ARENA_CLASS);
	SMLM_CHECK(unit, f.out == SENTINEL && pool_untouched(&f));
	/* Ahead of the alignment. */
	f.count = 3;
	f.arenas[1].memory_class = SMLM_MEMORY_NORMAL;
	f.arenas[2].base = NULL;
	check_refused(unit, &f, SMLM_ERR_ARENA_CLASS);
	free(f.pool);
}

static void
test_init_refuses_alignment(smlm_unit_t *unit)
{
	fixture_t f;

	fixture_init(&f, base_config());
	f.arenas[1].base = NULL;
	check_refused(unit, &f, SMLM_ERR_ARENA_ALIGN);
	fixture_again(&f, base_config());
	/* Ahead of the overlap and the size, which are also wrong. */
	f.arenas[2].base = (uint8_t *)f.arenas[1].base + 4;
	f.arenas[0].bytes = 0;
	check_refused(unit, &f, SMLM_ERR_ARENA_ALIGN);
	free(f.pool);
}

/*
 * One shared byte is refused; arenas that touch are accepted by the success
 * case below.  Each of the host's objects in an arena is refused, so is a
 * port ctx inside one, and so is a range that wraps, which is never read.
 */
static void
test_init_refuses_overlap(smlm_unit_t *unit)
{
	smlm_engine_t *local;
	fake_t other;
	fixture_t f;

	fixture_init(&f, base_config());
	f.arenas[0].bytes += 1;
	f.arenas[1].base = (uint8_t *)f.arenas[0].base +
	    f.arenas[0].bytes - 1;
	check_refused(unit, &f, SMLM_ERR_ARENA_OVERLAP);

	fixture_again(&f, base_config());
	f.arenas[2] = arena_over(&f.arenas[1], sizeof(f.arenas[1]));
	check_refused(unit, &f, SMLM_ERR_ARENA_OVERLAP);
	f.arenas[2] = arena_over(&f.cfg.dma_bytes, sizeof(f.cfg.dma_bytes));
	check_refused(unit, &f, SMLM_ERR_ARENA_OVERLAP);
	f.port.ctx = &other;
	f.arenas[2] = arena_over(&f.port.now, sizeof(f.port.now));
	check_refused(unit, &f, SMLM_ERR_ARENA_OVERLAP);
	f.port.ctx = &f.fake;
	local = NULL;
	f.arenas[2] = arena_over(&local, sizeof(local));
	SMLM_CHECK_EQ(unit, smlm_init(&local, f.arenas, f.count, &f.cfg,
	    &f.port), SMLM_ERR_ARENA_OVERLAP);
	SMLM_CHECK(unit, local == NULL);

	fixture_again(&f, base_config());
	f.port.ctx = (uint8_t *)f.arenas[1].base + f.arenas[1].bytes - 1;
	check_refused(unit, &f, SMLM_ERR_ARENA_OVERLAP);
	f.port.ctx = &f.fake;
	f.arenas[2].base = (void *)(UINTPTR_MAX - SMLM_ARENA_ALIGN + 1);
	f.arenas[2].bytes = 2 * SMLM_ARENA_ALIGN;
	check_refused(unit, &f, SMLM_ERR_ARENA_OVERLAP);
	/* Ahead of the size, which is also short. */
	f.arenas[2].bytes = 0;
	f.arenas[1].base = f.arenas[0].base;
	check_refused(unit, &f, SMLM_ERR_ARENA_OVERLAP);
	free(f.pool);
}

/* One byte short in each arena; without FAST, NORMAL holds both. */
static void
test_init_refuses_size(smlm_unit_t *unit)
{
	fixture_t f;

	for (size_t i = 0; i < 3; i++) {
		fixture_init(&f, base_config());
		f.arenas[i].bytes -= 1;
		check_refused(unit, &f, SMLM_ERR_ARENA_SIZE);
		free(f.pool);
	}
	fixture_init(&f, base_config());
	f.arenas[0].bytes += f.arenas[1].bytes - 1;
	f.arenas[1] = f.arenas[2];
	f.count = 2;
	check_refused(unit, &f, SMLM_ERR_ARENA_SIZE);
	f.arenas[0].bytes += 1;
	SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
	free(f.pool);
}

/*
 * Arenas of exactly the required sizes that touch: the engine sits at the
 * base of NORMAL, its app table follows zeroed, then the scheduler's books
 * of the apps, and no byte past the tables is written.
 */
static void
test_init_writes_only_tables(smlm_unit_t *unit)
{
	smlm_layout_t layout;
	uint8_t *normal;
	fixture_t f;

	fixture_init(&f, base_config());
	f.arenas[1].base = (uint8_t *)f.arenas[0].base + f.arenas[0].bytes;
	f.port.tick_hz = 1000;
	f.cfg.service_cap = SMLM_ISA_MAXSTEP;
	f.cfg.period = CLOCK_END;
	f.cfg.options = SMLM_OPTION_SINGLE_STEP |
	    SMLM_OPTION_NO_BLOCK_CHARGING;
	SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
	normal = f.arenas[0].base;
	SMLM_CHECK(unit, (uint8_t *)f.out == normal);
	SMLM_CHECK(unit, smlm_engine_layout(&f.cfg, SIZE_MAX, &layout));
	for (size_t i = 0; i < POOL; i++) {
		uint8_t *at = &f.pool[i];

		if (at < normal || at >= normal + layout.tables_end)
			SMLM_CHECK_EQ(unit, *at, PATTERN);
		else if (at >= normal + layout.apps_at &&
		    at < normal + layout.books_at)
			SMLM_CHECK_EQ(unit, *at, 0);
	}
	f.port.tick_hz = 1000000000;
	SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
	free(f.pool);
}

/*
 * A load's work as the funnel tests see it: it records its grant, checks
 * that every block reached it cleared, fills the blocks with a mark, and
 * fails with fail when that is not SMLM_OK; with no_code it succeeds
 * without naming code.
 */
typedef struct {
	smlm_demand_t	demand;
	smlm_grant_t	grant;
	smlm_err	fail;
	bool		no_code;
	bool		cleared;
} work_t;

/* What the app slot of a successful fill keeps; the engine never reads it. */
static const uint8_t fake_code;

static bool
all_zero(const void *block, size_t bytes)
{
	const uint8_t *p = block;

	for (size_t i = 0; i < bytes; i++)
		if (p[i] != 0)
			return (false);
	return (true);
}

static smlm_err
fake_fill(void *ctx, const smlm_grant_t *grant, smlm_admitted_t *out)
{
	work_t *w = ctx;

	w->grant = *grant;
	w->cleared = all_zero(grant->fast, w->demand.fast) &&
	    all_zero(grant->normal, w->demand.normal) &&
	    all_zero(grant->scratch, w->demand.scratch);
	memset(grant->fast, 0xEE, w->demand.fast);
	memset(grant->normal, 0xEE, w->demand.normal);
	memset(grant->scratch, 0xEE, w->demand.scratch);
	if (w->fail != SMLM_OK || w->no_code)
		return (w->fail);
	out->code = (const smlm_code_t *)(const void *)&fake_code;
	return (SMLM_OK);
}

/* Calls the funnel with a demand, recording the grant in *w. */
static smlm_err
take(smlm_engine_t *e, work_t *w, size_t fast, size_t normal, size_t scratch,
    smlm_err fail)
{
	*w = (work_t){ .demand = { .fast = fast, .normal = normal,
	    .scratch = scratch }, .fail = fail };
	return (smlm_engine_load(e, &w->demand, fake_fill, w));
}

/*
 * A load's blocks come from the front of their class's arena in the order
 * of the loads, cleared, the kept NORMAL block before the working memory,
 * which the next load takes again; a load takes a slot, and one that finds
 * none, or a class without the room, takes nothing.
 */
static void
test_placement(smlm_unit_t *unit)
{
	smlm_layout_t layout;
	uint8_t *fast, *normal;
	fixture_t f;
	work_t w;

	fixture_init(&f, base_config());
	SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
	SMLM_CHECK(unit, smlm_engine_layout(&f.cfg, SIZE_MAX, &layout));
	normal = (uint8_t *)f.arenas[0].base + layout.tables_end;
	fast = f.arenas[1].base;
	SMLM_CHECK_EQ(unit, take(f.out, &w, 10, 1, 9, SMLM_OK), SMLM_OK);
	SMLM_CHECK(unit, w.grant.fast == fast);
	SMLM_CHECK(unit, w.grant.normal == normal);
	SMLM_CHECK(unit, w.grant.scratch == normal + 8);
	SMLM_CHECK(unit, w.cleared);
	SMLM_CHECK(unit, smlm_engine_app(f.out, 0) ==
	    (const void *)&fake_code);
	SMLM_CHECK(unit, smlm_engine_app(f.out, 1) == NULL);
	SMLM_CHECK(unit, smlm_engine_app(f.out, 2) == NULL);
	/* FAST has 32 bytes and 16 are kept: 17 do not fit, 16 do. */
	SMLM_CHECK_EQ(unit, take(f.out, &w, 17, 0, 0, SMLM_OK),
	    SMLM_ERR_MEMORY);
	/* NORMAL has 64 and 8 are kept: the working memory counts too. */
	SMLM_CHECK_EQ(unit, take(f.out, &w, 0, 8, 49, SMLM_OK),
	    SMLM_ERR_MEMORY);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 0, SIZE_MAX, 0, SMLM_OK),
	    SMLM_ERR_MEMORY);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 16, 8, 48, SMLM_OK), SMLM_OK);
	SMLM_CHECK(unit, w.grant.fast == fast + 16);
	SMLM_CHECK(unit, w.grant.normal == normal + 8);
	SMLM_CHECK(unit, w.grant.scratch == normal + 16);
	SMLM_CHECK(unit, w.cleared);
	SMLM_CHECK(unit, smlm_engine_app(f.out, 1) != NULL);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 0, 0, 0, SMLM_OK), SMLM_ERR_APPS);
	free(f.pool);
}

/*
 * Without a FAST arena, FAST blocks come from NORMAL's arena but from
 * FAST's share: an arena larger than required lends no more, so a load's
 * outcome does not depend on it.
 */
static void
test_capacity(smlm_unit_t *unit)
{
	uint8_t *normal;
	fixture_t f;
	work_t w;

	fixture_init(&f, (smlm_config_t){ .apps = 2, .fast_bytes = 8,
	    .normal_bytes = 8 });
	f.arenas[0].bytes = tables_alone(2) + 256;
	f.count = 1;
	SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
	normal = (uint8_t *)f.arenas[0].base + tables_alone(2);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 9, 0, 0, SMLM_OK),
	    SMLM_ERR_MEMORY);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 0, 9, 0, SMLM_OK),
	    SMLM_ERR_MEMORY);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 8, 8, 0, SMLM_OK), SMLM_OK);
	SMLM_CHECK(unit, w.grant.normal == normal);
	SMLM_CHECK(unit, w.grant.fast == normal + 8);
	SMLM_CHECK(unit, w.grant.scratch == normal + 16);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 0, 0, 1, SMLM_OK),
	    SMLM_ERR_MEMORY);
	SMLM_CHECK_EQ(unit, take(f.out, &w, 0, 0, 0, SMLM_OK), SMLM_OK);
	free(f.pool);
}

/* Before the engine is made: drops FAST's arena, NORMAL's growing by it. */
static void
fast_in_normal(fixture_t *f)
{
	f->arenas[0].bytes += f->arenas[1].bytes;
	f->arenas[1] = f->arenas[2];
	f->count = 2;
}

/*
 * A load whose fill fails leaves the engine as it found it: its tables,
 * which hold every mark, room and slot, are unchanged byte for byte, and
 * the next load is given the same blocks, cleared again.  Each of the
 * arena layouts is tried, FAST in its own arena and FAST in NORMAL's.
 */
static void
test_rollback(smlm_unit_t *unit)
{
	uint8_t before[POOL];
	smlm_layout_t layout;
	smlm_grant_t failed;
	fixture_t f;
	work_t w;

	for (int alone = 0; alone < 2; alone++) {
		fixture_init(&f, base_config());
		if (alone)
			fast_in_normal(&f);
		SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
		SMLM_CHECK(unit, smlm_engine_layout(&f.cfg, SIZE_MAX,
		    &layout));
		SMLM_CHECK_EQ(unit, take(f.out, &w, 8, 8, 8, SMLM_OK),
		    SMLM_OK);
		memcpy(before, f.arenas[0].base, layout.tables_end);
		SMLM_CHECK_EQ(unit, take(f.out, &w, 24, 56, 0,
		    SMLM_ERR_IMAGE), SMLM_ERR_IMAGE);
		SMLM_CHECK(unit, memcmp(before, f.arenas[0].base,
		    layout.tables_end) == 0);
		SMLM_CHECK(unit, smlm_engine_app(f.out, 1) == NULL);
		failed = w.grant;
		/* A fill that names no code fails the load the same way. */
		w = (work_t){ .demand = { .fast = 8, .normal = 8 },
		    .no_code = true };
		SMLM_CHECK_EQ(unit, smlm_engine_load(f.out, &w.demand, fake_fill,
		    &w), SMLM_ERR_IMAGE);
		SMLM_CHECK(unit, memcmp(before, f.arenas[0].base,
		    layout.tables_end) == 0);
		SMLM_CHECK_EQ(unit, take(f.out, &w, 24, 56, 0, SMLM_OK),
		    SMLM_OK);
		SMLM_CHECK(unit, w.grant.fast == failed.fast);
		SMLM_CHECK(unit, w.grant.normal == failed.normal);
		SMLM_CHECK(unit, w.cleared);
		free(f.pool);
	}
}

/*
 * After a refused load of all the room, the next load of as much is given
 * blocks inside its arenas or is refused.  A build whose refused load keeps
 * its marks is held to this too: its arenas are then full.  Each of the
 * arena layouts is tried, as in test_rollback.
 */
static void
test_blocks_stay_inside(smlm_unit_t *unit)
{
	const uint8_t *fast_end, *normal_end;
	fixture_t f;
	smlm_err err;
	work_t w;

	for (int alone = 0; alone < 2; alone++) {
		fixture_init(&f, base_config());
		if (alone)
			fast_in_normal(&f);
		SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
		normal_end = (const uint8_t *)f.arenas[0].base +
		    f.arenas[0].bytes;
		fast_end = alone ? normal_end :
		    (const uint8_t *)f.arenas[1].base + f.arenas[1].bytes;
		SMLM_CHECK_EQ(unit, take(f.out, &w, f.cfg.fast_bytes, 8,
		    f.cfg.normal_bytes - 8, SMLM_ERR_IMAGE), SMLM_ERR_IMAGE);
		err = take(f.out, &w, f.cfg.fast_bytes, 8,
		    f.cfg.normal_bytes - 8, SMLM_OK);
		if (err == SMLM_OK) {
			SMLM_CHECK(unit, (const uint8_t *)w.grant.fast +
			    w.demand.fast <= fast_end);
			SMLM_CHECK(unit, (const uint8_t *)w.grant.scratch +
			    w.demand.scratch <= normal_end);
		} else
			SMLM_CHECK_EQ(unit, err, SMLM_ERR_MEMORY);
		free(f.pool);
	}
}

static smlm_engine_t *
started(smlm_unit_t *unit, fixture_t *f)
{
	fixture_init(f, base_config());
	if (fixture_call(f) != SMLM_OK) {
		smlm_unit_fail(unit, __FILE__, __LINE__, "smlm_init");
		free(f->pool);
		return (NULL);
	}
	return (f->out);
}

/* Checks a result with no fuel spent or needed and no wake time. */
#define CHECK_RESULT(unit, r, want) do {				\
	smlm_result_t result_ = (r);					\
									\
	SMLM_CHECK_EQ(unit, result_.reason, (want));			\
	SMLM_CHECK_EQ(unit, result_.spent, 0);				\
	SMLM_CHECK_EQ(unit, result_.needed, 0);				\
	SMLM_CHECK_EQ(unit, result_.unused, 0);				\
	SMLM_CHECK(unit, result_.wake == SMLM_NEVER);			\
} while (0)

/*
 * An engine with no worker: nothing is runnable, so a run is IDLE unless a
 * stop is pending or the deadline has come; the stop comes first, and the
 * run that returns STOP consumes it.  That a return for another reason also
 * consumes it cannot be seen without a run that polls and then returns
 * otherwise, which needs a worker.  One clock reading per run, no alarm.
 */
static void
test_run_empty(smlm_unit_t *unit)
{
	smlm_engine_t *e;
	fixture_t f;

	if ((e = started(unit, &f)) == NULL)
		return;
	f.fake.reading = 100;
	CHECK_RESULT(unit, smlm_run(e, 1000, SMLM_NEVER), SMLM_RUN_IDLE);
	CHECK_RESULT(unit, smlm_run(e, 0, 101), SMLM_RUN_IDLE);
	CHECK_RESULT(unit, smlm_run(e, 1000, 100), SMLM_RUN_DEADLINE);
	smlm_request_stop(e);
	CHECK_RESULT(unit, smlm_run(e, 1000, 0), SMLM_RUN_STOP);
	CHECK_RESULT(unit, smlm_run(e, 1000, SMLM_NEVER), SMLM_RUN_IDLE);
	/* The clock value never decreases. */
	f.fake.reading = 50;
	CHECK_RESULT(unit, smlm_run(e, 1000, 60), SMLM_RUN_DEADLINE);
	/* The engine keeps its own copy of the port. */
	f.port.now = NULL;
	CHECK_RESULT(unit, smlm_run(e, 1000, 101), SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, f.fake.now_calls, 7);
	SMLM_CHECK_EQ(unit, f.fake.alarm_calls, 0);
	free(f.pool);
}

/*
 * The last clock value ends the engine's time, ahead of a pending stop,
 * and every later run ends at once; a reading past it counts as it, and
 * one below it does not end anything.
 */
static void
test_run_ended(smlm_unit_t *unit)
{
	smlm_engine_t *e;
	fixture_t f;

	if ((e = started(unit, &f)) == NULL)
		return;
	f.fake.reading = CLOCK_END - 1;
	CHECK_RESULT(unit, smlm_run(e, 1000, SMLM_NEVER), SMLM_RUN_IDLE);
	f.fake.reading = UINT64_MAX;
	smlm_request_stop(e);
	CHECK_RESULT(unit, smlm_run(e, 1000, SMLM_NEVER), SMLM_RUN_ENDED);
	f.fake.reading = 0;
	CHECK_RESULT(unit, smlm_run(e, 1000, 0), SMLM_RUN_ENDED);
	free(f.pool);

	if ((e = started(unit, &f)) == NULL)
		return;
	f.fake.reading = CLOCK_END;
	CHECK_RESULT(unit, smlm_run(e, 1000, SMLM_NEVER), SMLM_RUN_ENDED);
	free(f.pool);
}

/* Two engines in one process share nothing. */
static void
test_two_engines(smlm_unit_t *unit)
{
	smlm_engine_t *a, *b;
	fixture_t fa, fb;

	if ((a = started(unit, &fa)) == NULL)
		return;
	if ((b = started(unit, &fb)) == NULL) {
		free(fa.pool);
		return;
	}
	smlm_request_stop(a);
	CHECK_RESULT(unit, smlm_run(b, 1000, SMLM_NEVER), SMLM_RUN_IDLE);
	CHECK_RESULT(unit, smlm_run(a, 1000, SMLM_NEVER), SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, fa.fake.now_calls, 1);
	SMLM_CHECK_EQ(unit, fb.fake.now_calls, 1);
	free(fa.pool);
	free(fb.pool);
}

/* Takes one admitted record of queue, which must be there and hold value. */
#define CHECK_TAKE(unit, e, queue, v) do {				\
	smlm_event_t event_ = { 0, 0 };					\
									\
	SMLM_CHECK(unit, smlm_ring_take(smlm_engine_ring(e, queue), 2,	\
	    &event_));							\
	SMLM_CHECK_EQ(unit, event_.kind, (queue));			\
	SMLM_CHECK_EQ(unit, event_.value, (v));				\
} while (0)

/* Posts value to queue as an event of kind queue. */
static bool
post(smlm_engine_t *e, uint32_t queue, uint32_t value)
{
	const smlm_event_t event = { .kind = queue, .value = value };

	return (smlm_post_isr(e, queue, &event));
}

/*
 * smlm_post_isr() over two queues of two records, interleaved with runs: a
 * queue number outside the configuration is refused without a loss, a full
 * ring refuses and counts the loss, each run's observation admits what
 * was published before it and nothing posted later, and each queue gives
 * back its own records in the order they were posted.
 */
static void
test_post_isr(smlm_unit_t *unit)
{
	smlm_config_t cfg = base_config();
	smlm_event_t event;
	smlm_engine_t *e;
	fixture_t f;

	cfg.queues = 2;
	cfg.queue_records = 2;
	fixture_init(&f, cfg);
	SMLM_CHECK_EQ(unit, fixture_call(&f), SMLM_OK);
	e = f.out;
	SMLM_CHECK(unit, smlm_engine_ring(e, 2) == NULL);
	SMLM_CHECK(unit, !post(e, 2, 0));
	SMLM_CHECK(unit, !post(e, UINT32_MAX, 0));
	SMLM_CHECK(unit, post(e, 0, 10));
	SMLM_CHECK(unit, post(e, 1, 20));
	SMLM_CHECK(unit, post(e, 0, 11));
	SMLM_CHECK(unit, !post(e, 0, 12));
	SMLM_CHECK_EQ(unit, smlm_ring_lost(smlm_engine_ring(e, 0)), 1);
	SMLM_CHECK_EQ(unit, smlm_ring_lost(smlm_engine_ring(e, 1)), 0);
	/* Nothing is admitted before an observation. */
	SMLM_CHECK(unit, !smlm_ring_take(smlm_engine_ring(e, 0), 2, &event));
	CHECK_RESULT(unit, smlm_run(e, 1000, SMLM_NEVER), SMLM_RUN_IDLE);
	SMLM_CHECK(unit, post(e, 1, 21));
	CHECK_TAKE(unit, e, 0, 10);
	CHECK_TAKE(unit, e, 1, 20);
	CHECK_TAKE(unit, e, 0, 11);
	SMLM_CHECK(unit, !smlm_ring_take(smlm_engine_ring(e, 0), 2, &event));
	/* The post after the observation waits for the next one. */
	SMLM_CHECK(unit, !smlm_ring_take(smlm_engine_ring(e, 1), 2, &event));
	SMLM_CHECK(unit, post(e, 0, 12));
	CHECK_RESULT(unit, smlm_run(e, 1000, SMLM_NEVER), SMLM_RUN_IDLE);
	CHECK_TAKE(unit, e, 1, 21);
	CHECK_TAKE(unit, e, 0, 12);
	SMLM_CHECK_EQ(unit, f.fake.now_calls, 2);
	free(f.pool);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_required_figures),
	SMLM_UNIT_CASE(test_required_refusals),
	SMLM_UNIT_CASE(test_size_arenas),
	SMLM_UNIT_CASE(test_size_arenas_refusals),
	SMLM_UNIT_CASE(test_layout_overflow),
	SMLM_UNIT_CASE(test_init_refuses_overflow),
	SMLM_UNIT_CASE(test_init_refuses_config),
	SMLM_UNIT_CASE(test_init_places_rings),
	SMLM_UNIT_CASE(test_init_refuses_port),
	SMLM_UNIT_CASE(test_init_refuses_classes),
	SMLM_UNIT_CASE(test_init_refuses_alignment),
	SMLM_UNIT_CASE(test_init_refuses_overlap),
	SMLM_UNIT_CASE(test_init_refuses_size),
	SMLM_UNIT_CASE(test_init_writes_only_tables),
	SMLM_UNIT_CASE(test_placement),
	SMLM_UNIT_CASE(test_capacity),
	SMLM_UNIT_CASE(test_rollback),
	SMLM_UNIT_CASE(test_blocks_stay_inside),
	SMLM_UNIT_CASE(test_run_empty),
	SMLM_UNIT_CASE(test_run_ended),
	SMLM_UNIT_CASE(test_two_engines),
	SMLM_UNIT_CASE(test_post_isr),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
