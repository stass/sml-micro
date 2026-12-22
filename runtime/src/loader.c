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
 * code with the start map of its constants, and the app's processes.
 *
 * This build offers no policy, no catalog and no imports: an
 * image that needs a section past what it
 * loads (engine.h, smlm_loads_section) is refused as unsupported, never
 * loaded without it.  An app has a process for each process class of its
 * image: the load reserves the block each class states the sizes of
 * (process_block.h), object memory included, with the rest in the NORMAL
 * block, and starts each process in its own, ready for smlm_start().  How many
 * classes an image has is its own statement, bounded by what its processes
 * leave of the engine's shares.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "container.h"
#include "defs.h"
#include "engine.h"
#include "interp.h"
#include "process_block.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"

/*
 * What admission reads, and the layout of the app's processes: tables, the
 * bytes of the NORMAL block before them; and end, the bytes of the grant they
 * end at, as reserved.
 */
typedef struct load {
	smlm_sections_t		 sections;
	size_t			 tables;
	smlm_app_layout_t	 end;
} load_t;

/*
 * The next process of a layout: its class, its block, and where that lies, at
 * bytes into the grant's block of the memory class.
 */
typedef struct placed {
	smlm_class_t		 class;
	smlm_process_block_t	 block;
	smlm_memory_class	 memory;
	size_t			 at;
} placed_t;

static smlm_err	admit_into(void *ctx, const smlm_grant_t *grant,
    smlm_admitted_t *out);
static bool	place(const smlm_sections_t *sections, uint32_t index,
    smlm_app_layout_t *l, placed_t *out);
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
	    kind == SMLM_IMAGE_SECTION_KIND_IMPORTS_QUOTAS_AND_PROCESS_CLASSES ||
	    kind == SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA);
}

/*
 * Admits the code into the blocks of the grant: the admitted code and the
 * start map of its constants in the NORMAL block, and the instruction-start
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
	switch (smlm_admit(SMLM_ISA_ROLE_APP, &sections, grant->scratch,
	    smlm_admission_scratch_bytes(sections.code_bytes), grant->normal,
	    &out->code, &refusal)) {
	case SMLM_ADMITTED:
		return (start_processes(load, grant, out));
	case SMLM_REFUSED:
		return (SMLM_ERR_IMAGE);
	case SMLM_SCRATCH_TOO_SMALL:
	case SMLM_STARTS_TOO_SMALL:
		break;
	}
	/*
	 * The blocks were sized by the functions admission measures them
	 * with, so this is not reached; failing the load is still safe.
	 */
	return (SMLM_ERR_MEMORY);
}

/*
 * Lays out the process of class index of sections after those l holds.  An
 * image names no memory class, so every block is in NORMAL.  False when the
 * block, or the layout with it, is too large for any arena.
 */
static bool
place(const smlm_sections_t *sections, uint32_t index, smlm_app_layout_t *l,
    placed_t *out)
{
	out->class = smlm_class_at(sections, index);
	out->memory = SMLM_MEMORY_NORMAL;
	return (smlm_process_block(&out->class, &out->block) &&
	    smlm_app_layout_process(l, out->memory, out->block.bytes,
	    &out->at));
}

/*
 * Starts the app's processes in the blocks plan() laid out in the grant, by
 * the same walk of the class table.  The walk reads each
 * class again, and writes no block that ends past what the load reserved,
 * whatever the bytes of the image have become.
 */
static smlm_err
start_processes(const load_t *load, const smlm_grant_t *grant,
    smlm_admitted_t *out)
{
	const smlm_sections_t *sections = &load->sections;
	smlm_process_slot_t *slot;
	uint8_t *base, *normal = grant->normal;
	smlm_app_layout_t l;
	placed_t p;

	if (sections->class_count == 0)
		return (SMLM_OK);
	if (!smlm_app_layout(load->tables, sections->class_count, &l))
		return (SMLM_ERR_MEMORY);
	out->slots = (void *)(normal + l.slots_at);
	out->ready = (void *)(normal + l.ready_at);
	out->count = sections->class_count;
	for (uint32_t i = 0; i < sections->class_count; i++) {
		if (!place(sections, i, &l, &p))
			return (SMLM_ERR_IMAGE);
#ifndef SMLM_LOADER_SEED_UNBOUNDED
		/* Seeded fault: without this, a grown class leaves the grant. */
		if (l.normal > load->end.normal || l.fast > load->end.fast)
			return (SMLM_ERR_IMAGE);
#endif
		base = (p.memory == SMLM_MEMORY_FAST ? (uint8_t *)grant->fast :
		    normal) + p.at;
#ifndef SMLM_LOADER_SEED_ONE_SLOT
		slot = &out->slots[i];
#else
		/* Seeded fault: every process is put in the first slot. */
		slot = out->slots;
#endif
		/* Admission judged the class; the start judges the copy it runs. */
		if (!smlm_process_block_start(&p.block, base, &p.class,
		    out->code, &slot->process).started)
			return (SMLM_ERR_IMAGE);
		slot->stack = smlm_process_block_stack(&p.block, base);
	}
	return (SMLM_OK);
}

/*
 * Judges the class table and lays out the block of each class's
 * process, and states in *demand what the whole load takes.
 */
static smlm_err
plan(load_t *load, smlm_demand_t *demand)
{
	const smlm_sections_t *sections = &load->sections;
	smlm_refusal_t refusal;
	placed_t p;

	if (!smlm_class_table_stated(sections, &refusal))
		return (SMLM_ERR_IMAGE);
	/*
	 * No size can overflow: each count is at most one for each code unit,
	 * below 2^24, or one bit for each word of a constant section below
	 * 2^31 bytes, and zero for a section too large to admit.
	 */
	*demand = (smlm_demand_t){
		.normal = round_up(sizeof(smlm_code_storage_t)) +
		    smlm_admission_start_words(sections->constants_bytes) *
		    sizeof(uint32_t),
		.scratch = smlm_admission_scratch_bytes(sections->code_bytes),
	};
	if (sections->class_count == 0)
		return (SMLM_OK);
	load->tables = demand->normal;
	if (!smlm_app_layout(load->tables, sections->class_count, &load->end))
		return (SMLM_ERR_MEMORY);
	for (uint32_t i = 0; i < sections->class_count; i++)
		if (!place(sections, i, &load->end, &p))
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

smlm_err
smlm_load(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, smlm_app_id *out SMLM_UNUSED)
{
	smlm_container_t container;
	smlm_demand_t demand;
	smlm_image_t bytes;
	load_t load;
	smlm_err err;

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
	if (policy != NULL)
		return (SMLM_ERR_UNSUPPORTED);
	for (uint32_t kind = 1; kind <= SMLM_IMAGE_SECTION_KIND_COUNT; kind++)
		if (!smlm_loads_section((smlm_image_section_kind_t)kind) &&
		    smlm_container_section(&container,
		    (smlm_image_section_kind_t)kind).size != 0)
			return (SMLM_ERR_UNSUPPORTED);

	load = (load_t){ .sections = smlm_image_sections(&container) };
	err = plan(&load, &demand);
	if (err != SMLM_OK)
		return (err);
	return (smlm_engine_load(e, &demand, admit_into, &load));
}
