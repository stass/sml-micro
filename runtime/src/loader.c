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
 * load copies no byte
 * of the image, and keeps in the arenas only the admitted code with the start
 * map of its constants and, under block charging, its advances.
 *
 * This build offers no policy, no catalog and no imports: an
 * image that needs a section or a count of process classes past what it
 * loads (engine.h, SMLM_LOADED_CLASSES) is refused as unsupported, never
 * loaded without it.  An app has a process when its image has a process
 * class: the load reserves the block its class states the sizes of
 * (process_block.h), object memory included, with the rest in the NORMAL
 * block, and starts the process in it, ready for smlm_start().
 */

#include <stdbool.h>
#include <stdckdint.h>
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
 * What admission reads; whether it derives advances; and, for an app with a
 * process class, the class as read once, before anything was reserved, and
 * the process's block, whose bytes follow the admitted code in the NORMAL
 * block at process_at.
 */
typedef struct load {
	smlm_sections_t		 sections;
	bool			 advances;
	bool			 has_process;
	smlm_class_t		 class;
	smlm_process_block_t	 block;
	size_t			 process_at;
} load_t;

static smlm_err	admit_into(void *ctx, const smlm_grant_t *grant,
    smlm_admitted_t *out);
static smlm_err	plan(load_t *load, smlm_demand_t *demand);
static size_t	round_up(size_t bytes);

/* The funnel's blocks are aligned enough for what admission writes. */
static_assert(alignof(smlm_code_storage_t) <= SMLM_ARENA_ALIGN,
    "the NORMAL block holds the admitted code");
static_assert(alignof(smlm_advance_t) <= SMLM_ARENA_ALIGN,
    "the FAST block holds the advances");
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
 * start map of its constants in the NORMAL block, its advances in the
 * FAST block when the load asked for them, and the instruction-start map in
 * the working memory; then starts the app's process, if it has one, in its
 * block.
 */
static smlm_err
admit_into(void *ctx, const smlm_grant_t *grant, smlm_admitted_t *out)
{
	const load_t *load = ctx;
	smlm_advance_t *advances;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	size_t code_bytes, count;
	void *process;

	code_bytes = load->sections.code_bytes;
	advances = NULL;
	count = 0;
	if (load->advances) {
		advances = grant->fast;
		count = smlm_admission_advance_count(code_bytes);
	}
	/* The start map follows the admitted code in the NORMAL block. */
	sections = load->sections;
	sections.starts = (uint32_t *)(void *)((uint8_t *)grant->normal +
	    round_up(sizeof(smlm_code_storage_t)));
	sections.start_words =
	    smlm_admission_start_words(sections.constants_bytes);
	switch (smlm_admit(SMLM_ISA_ROLE_APP, &sections, grant->scratch,
	    smlm_admission_scratch_bytes(code_bytes), advances, count,
	    grant->normal, &out->code, &refusal)) {
	case SMLM_ADMITTED:
		if (!load->has_process)
			return (SMLM_OK);
		process = (uint8_t *)grant->normal + load->process_at;
		/* Admission judged the class; the start judges the copy it runs. */
		if (!smlm_process_block_start(&load->block, process, &load->class,
		    out->code, &out->process).started)
			return (SMLM_ERR_IMAGE);
		out->stack = smlm_process_block_stack(&load->block, process);
		return (SMLM_OK);
	case SMLM_REFUSED:
		return (SMLM_ERR_IMAGE);
	case SMLM_SCRATCH_TOO_SMALL:
	case SMLM_ADVANCES_TOO_SMALL:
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
 * Judges the class table, reads the app's class once and lays out its
 * process's block, and states in *demand what the whole load takes.
 */
static smlm_err
plan(load_t *load, smlm_demand_t *demand)
{
	const smlm_sections_t *sections = &load->sections;
	smlm_refusal_t refusal;

	if (!smlm_class_table_stated(sections, &refusal))
		return (SMLM_ERR_IMAGE);
	if (sections->class_count > SMLM_LOADED_CLASSES)
		return (SMLM_ERR_UNSUPPORTED);
	/*
	 * No size can overflow: each count is at most one for each code unit,
	 * below 2^24, or one bit for each word of a constant section below
	 * 2^31 bytes, and zero for a section too large to admit, and an advance
	 * entry is a few bytes at most.
	 */
	*demand = (smlm_demand_t){
		.normal = round_up(sizeof(smlm_code_storage_t)) +
		    smlm_admission_start_words(sections->constants_bytes) *
		    sizeof(uint32_t),
		.scratch = smlm_admission_scratch_bytes(sections->code_bytes),
	};
	if (load->advances)
		demand->fast = smlm_admission_advance_count(
		    sections->code_bytes) * sizeof(smlm_advance_t);
	load->has_process = sections->class_count > 0;
	if (!load->has_process)
		return (SMLM_OK);
	load->class = smlm_class_at(sections, 0);
	if (!smlm_process_block(&load->class, &load->block))
		return (SMLM_ERR_MEMORY);
	load->process_at = round_up(demand->normal);
	if (ckd_add(&demand->normal, load->process_at, load->block.bytes))
		return (SMLM_ERR_MEMORY);
	return (SMLM_OK);
}

smlm_err
smlm_load_demand(const smlm_sections_t *sections, bool advances,
    smlm_demand_t *out)
{
	load_t load = { .sections = *sections, .advances = advances };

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

	load = (load_t){ .sections = smlm_image_sections(&container),
	    .advances = smlm_engine_charges_blocks(e) };
	err = plan(&load, &demand);
	if (err != SMLM_OK)
		return (err);
	return (smlm_engine_load(e, &demand, admit_into, &load));
}
