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
 * image: that it lies outside every arena, its container (container.h),
 * and that it holds nothing this build cannot load.  What the app needs is
 * then stated whole and reserved through the engine's one funnel
 * (smlm_engine_load), which gives everything back when admission of the
 * code refuses it.  Admitted code borrows the image's code section and
 * function table: a load copies no byte of the image, and keeps in the
 * arenas only the admitted code and, under block charging, its advances.
 *
 * This build offers no policy, no catalog and no imports (gate G8a): an
 * image that needs a section beyond its code, function table and debug
 * metadata is refused as unsupported, never loaded without it.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "container.h"
#include "defs.h"
#include "engine.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"

/* What admission reads, and whether it derives advances. */
typedef struct load {
	smlm_sections_t	sections;
	bool		advances;
} load_t;

static smlm_err	admit_into(void *ctx, const smlm_grant_t *grant,
    const smlm_code_t **code);

/*
 * Admits the code into the blocks of the grant: the admitted code in the
 * NORMAL block, its advances in the FAST block when the load asked for
 * them, and the instruction-start map in the working memory.
 */
static smlm_err
admit_into(void *ctx, const smlm_grant_t *grant, const smlm_code_t **code)
{
	const load_t *load = ctx;
	smlm_advance_t *advances;
	smlm_refusal_t refusal;
	size_t code_bytes, count;

	code_bytes = load->sections.code_bytes;
	advances = NULL;
	count = 0;
	if (load->advances) {
		advances = grant->fast;
		count = smlm_admission_advance_count(code_bytes);
	}
	switch (smlm_admit(SMLM_ISA_ROLE_APP, &load->sections, grant->scratch,
	    smlm_admission_scratch_bytes(code_bytes), advances, count,
	    grant->normal, code, &refusal)) {
	case SMLM_ADMITTED:
		return (SMLM_OK);
	case SMLM_REFUSED:
		return (SMLM_ERR_IMAGE);
	case SMLM_SCRATCH_TOO_SMALL:
	case SMLM_ADVANCES_TOO_SMALL:
		break;
	}
	/*
	 * The blocks were sized by the functions admission measures them
	 * with, so this is not reached; failing the load is still safe.
	 */
	return (SMLM_ERR_MEMORY);
}

smlm_err
smlm_load(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, smlm_app_id *out SMLM_UNUSED)
{
	smlm_container_t container;
	smlm_container_section_t code, table;
	smlm_demand_t demand;
	smlm_image_t bytes;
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
	for (uint32_t kind = SMLM_IMAGE_SECTION_KIND_FUNCTIONS + 1;
	    kind < SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA; kind++)
		if (smlm_container_section(&container,
		    (smlm_image_section_kind_t)kind).size != 0)
			return (SMLM_ERR_UNSUPPORTED);

	code = smlm_container_section(&container, SMLM_IMAGE_SECTION_KIND_CODE);
	table = smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_FUNCTIONS);
	load.sections = (smlm_sections_t){ .table = table.bytes,
	    .code = code.bytes, .table_bytes = table.size,
	    .code_bytes = code.size };
	/*
	 * Neither count can overflow: each is at most one byte, or one bit,
	 * for each code unit, and none for a section too large to admit.
	 */
	demand = (smlm_demand_t){
		.normal = sizeof(smlm_code_storage_t),
		.scratch = smlm_admission_scratch_bytes(code.size),
	};
	load.advances = smlm_engine_charges_blocks(e);
	if (load.advances)
		demand.fast = smlm_admission_advance_count(code.size) *
		    sizeof(smlm_advance_t);
	return (smlm_engine_load(e, &demand, admit_into, &load));
}
