/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Admission of an app's image into an engine:
 * validate, then reserve, then admit, and start nothing.
 *
 * The checks that need no memory come first, as pure decisions over the
 * image: that it lies outside every arena, its container (container.h), and
 * that it holds nothing this build cannot load. What the app needs is then
 * stated whole and reserved through the engine's one funnel
 * (smlm_engine_load), which gives everything back when admission of the code
 * refuses it. Admitted code borrows the image's code section and function
 * table, its shape section, its constant section and its root-map table: a
 * load copies no byte of the image, and keeps in the arenas the admitted
 * code with the start map of its constants and the kinds of its needs, and
 * the app's processes.
 *
 * The policy binds the needs to devices.  It is judged on its own before the
 * image is read, and against the image as each process is handed its devices.
 *
 * An image that needs a section past what this build loads (engine.h,
 * smlm_loads_section) is refused as unsupported, never loaded without it.
 * Each process class of the image
 * states its slots and the sizes of a process: the load reserves a block for
 * every slot (process_block.h), object memory included, with the rest, in the
 * memory class the process class names, and starts a process in each slot of
 * the started classes, ready for smlm_start().  How many
 * slots an image has is its own statement, bounded by the engine's shares
 * before the load does work for each.
 *
 * The slots of the started classes come first, class by class in the order of
 * the table, and those of the spawned ones follow in the same way: the
 * scheduler learns of the first alone, so an empty slot is in none of its
 * searches.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "container.h"
#include "defs.h"
#include "devices.h"
#include "engine.h"
#include "interp.h"
#include "peers.h"
#include "process_block.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"

/*
 * What admission reads, and the layout of the app's processes: tables, the
 * bytes of the NORMAL block before them; slots, how many slots its classes
 * have, started, how many of them start, services, how many of its classes
 * have one, and timers, how many timer entries its slots have; and end, the
 * bytes of the grant they end at, as reserved.  app is the figures that the
 * plan judged, needs_at where the kinds of the needs lie among the tables, and
 * policy what binds the needs to the devices of the engine e.
 */
typedef struct load {
	smlm_sections_t		 sections;
	/* The bytes of working memory asked of the engine for admission. */
	size_t			 scratch;
	size_t			 tables;
	uint32_t		 slots;
	uint32_t		 started;
	uint32_t		 services;
	uint32_t		 timers;
	/* The most registration slots of a process of any class. */
	uint32_t		 registrations;
	smlm_app_figures_t	 app;
	size_t			 needs_at;
	const smlm_policy_t	*policy;
	const smlm_engine_t	*e;
	smlm_app_layout_t	 end;
} load_t;

/*
 * The next class of a layout: the class, the block of each of its processes,
 * and where those lie in the grant's block of the memory class.
 */
typedef struct placed {
	smlm_class_t		 class;
	smlm_process_block_t	 block;
	smlm_memory_class	 memory;
	smlm_block_run_t	 run;
} placed_t;

static smlm_err	admit_into(void *ctx, const smlm_grant_t *grant,
    smlm_admitted_t *out);
static bool	place(const load_t *load, uint32_t index,
    smlm_app_layout_t *l, placed_t *out);
static uint32_t	started_slots(const smlm_class_t *c);
static bool	has_service(const smlm_class_t *c);
static smlm_err	check_policy(const smlm_engine_t *e,
    const smlm_policy_t *policy);
static smlm_err	hand_devices(const load_t *load, uint32_t index,
    const smlm_class_t *c, const smlm_kind_t *const kinds[], uint32_t first,
    smlm_holding_t *holding);
static const smlm_kind_t **needs_of(const load_t *load,
    const smlm_grant_t *grant);
static const smlm_binding_t *binding_of(const load_t *load, uint32_t index,
    const smlm_need_t *need);
static smlm_err	plan(load_t *load, smlm_demand_t *demand);
static size_t	round_up(size_t bytes);
static smlm_err	start_processes(const load_t *load,
    const smlm_grant_t *grant, smlm_admitted_t *out);

/* The funnel's blocks are aligned enough for what admission writes. */
static_assert(alignof(smlm_code_storage_t) <= SMLM_ARENA_ALIGN,
    "the NORMAL block holds the admitted code");

/* bytes rounded up to SMLM_ARENA_ALIGN; bytes is far below SIZE_MAX. */
static size_t
round_up(size_t bytes)
{
	return ((bytes + SMLM_ARENA_ALIGN - 1) & ~(size_t)(SMLM_ARENA_ALIGN - 1));
}

/*
 * The sections this build reads: an image with any other section is not
 * loaded without the part that reads it.  An allow-list, so a kind added
 * to spec/image is refused until a reader takes it.
 */
bool
smlm_loads_section(smlm_image_section_kind_t kind)
{
	return (kind == SMLM_IMAGE_SECTION_KIND_CODE ||
	    kind == SMLM_IMAGE_SECTION_KIND_FUNCTIONS ||
	    kind == SMLM_IMAGE_SECTION_KIND_SHAPES ||
	    kind == SMLM_IMAGE_SECTION_KIND_CONSTANTS ||
	    kind == SMLM_IMAGE_SECTION_KIND_ROOT_MAPS ||
	    kind == SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS ||
	    kind == SMLM_IMAGE_SECTION_KIND_NEEDS_QUOTAS_AND_PROCESS_CLASSES ||
	    kind == SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA);
}

/* The kinds of the needs, in the NORMAL block, where the plan put them. */
static const smlm_kind_t **
needs_of(const load_t *load, const smlm_grant_t *grant)
{
	return ((void *)((uint8_t *)grant->normal + load->needs_at));
}

/*
 * Admits the code into the blocks of the grant: the admitted code, the
 * start map of its constants and the kinds of its needs in the NORMAL block,
 * and the instruction-start
 * map in the working memory; then starts the app's processes in their blocks.
 */
static smlm_err
admit_into(void *ctx, const smlm_grant_t *grant, smlm_admitted_t *out)
{
	const load_t *load = ctx;
	smlm_refusal_t refusal;
	smlm_sections_t sections;

	/* The start map follows the admitted code in the NORMAL block. */
	sections = load->sections;
	sections.starts = (uint32_t *)(void *)((uint8_t *)grant->normal +
	    round_up(sizeof(smlm_code_storage_t)));
	sections.start_words =
	    smlm_admission_start_words(sections.constants_bytes);
	sections.needs = needs_of(load, grant);
	sections.need_room = load->app.need_count;
	switch (smlm_admit(SMLM_ISA_ROLE_APP, &sections, grant->scratch,
	    load->scratch, grant->normal, &out->code, &refusal)) {
	case SMLM_ADMITTED:
#ifndef SMLM_LOADER_SEED_LIMIT_CHANGES
		/*
		 * The registration slots are sized by the limit that the load
		 * keeps, and a walk is held to the one that admission read.
		 */
		if (smlm_code_message_limit(out->code) !=
		    load->app.message_limit)
			return (SMLM_ERR_IMAGE);
#endif
		return (start_processes(load, grant, out));
	case SMLM_REFUSED:
		return (SMLM_ERR_IMAGE);
	/*
	 * The working memory was sized from the function table, so only a table
	 * that changed since asks for more.
	 */
	case SMLM_SCRATCH_TOO_SMALL:
		return (SMLM_ERR_IMAGE);
	case SMLM_STARTS_TOO_SMALL:
	case SMLM_NEEDS_TOO_SMALL:
		break;
	}
	/*
	 * The start map was sized by the function admission measures it with,
	 * so this is not reached; failing the load is still safe.
	 */
	return (SMLM_ERR_MEMORY);
}

/* The slots of class c a process starts in with the app: all, or none. */
static uint32_t
started_slots(const smlm_class_t *c)
{
	return (c->start != 0 ? c->slots : 0);
}

/* Whether class c is a service: one process, which starts with the app. */
static bool
has_service(const smlm_class_t *c)
{
	return (started_slots(c) == 1);
}

/*
 * Lays out the blocks of class index of the load after those l holds, in the
 * memory class it names.  False when a block, or the layout with them, is too
 * large for any arena.
 */
static bool
place(const load_t *load, uint32_t index, smlm_app_layout_t *l, placed_t *out)
{
	out->class = smlm_class_at(&load->sections, index);
#ifndef SMLM_LOADER_SEED_MEMORY_IGNORED
	out->memory = out->class.memory == SMLM_IMAGE_PROCESS_MEMORY_FAST ?
	    SMLM_MEMORY_FAST : SMLM_MEMORY_NORMAL;
#else
	/* Seeded fault: every block is in NORMAL. */
	out->memory = SMLM_MEMORY_NORMAL;
#endif
	if (!smlm_process_block(&out->class, load->app.message_limit,
	    &out->block))
		return (false);
	return (smlm_app_layout_class(l, out->memory, out->block.bytes,
	    out->class.slots, &out->run));
}

/*
 * Starts the processes of the started classes in the blocks plan() laid out in
 * the grant, by the same walk of the class table.  The walk reads each
 * class again, and writes no block that ends past what the load reserved and
 * no slot past those plan() counted, whatever the bytes of the image have
 * become; and it leaves none of those without its process.
 */
static smlm_err
start_processes(const load_t *load, const smlm_grant_t *grant,
    smlm_admitted_t *out)
{
	const smlm_sections_t *sections = &load->sections;
	uint8_t *base, *normal = grant->normal;
	uint32_t *services;
	uint32_t next = 0, timers = 0, needs = 0;
	smlm_holding_t *holding;
	smlm_peers_t *peers;
	smlm_app_layout_t l;
	smlm_err err;
	placed_t p;

	if (sections->class_count == 0)
		return (SMLM_OK);
	if (!smlm_app_layout(load->tables, load->slots, load->services,
	    load->timers, &l))
		return (SMLM_ERR_MEMORY);
	peers = smlm_app_peers(&l, normal, load->slots);
	if (load->registrations > 0)
		peers->registrations = load->registrations;
	services = (void *)(normal + l.services_at);
	out->peers = peers;
	out->ready = (void *)(normal + l.ready_at);
	out->timers = smlm_due_times(normal + l.timers_at, load->timers);
#ifndef SMLM_LOADER_SEED_EMPTY_READY
	out->count = load->started;
#else
	/* Seeded fault: the scheduler is given the empty slots as well. */
	out->count = load->slots;
#endif
	for (uint32_t i = 0; i < sections->class_count; i++) {
		if (!place(load, i, &l, &p))
			return (SMLM_ERR_IMAGE);
		/*
		 * Seeded faults: without each of these, a class that grew leaves
		 * the grant, one with more slots leaves the slot table, one with
		 * more registration slots leaves the numbers of a word, and one
		 * with more timer entries leaves their table.
		 */
#ifndef SMLM_LOADER_SEED_UNBOUNDED_NORMAL
		if (l.normal > load->end.normal)
			return (SMLM_ERR_IMAGE);
#endif
#ifndef SMLM_LOADER_SEED_UNBOUNDED_FAST
		if (l.fast > load->end.fast)
			return (SMLM_ERR_IMAGE);
#endif
#ifndef SMLM_LOADER_SEED_UNBOUNDED_SLOTS
		if (started_slots(&p.class) > load->started - next)
			return (SMLM_ERR_IMAGE);
#endif
		/*
		 * One word tells the registration slots of the app apart, by
		 * the most of them that a class had when that was judged.
		 */
#ifndef SMLM_LOADER_SEED_UNBOUNDED_REGISTRATIONS
		if (p.class.registrations > load->registrations)
			return (SMLM_ERR_IMAGE);
#endif
#ifndef SMLM_LOADER_SEED_UNBOUNDED_TIMERS
		if ((uint64_t)started_slots(&p.class) *
		    smlm_class_timers(&p.class) > load->timers - timers)
			return (SMLM_ERR_IMAGE);
#endif
		/*
		 * Seeded faults: without the first, a class that gained needs
		 * reads past those that were counted; without the second, the
		 * processes of one that gained slots hold one device together.
		 */
#ifndef SMLM_LOADER_SEED_UNBOUNDED_NEEDS
		if (p.class.needs > load->app.need_count - needs)
			return (SMLM_ERR_IMAGE);
#endif
#ifndef SMLM_LOADER_SEED_DEVICE_OF_TWO_SLOTS
		if (p.class.needs != 0 && started_slots(&p.class) != 1)
			return (SMLM_ERR_IMAGE);
#endif
		base = (p.memory == SMLM_MEMORY_FAST ? (uint8_t *)grant->fast :
		    normal) + p.run.at;
		holding = NULL;
		if (p.class.needs != 0) {
			holding = (void *)(base + p.block.holding_at);
			err = hand_devices(load, i, &p.class,
			    needs_of(load, grant) + needs, needs, holding);
			if (err != SMLM_OK)
				return (err);
			needs += p.class.needs;
		}
		for (uint32_t s = 0; s < started_slots(&p.class); s++) {
			peers->slots[next].holding = holding;
			/*
			 * Admission judged the class, and this judges the
			 * copy that runs: the mailbox here, the rest in the
			 * start.
			 */
			if (!smlm_mailbox_fits(&p.class, out->code) ||
			    !smlm_process_block_start(&p.block, base, &p.class,
			    out->code, peers,
#ifndef SMLM_LOADER_SEED_ONE_SLOT
			    next).started)
#else
			    /* Seeded fault: every process is in the first slot. */
			    0).started)
#endif
				return (SMLM_ERR_IMAGE);
			timers += smlm_class_timers(&p.class);
			peers->slots[next].timers_end = timers;
			next++;
			base += p.run.stride;
		}
		if (!has_service(&p.class))
			continue;
		/* Its one process was the last started. */
		if (peers->service_count == load->services)
			return (SMLM_ERR_IMAGE);
#ifndef SMLM_LOADER_SEED_SERVICE_BY_CLASS
		services[peers->service_count++] = next - 1;
#else
		/* Seeded fault: a service is taken for the slot of its class. */
		services[peers->service_count++] = i;
#endif
	}
	return (next == load->started && needs == load->app.need_count &&
	    peers->service_count == load->services ? SMLM_OK : SMLM_ERR_IMAGE);
}

/* Whether a field's name, which ends with a zero byte, is the need's. */
static bool
names_need(const char *field, const smlm_need_t *need)
{
	uint32_t i;

	/* A zero byte inside the need's name never matches. */
	for (i = 0; i < need->name_bytes; i++)
		if (field[i] == '\0' || (uint8_t)field[i] != need->name[i])
			return (false);
	return (field[i] == '\0');
}

/* What policy binds to need, of class index, or NULL. */
static const smlm_binding_t *
binding_of(const load_t *load, uint32_t index, const smlm_need_t *need)
{
	const smlm_binding_t *b;

	for (uint32_t i = 0; i < load->policy->binding_count; i++) {
		b = &load->policy->bindings[i];
		if (b->class_index == index && names_need(b->field, need))
			return (b);
	}
	return (NULL);
}

/*
 * Hands the slot of class index its devices, one for each need that c states:
 * the needs from first on, whose kinds are at kinds.  A binding serves one
 * need, though a class may name two alike whose bytes have changed since the
 * names were judged: with a device for each need, and as many bindings as
 * needs, policy and image agree exactly.  The one way from a binding's number to
 * a device is the engine's, which gives none that is held.
 */
static smlm_err
hand_devices(const load_t *load, uint32_t index, const smlm_class_t *c,
    const smlm_kind_t *const kinds[], uint32_t first, smlm_holding_t *holding)
{
	/* The room behind the devices. */
	smlm_configuration_t *configurations =
	    (void *)&holding->devices[c->needs];
	const smlm_binding_t *binding;
	const smlm_device_t *device;
	smlm_need_t need;

	for (uint32_t i = 0; i < c->needs; i++) {
		need = smlm_need_at(&load->sections, &load->app, first + i);
		binding = binding_of(load, index, &need);
		device = binding == NULL ? NULL :
		    smlm_engine_free_device(load->e, binding->device);
		if (device == NULL || device->kind != kinds[i])
			return (SMLM_ERR_CATALOG);
#ifndef SMLM_LOADER_SEED_BINDING_SERVES_TWO
		/* Seeded fault: without this, one device answers two needs. */
		for (uint32_t j = 0; j < i; j++)
			if (holding->devices[j] == device)
				return (SMLM_ERR_CATALOG);
#endif
		holding->devices[i] = device;
		configurations[i] = (smlm_configuration_t){
		    .parameters = binding->parameters, .end = binding->end };
	}
	holding->count = c->needs;
	holding->configurations = configurations;
	return (SMLM_OK);
}

/*
 * Judges the class table, counts its slots and lays out the blocks of each
 * class, and states in *demand what the whole load takes.
 */
static smlm_err
plan(load_t *load, smlm_demand_t *demand)
{
	const smlm_sections_t *sections = &load->sections;
	smlm_refusal_t refusal;
	smlm_class_t c;
	placed_t p;
	uint64_t timers = 0;

	if (!smlm_quotas_stated(sections, &load->app, &refusal))
		return (SMLM_ERR_IMAGE);
	/* Nothing here starts an ended process again. */
	if (load->app.restart_count != 0)
		return (SMLM_ERR_UNSUPPORTED);
	/*
	 * No size can overflow: the map of a function is at most 2^21 bytes,
	 * and the start map of the constants one bit for each word of a
	 * constant section below 2^31 bytes, and zero for a section too large
	 * to admit.
	 */
	*demand = (smlm_demand_t){
		.normal = round_up(sizeof(smlm_code_storage_t)) +
		    smlm_admission_start_words(sections->constants_bytes) *
		    sizeof(uint32_t),
		.scratch = smlm_admission_scratch_bytes(sections),
	};
	load->scratch = demand->scratch;
	if (sections->class_count == 0)
		return (SMLM_OK);
	if (load->app.need_count != 0) {
		load->needs_at = round_up(demand->normal);
		/* At most 2^24 needs. */
		demand->normal = load->needs_at +
		    load->app.need_count * sizeof(smlm_kind_t *);
	}
	load->tables = demand->normal;
	/* Fewer than 2^16 classes of fewer than 2^16 slots: below 2^32. */
	for (uint32_t i = 0; i < sections->class_count; i++) {
		c = smlm_class_at(sections, i);
		load->slots += c.slots;
		load->started += started_slots(&c);
		load->services += has_service(&c);
		/* Below 2^32 slots of at most 2^16 entries: below 2^48. */
		timers += (uint64_t)c.slots * smlm_class_timers(&c);
		if (c.registrations > load->registrations)
			load->registrations = c.registrations;
	}
	/*
	 * Judged with the quotas, on bytes that may have changed since: the
	 * bound is on the figures that the load keeps.
	 */
	if ((uint64_t)load->slots * load->registrations >
	    (uint64_t)UINT32_MAX + 1)
		return (SMLM_ERR_IMAGE);
	if (timers > SMLM_DUE_TIMES_MAX)
		return (SMLM_ERR_MEMORY);
	load->timers = (uint32_t)timers;
	if (!smlm_app_layout(load->tables, load->slots, load->services,
	    load->timers, &load->end))
		return (SMLM_ERR_MEMORY);
	for (uint32_t i = 0; i < sections->class_count; i++)
		if (!place(load, i, &load->end, &p))
			return (SMLM_ERR_MEMORY);
	demand->normal = load->end.normal;
	demand->fast = load->end.fast;
	return (SMLM_OK);
}

smlm_err
smlm_load_demand(const smlm_sections_t *sections, smlm_demand_t *out)
{
	load_t load = { .sections = *sections };

	return (plan(&load, out));
}

/*
 * The rules of the policy alone: each binding is whole and names a device of
 * the table that nothing holds, with values that the device's entry admits, and
 * no two bindings the same one.
 */
static smlm_err
check_policy(const smlm_engine_t *e, const smlm_policy_t *policy)
{
	const smlm_binding_t *b = policy->bindings;
	const smlm_device_t *device;

	if (b == NULL && policy->binding_count != 0)
		return (SMLM_ERR_CATALOG);
	for (uint32_t i = 0; i < policy->binding_count; i++) {
		device = smlm_engine_free_device(e, b[i].device);
		if (b[i].field == NULL || device == NULL ||
		    !smlm_device_admits(device, &b[i]))
			return (SMLM_ERR_CATALOG);
#ifndef SMLM_LOADER_SEED_DEVICE_BOUND_TWICE
		/* Seeded fault: without this, two classes hold one device. */
		for (uint32_t j = 0; j < i; j++)
			if (b[j].device == b[i].device)
				return (SMLM_ERR_CATALOG);
#endif
	}
	return (SMLM_OK);
}

smlm_err
smlm_load(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, smlm_app_id *out SMLM_UNUSED)
{
	const smlm_policy_t nothing = { .binding_count = 0 };
	smlm_container_t container;
	smlm_demand_t demand;
	smlm_image_t bytes;
	load_t load;
	smlm_err err;

	if (policy == NULL)
		policy = &nothing;
	err = check_policy(e, policy);
	if (err != SMLM_OK)
		return (err);
	if (image == NULL)
		return (SMLM_ERR_IMAGE);
	/* Read once: the host's descriptor is not checked and then reread. */
	bytes = *image;
	if (bytes.bytes == NULL)
		return (SMLM_ERR_IMAGE);
	if (smlm_engine_overlaps(e, bytes.bytes, bytes.size))
		return (SMLM_ERR_ARENA_OVERLAP);
	if (smlm_container_read(bytes.bytes, bytes.size, &container) !=
	    SMLM_CONTAINER_ACCEPTED)
		return (SMLM_ERR_IMAGE);
	for (uint32_t kind = 1; kind <= SMLM_IMAGE_SECTION_KIND_COUNT; kind++)
		if (!smlm_loads_section((smlm_image_section_kind_t)kind) &&
		    smlm_container_section(&container,
		    (smlm_image_section_kind_t)kind).size != 0)
			return (SMLM_ERR_UNSUPPORTED);

	load = (load_t){ .sections = smlm_image_sections(&container),
	    .policy = policy, .e = e };
	load.sections.kinds = smlm_engine_kinds(e, &load.sections.kind_count);
	err = plan(&load, &demand);
	if (err != SMLM_OK)
		return (err);
	if (policy->binding_count != load.app.need_count)
		return (SMLM_ERR_CATALOG);
	return (smlm_engine_load(e, &demand, admit_into, &load));
}
