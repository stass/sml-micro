/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's placement of memory, for the runtime's other modules and the
 * tests.
 *
 * The engine structure sits at the base of the NORMAL arena, followed by the
 * app table, the scheduler's books of the apps, the ready bits of the service
 * sources, the apps' records and first due times of the source of timers
 * (timers.h) and the queues' rings (ring.h), one after another in queue order;
 * every later reservation is taken from the front of what is free in the arena
 * of its class, and nothing is moved or reused for the life of the engine.  A
 * FAST reservation without a FAST arena comes from NORMAL.  Placement is
 * therefore a function of the configuration and the order of loads.
 *
 * A load reserves through smlm_engine_load() alone, the funnel that takes the
 * load's demand whole or not at
 * all, lets the load fill its blocks, and keeps them or gives back all of
 * them.  The marks it gives back to never leave it, so nothing outside the
 * engine can give back the engine's tables or another app's block.
 */

#ifndef SMLM_ENGINE_H
#define SMLM_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "bound.h"
#include "devices.h"
#include "interp.h"
#include "process_block.h"
#include "ring.h"
#include "scheduler.h"
#include "smlmicro.h"
#include "units.h"

typedef struct smlm_layout smlm_layout_t;

/*
 * The sizes smlm_required() reports and the places of the engine's tables,
 * every figure a multiple of SMLM_ARENA_ALIGN.
 */
struct smlm_layout {
	size_t	apps_at;	/* offset of the app table in NORMAL */
	size_t	books_at;	/* offset of the apps' books in NORMAL */
	size_t	sources_at;	/* offset of the sources' ready bits in NORMAL */
	size_t	owed_at;	/* offset of the bits of the watches, behind them */
	size_t	timers_at;	/* offset of the apps' timer records in NORMAL */
	size_t	firsts_at;	/* offset of their first due times in NORMAL */
	size_t	rows_at;	/* offset of the rows of what is bound */
	size_t	values_at;	/* offset of the parameters of what is bound */
	size_t	rings_at;	/* offset of the first queue's ring in NORMAL */
	size_t	ring_bytes;	/* the bytes of each ring; 0 without queues */
	size_t	tables_end;	/* offset of NORMAL's first free byte */
	size_t	fast;		/* the FAST arena's size */
	size_t	normal;		/* the NORMAL arena's size beside a FAST arena */
	size_t	normal_and_fast; /* the NORMAL arena's size without one */
	size_t	dma;		/* the DMA arena's size */
};

/*
 * Lays out cfg for a target whose sizes reach at most limit, which is
 * SIZE_MAX for this one; false when a size, or the sum of NORMAL and FAST,
 * passes limit.  A smaller limit lets a host test check the arithmetic of a
 * narrower target.  Without queues, queue_records is not looked at.
 */
bool		smlm_engine_layout(const smlm_config_t *cfg, size_t limit,
    smlm_layout_t *out);

/*
 * What one load asks of the arenas, in bytes, which the funnel rounds up
 * to SMLM_ARENA_ALIGN: a block it keeps in FAST and one in NORMAL, and
 * admission's working memory in NORMAL, which it holds for the call alone.
 * The block in FAST is for the processes of the classes that name it.
 */
typedef struct smlm_demand smlm_demand_t;

struct smlm_demand {
	size_t	fast;
	size_t	normal;
	size_t	scratch;
};

/*
 * What smlm_load() asks of the arenas for the sections of an image, set in
 * *out: the loader's one statement of it, which a host also reads to size the
 * shares of its configuration for the images it will load.  Returns SMLM_OK,
 * or the error a load of the image gives for its class table: SMLM_ERR_IMAGE
 * when it breaks a rule, and SMLM_ERR_MEMORY for a process block, or for all of
 * them together, too large for any arena.
 */
smlm_err	smlm_load_demand(const smlm_sections_t *sections,
    smlm_demand_t *out);

/*
 * What a load of this build offers, the one statement of it: an image with a
 * byte in a section that smlm_loads_section() denies is SMLM_ERR_UNSUPPORTED,
 * never loaded without the part that reads it.  So is one with a class that
 * restarts, whatever its sections: nothing here starts an ended process
 * again.  A tool that explains the
 * refusal asks here.
 */
bool		smlm_loads_section(smlm_image_section_kind_t kind);

/*
 * The blocks of a demand, each aligned to SMLM_ARENA_ALIGN and cleared to
 * zero; a block of no bytes is a valid address that the load must not
 * read or write.
 */
typedef struct smlm_grant smlm_grant_t;

struct smlm_grant {
	void	*fast;
	void	*normal;
	void	*scratch;
};

/*
 * What a load admits into its app slot: the admitted code, which lies in
 * the blocks of its grant or in the image; and the app's processes, count
 * of the slots of peers, each with its process started, with the words of
 * their ready bits at ready and the due times of their timer entries, none
 * armed, in timers, all in the blocks; the engine sets in peers what
 * is its own.  The empty slots of spawned
 * classes follow the count, with room for their bits, and the engine reads
 * none.  An app whose image has no started class has a count of 0.  held is what
 * the load took of the record of devices, which counts once the slot is filled, or
 * NULL.
 */
typedef struct smlm_admitted smlm_admitted_t;

struct smlm_admitted {
	const smlm_code_t	*code;
	smlm_peers_t		*peers;
	uint32_t		*ready;
	smlm_due_times_t	 timers;
	const smlm_binding_load_t *held;
	uint32_t		 count;
};

/*
 * A load's work in the blocks of its grant: SMLM_OK with *out set to what
 * its app slot keeps, or the error that fails the load.  ctx is the load's
 * own.
 */
typedef smlm_err smlm_fill_t(void *ctx, const smlm_grant_t *grant,
    smlm_admitted_t *out);

/*
 * The one funnel of reservation.  Refuses with SMLM_ERR_UNSUPPORTED once
 * smlm_start() has activated the apps, with SMLM_ERR_APPS when every
 * app slot holds an app, and with SMLM_ERR_MEMORY when the demand passes
 * what a class has left of its share of the configuration; then takes the
 * whole demand, clears it, and calls fill on it.  When fill fails it gives
 * back everything it took, fills no slot and returns fill's error, and a
 * fill that succeeds without setting the code fails the same way, as
 * SMLM_ERR_IMAGE; otherwise it keeps the two blocks, gives back the
 * working memory and puts what fill admitted in the first empty slot, where
 * nothing runs before smlm_start() activates it.  A failed call leaves the
 * engine as it found it.
 */
smlm_err	smlm_engine_load(smlm_engine_t *e, const smlm_demand_t *demand,
    smlm_fill_t *fill, void *ctx);

/*
 * Whether the size bytes at bytes wrap the address space or share a byte
 * with one of the engine's arenas.
 */
bool		smlm_engine_overlaps(const smlm_engine_t *e, const void *bytes,
    size_t size);

/* The ticks a second of the clock that the port reads. */
uint32_t	smlm_engine_tick_hz(const smlm_engine_t *e);

/* The configuration's table of kinds, and in *count its entries. */
const smlm_kind_t *smlm_engine_kinds(const smlm_engine_t *e, uint32_t *count);

/* The record of what the engine's apps hold, which a load adds to. */
smlm_bound_t	*smlm_engine_bound(smlm_engine_t *e);

/* The count of the loaded apps, which is the number of the last of them. */
uint32_t	smlm_engine_apps(const smlm_engine_t *e);

/*
 * Whether the engine takes an app now: SMLM_ERR_UNSUPPORTED once it has started,
 * SMLM_ERR_APPS where no slot is free, before anything of a load is judged.
 */
smlm_err	smlm_engine_takes_app(const smlm_engine_t *e);

/* Keeps what smlm_health() reports of the load that was refused last. */
void		smlm_engine_refused(smlm_engine_t *e,
    const smlm_device_refusal_t *refusal);

/*
 * The ring of queue, or NULL when queue is not below the configuration's
 * queues; its capacity is the configuration's queue_records.  Every
 * observation admits what its producer has published (ring.h); no source of
 * this build takes from it, so the source that serves a queue and the tests
 * do.
 */
smlm_ring_t	*smlm_engine_ring(smlm_engine_t *e, uint32_t queue);

/* The admitted code of the app in slot, or NULL when the slot holds none. */
const smlm_code_t *smlm_engine_app(const smlm_engine_t *e, uint32_t slot);

/*
 * The processes of the app in slot as one of them reaches them, for the tests
 * that stand for a step; NULL when the slot holds none.
 */
const smlm_peers_t *smlm_engine_peers(const smlm_engine_t *e, uint32_t slot);

/* The count of processes started in the app in slot, 0 when it holds none. */
uint32_t	smlm_engine_processes(const smlm_engine_t *e, uint32_t slot);

/*
 * Whether the process numbered process of the app in slot has ended, and if so
 * the call of the interpreter that ended it in *end and its stack in *stack,
 * whose first end->words words a RET of the entry frame returned: the stopgap
 * through which a host test reads what a body computed, since no other way
 * lets a host learn of an app's end.  An app's processes are numbered class by
 * class, in the order of its image's started classes.
 */
bool		smlm_engine_ended(const smlm_engine_t *e, uint32_t slot,
    uint32_t process, smlm_call_t *end, const uint32_t **stack);

/*
 * Whether an item, a message or a pending registration, waits in the mailbox of
 * the process numbered process of the app in slot, which has not ended, and if
 * so how long the oldest has waited, in ticks, at the engine's clock value.
 */
bool		smlm_engine_oldest_item(const smlm_engine_t *e, uint32_t slot,
    uint32_t process, uint64_t *age);

/*
 * The fuel of the ordinary service work done for the app in slot, its account
 * of that work, saturating, for the tests; 0 for a slot past the
 * configuration's.
 */
uint64_t	smlm_engine_served(const smlm_engine_t *e, uint32_t slot);

/*
 * The periods that ended with ordinary service work that the service cap had
 * left over, saturating.
 */
uint32_t	smlm_engine_overruns(const smlm_engine_t *e);

/*
 * The same of the mandatory work done for the app: the starts of the resets of
 * its ended processes' devices.
 */
uint64_t	smlm_engine_mandatory(const smlm_engine_t *e, uint32_t slot);

/*
 * Whether a process goes on into its next turn inside its call when nothing
 * else can be next, as it does by default outside single-step mode, or every
 * turn is a call of its own.  Nothing but the cost of a turn's end depends on
 * it: a test runs both ways and compares them.  Called between runs.
 */
void		smlm_engine_set_turns_in_place(smlm_engine_t *e, bool in_place);

/* The scheduler of e, for the tests that compare its books with the rules. */
const smlm_sched_t *smlm_engine_scheduler(const smlm_engine_t *e);

#endif
