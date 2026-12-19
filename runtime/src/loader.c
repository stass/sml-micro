/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Admission of an app's image into an engine (design sections 10 and 14):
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
 * This build offers no policy, no catalog and no imports (gate G8a): an
 * image that needs a section beyond its code, function table, shapes,
 * constants, root maps and debug metadata is refused as unsupported, never
 * loaded
 * without it.  Nor does it read which processes an image starts: an app has none, or the one a
 * test descriptor gives it (engine.h, smlm_load_body), whose storage the
 * load reserves in the NORMAL block, its stack in the FAST block, and
 * whose start the load makes in them, ready for smlm_start().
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
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"

/*
 * What admission reads, whether it derives advances, and the body of the
 * app's process, or NULL, whose storage follows the admitted code in the
 * NORMAL block at process_at and whose stack follows the advances in the
 * FAST block at stack_at.
 */
typedef struct load {
	smlm_sections_t		 sections;
	bool			 advances;
	const smlm_body_t	*body;
	size_t			 process_at;
	size_t			 stack_at;
} load_t;

static smlm_err	admit_into(void *ctx, const smlm_grant_t *grant,
    smlm_admitted_t *out);
static smlm_err	load_image(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, const smlm_body_t *body);
static bool	loads_section(smlm_image_section_kind_t kind);
static size_t	round_up(size_t bytes);

/* The funnel's blocks are aligned enough for what admission writes. */
static_assert(alignof(smlm_code_storage_t) <= SMLM_ARENA_ALIGN,
    "the NORMAL block holds the admitted code");
static_assert(alignof(smlm_advance_t) <= SMLM_ARENA_ALIGN,
    "the FAST block holds the advances");
static_assert(alignof(smlm_process_storage_t) <= SMLM_ARENA_ALIGN,
    "the NORMAL block holds the process storage");
static_assert(alignof(uint32_t) <= SMLM_ARENA_ALIGN,
    "the FAST block holds the stack");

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
static bool
loads_section(smlm_image_section_kind_t kind)
{
	return (kind == SMLM_IMAGE_SECTION_KIND_CODE ||
	    kind == SMLM_IMAGE_SECTION_KIND_FUNCTIONS ||
	    kind == SMLM_IMAGE_SECTION_KIND_SHAPES ||
	    kind == SMLM_IMAGE_SECTION_KIND_CONSTANTS ||
	    kind == SMLM_IMAGE_SECTION_KIND_ROOT_MAPS ||
	    kind == SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA);
}

/*
 * Admits the code into the blocks of the grant: the admitted code and the
 * start map of its constants in the NORMAL block, its advances in the
 * FAST block when the load asked for them, and the instruction-start map in the working memory; then starts
 * the body's process, if the load has one, which a body that breaks a
 * class rule fails as SMLM_ERR_IMAGE.
 */
static smlm_err
admit_into(void *ctx, const smlm_grant_t *grant, smlm_admitted_t *out)
{
	const load_t *load = ctx;
	smlm_advance_t *advances;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	smlm_start_t start;
	size_t code_bytes, count;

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
		if (load->body == NULL)
			return (SMLM_OK);
		start = (smlm_start_t){ .code = out->code,
		    .stack = (void *)((uint8_t *)grant->fast + load->stack_at),
		    .entry = load->body->entry,
		    .stack_words = load->body->stack_words };
		if (!smlm_process_start(&start, (void *)((uint8_t *)grant->normal +
		    load->process_at), &out->process).started)
			return (SMLM_ERR_IMAGE);
		out->stack = start.stack;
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

smlm_demand_t
smlm_load_demand(size_t code_bytes, size_t constants_bytes, bool advances)
{
	/*
	 * No size can overflow: each count is at most one for each code unit,
	 * below 2^24, or one bit for each word of a constant section below
	 * 2^31 bytes, and zero for a section too large to admit, and an advance
	 * entry is a few bytes at most.
	 */
	smlm_demand_t demand = {
		.normal = round_up(sizeof(smlm_code_storage_t)) +
		    smlm_admission_start_words(constants_bytes) *
		    sizeof(uint32_t),
		.scratch = smlm_admission_scratch_bytes(code_bytes),
	};

	if (advances)
		demand.fast = smlm_admission_advance_count(code_bytes) *
		    sizeof(smlm_advance_t);
	return (demand);
}

smlm_err
smlm_load(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, smlm_app_id *out SMLM_UNUSED)
{
	return (load_image(e, image, policy, NULL));
}

smlm_err
smlm_load_body(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_body_t *body)
{
	return (load_image(e, image, NULL, body));
}

/* smlm_load(), with the body of the app's process or NULL. */
static smlm_err
load_image(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, const smlm_body_t *body)
{
	smlm_container_t container;
	smlm_container_section_t code, constants, root_maps, shapes, table;
	smlm_demand_t demand;
	smlm_image_t bytes;
	smlm_body_t copy;
	size_t stack_bytes;
	load_t load;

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
		if (!loads_section((smlm_image_section_kind_t)kind) &&
		    smlm_container_section(&container,
		    (smlm_image_section_kind_t)kind).size != 0)
			return (SMLM_ERR_UNSUPPORTED);

	code = smlm_container_section(&container, SMLM_IMAGE_SECTION_KIND_CODE);
	table = smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_FUNCTIONS);
	shapes = smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_SHAPES);
	constants = smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_CONSTANTS);
	root_maps = smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_ROOT_MAPS);
	load.sections = (smlm_sections_t){ .table = table.bytes,
	    .code = code.bytes, .shapes = shapes.bytes,
	    .constants = constants.bytes, .root_maps = root_maps.bytes,
	    .table_bytes = table.size, .code_bytes = code.size,
	    .shapes_bytes = shapes.size, .constants_bytes = constants.size,
	    .root_maps_bytes = root_maps.size };
	load.advances = smlm_engine_charges_blocks(e);
	demand = smlm_load_demand(code.size, constants.size, load.advances);
	load.body = NULL;
	if (body != NULL) {
		/* Read once: the size reserved is the size started. */
		copy = *body;
		load.body = &copy;
		load.process_at = round_up(demand.normal);
		load.stack_at = round_up(demand.fast);
		demand.normal = load.process_at + sizeof(smlm_process_storage_t);
		if (ckd_mul(&stack_bytes, (size_t)copy.stack_words.raw,
		    sizeof(uint32_t)) ||
		    ckd_add(&demand.fast, load.stack_at, stack_bytes))
			return (SMLM_ERR_MEMORY);
	}
	return (smlm_engine_load(e, &demand, admit_into, &load));
}
