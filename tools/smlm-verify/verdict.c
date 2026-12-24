/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The verifier's verdict on an image and its words (verdict.h).  The
 * container reader and admission are the judges: this only lends admission
 * the memory it asks for and names what they found.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "admission.h"
#include "container.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "verdict.h"

static const char	*container_rule_name(smlm_container_rule_t rule);
static const char	*form_rule_name(smlm_image_form_rule_t rule);
static const char	*reason_name(smlm_isa_reason_t reason);

/*
 * The container reader's rules by name.  The reader exports none, so they
 * are written here; the switch names every member, so a rule added to the
 * reader fails the build (-Wswitch) until it has a name.
 */
static const char *
container_rule_name(smlm_container_rule_t rule)
{
	switch (rule) {
	case SMLM_CONTAINER_ACCEPTED:
		return ("accepted");
	case SMLM_CONTAINER_HEADER_TRUNCATED:
		return ("header_truncated");
	case SMLM_CONTAINER_MAGIC_NOT_SMLM:
		return ("magic_not_smlm");
	case SMLM_CONTAINER_VERSION_UNSUPPORTED:
		return ("version_unsupported");
	case SMLM_CONTAINER_UNKNOWN_FEATURE:
		return ("unknown_feature");
	case SMLM_CONTAINER_HEADER_BYTES_NOT_HEADER_SIZE:
		return ("header_bytes_not_header_size");
	case SMLM_CONTAINER_TOTAL_NOT_IMAGE_SIZE:
		return ("total_not_image_size");
	case SMLM_CONTAINER_TOTAL_UNALIGNED:
		return ("total_unaligned");
	case SMLM_CONTAINER_DIRECTORY_NOT_AFTER_HEADER:
		return ("directory_not_after_header");
	case SMLM_CONTAINER_TOO_MANY_SECTIONS:
		return ("too_many_sections");
	case SMLM_CONTAINER_DIRECTORY_PAST_END:
		return ("directory_past_end");
	case SMLM_CONTAINER_UNKNOWN_KIND:
		return ("unknown_kind");
	case SMLM_CONTAINER_NONZERO_FLAGS:
		return ("nonzero_flags");
	case SMLM_CONTAINER_MISALIGNED_SECTION:
		return ("misaligned_section");
	case SMLM_CONTAINER_SECTION_IN_HEADER_OR_DIRECTORY:
		return ("section_in_header_or_directory");
	case SMLM_CONTAINER_SECTIONS_NOT_ASCENDING:
		return ("sections_not_ascending");
	case SMLM_CONTAINER_SECTIONS_OVERLAP:
		return ("sections_overlap");
	case SMLM_CONTAINER_SECTION_PAST_END:
		return ("section_past_end");
	case SMLM_CONTAINER_DUPLICATE_KIND:
		return ("duplicate_kind");
	case SMLM_CONTAINER_MISSING_REQUIRED_KIND:
		return ("missing_required_kind");
	case SMLM_CONTAINER_TRAILING_DATA:
		return ("trailing_data");
	case SMLM_CONTAINER_PADDING_NOT_ZERO:
		return ("padding_not_zero");
	case SMLM_CONTAINER_CRC_MISMATCH:
		return ("crc_mismatch");
	case SMLM_CONTAINER_COST_PROFILE_UNSUPPORTED:
		return ("cost_profile_unsupported");
	case SMLM_CONTAINER_IMPORT_ABI_UNSUPPORTED:
		return ("import_abi_unsupported");
	}
	return ("unknown_container_rule");
}

/*
 * The name of a member as the specification spells it, from the generated
 * list macros, so that no name is written here a second time.
 */
#define	NAME_CASE(enumerator, name)	case enumerator: return (#name);

static const char *
form_rule_name(smlm_image_form_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_FORM_RULE_LIST(NAME_CASE)
	}
	return ("unknown_form_rule");
}

static const char *
shape_rule_name(smlm_image_shape_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_SHAPE_RULE_LIST(NAME_CASE)
	}
	return ("unknown_shape_rule");
}

static const char *
constant_rule_name(smlm_image_constant_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_CONSTANT_RULE_LIST(NAME_CASE)
	}
	return ("unknown_constant_rule");
}

static const char *
root_map_rule_name(smlm_image_root_map_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_ROOT_MAP_RULE_LIST(NAME_CASE)
	}
	return ("unknown_root_map_rule");
}

static const char *
quota_rule_name(smlm_image_quota_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_QUOTA_RULE_LIST(NAME_CASE)
	}
	return ("unknown_quota_rule");
}

static const char *
endpoint_rule_name(smlm_image_endpoint_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_ENDPOINT_RULE_LIST(NAME_CASE)
	}
	return ("unknown_endpoint_rule");
}

static const char *
schema_rule_name(smlm_image_schema_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_SCHEMA_RULE_LIST(NAME_CASE)
	}
	return ("unknown_schema_rule");
}

static const char *
class_rule_name(smlm_isa_class_rule_t rule)
{
	switch (rule) {
	SMLM_ISA_CLASS_RULE_LIST(NAME_CASE)
	}
	return ("unknown_class_rule");
}

static const char *
reason_name(smlm_isa_reason_t reason)
{
	switch (reason) {
	SMLM_ISA_REASON_LIST(NAME_CASE)
	}
	return ("unknown_reason");
}

static const char *
verifier_rule_name(smlm_isa_verifier_rule_t rule)
{
	switch (rule) {
	SMLM_ISA_VERIFIER_RULE_LIST(NAME_CASE)
	}
	return ("unknown_verifier_rule");
}

/*
 * The verdict on code that admission admitted: the verifier's checks at
 * build (verifier.h), with scratch of their own.
 */
static image_verdict_t
verified(const smlm_code_t *admitted)
{
	image_verdict_t v = { .kind = IMAGE_REFUSED, .unverified = true };
	size_t scratch_bytes;
	void *scratch;

	scratch_bytes = smlm_verifier_scratch_bytes(admitted);
	/* malloc(0) may return NULL; one byte more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	if (scratch == NULL)
		return ((image_verdict_t){ .kind = IMAGE_UNJUDGED,
		    .unjudged = "out of memory" });
	switch (smlm_verify_code(admitted, scratch, scratch_bytes, &v.breach)) {
	case SMLM_VERIFIED:
		v = (image_verdict_t){ .kind = IMAGE_ADMITTED };
		break;
	case SMLM_BREACHED:
		break;
	case SMLM_VERIFIER_SCRATCH_TOO_SMALL:
	default:
		/* The memory lent is what the verifier asked for: a tool bug. */
		v = (image_verdict_t){ .kind = IMAGE_UNJUDGED,
		    .unjudged = "the verifier asked for more memory than it "
		    "measured" };
		break;
	}
	free(scratch);
	return (v);
}

image_verdict_t
image_judge(smlm_isa_role_t role, const smlm_kind_t kinds[], uint32_t count,
    const uint8_t *bytes, size_t size)
{
	image_verdict_t v = { .kind = IMAGE_REFUSED };
	smlm_container_t image;
	smlm_code_storage_t storage;
	const smlm_code_t *admitted;
	smlm_sections_t sections;
	const smlm_kind_t **needs;
	size_t scratch_bytes;
	uint32_t *starts;
	void *scratch;

	/* The image's sections are ranges of bytes. */
	v.container = smlm_container_read(bytes, size, &image);
	if (v.container != SMLM_CONTAINER_ACCEPTED)
		return (v);

	sections = smlm_image_sections(&image);
	sections.start_words =
	    smlm_admission_start_words(sections.constants_bytes);
	scratch_bytes = smlm_admission_scratch_bytes(&sections);
	/* malloc(0) may return NULL; one byte more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	starts = calloc(sections.start_words + 1, sizeof(*starts));
	sections.starts = starts;
	sections.kinds = kinds;
	sections.kind_count = count;
	/* A need takes more bytes of the section than its kind's address here. */
	needs = calloc(sections.quotas_bytes / SMLM_IMAGE_PROCESS_NEED_SIZE + 1,
	    sizeof(*needs));
	sections.needs = needs;
	sections.need_room = (uint32_t)(sections.quotas_bytes /
	    SMLM_IMAGE_PROCESS_NEED_SIZE);
	if (scratch == NULL || starts == NULL || needs == NULL) {
		free(needs);
		free(scratch);
		free(starts);
		return ((image_verdict_t){ .kind = IMAGE_UNJUDGED,
		    .unjudged = "out of memory" });
	}
	switch (smlm_admit(role, &sections, scratch, scratch_bytes, &storage,
	    &admitted, &v.refusal)) {
	case SMLM_ADMITTED:
		free(scratch);
		v = verified(admitted);
		if (v.kind == IMAGE_ADMITTED)
			v.sections = smlm_image_sections(&image);
		free(starts);
		free(needs);
		return (v);
	case SMLM_REFUSED:
		switch (v.refusal.kind) {
		case SMLM_REFUSAL_FORM:
		case SMLM_REFUSAL_SHAPE:
		case SMLM_REFUSAL_CONSTANT:
		case SMLM_REFUSAL_ROOT_MAP:
		case SMLM_REFUSAL_QUOTA:
		case SMLM_REFUSAL_CLASS:
		case SMLM_REFUSAL_SCHEMA:
		case SMLM_REFUSAL_ENDPOINT:
		case SMLM_REFUSAL_INSTRUCTION:
			break;
		default:
			v = (image_verdict_t){ .kind = IMAGE_UNJUDGED,
			    .unjudged = "admission gave a refusal of no known "
			    "kind" };
			break;
		}
		break;
	case SMLM_SCRATCH_TOO_SMALL:
	case SMLM_STARTS_TOO_SMALL:
	case SMLM_NEEDS_TOO_SMALL:
	default:
		/* The memory lent is what admission asked for: a tool bug. */
		v = (image_verdict_t){ .kind = IMAGE_UNJUDGED,
		    .unjudged = "admission asked for more memory than it "
		    "measured" };
		break;
	}
	free(scratch);
	free(starts);
	free(needs);
	return (v);
}

void
image_verdict_put(FILE *stream, const image_verdict_t *v)
{
	switch (v->kind) {
	case IMAGE_ADMITTED:
		fputs("admitted", stream);
		return;
	case IMAGE_UNJUDGED:
		fprintf(stream, "no verdict: %s", v->unjudged);
		return;
	case IMAGE_REFUSED:
		break;
	}
	if (v->unverified && v->breach.kind == SMLM_BREACH_CONSTANT) {
		fprintf(stream, "refused: %s, constant at %lu",
		    constant_rule_name(v->breach.constant.rule),
		    (unsigned long)v->breach.constant.offset);
		return;
	}
	if (v->unverified) {
		fprintf(stream, "refused: %s, function %lu, pc %lu",
		    verifier_rule_name(v->breach.instruction.rule),
		    (unsigned long)v->breach.instruction.function.raw,
		    (unsigned long)v->breach.instruction.pc.raw);
		return;
	}
	if (v->container != SMLM_CONTAINER_ACCEPTED) {
		fprintf(stream, "refused: %s",
		    container_rule_name(v->container));
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_FORM) {
		fprintf(stream, "refused: %s",
		    form_rule_name(v->refusal.form.rule));
		if (v->refusal.form.names_function)
			fprintf(stream, ", function %lu",
			    (unsigned long)v->refusal.form.function.raw);
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_CONSTANT) {
		fprintf(stream, "refused: %s",
		    constant_rule_name(v->refusal.constant.rule));
		if (v->refusal.constant.names_constant)
			fprintf(stream, ", constant at %lu",
			    (unsigned long)v->refusal.constant.offset);
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_ROOT_MAP) {
		fprintf(stream, "refused: %s",
		    root_map_rule_name(v->refusal.root_map.rule));
		if (v->refusal.root_map.names_entry)
			fprintf(stream, ", map entry %lu",
			    (unsigned long)v->refusal.root_map.entry);
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_QUOTA) {
		fprintf(stream, "refused: %s",
		    quota_rule_name(v->refusal.quota.rule));
		if (v->refusal.quota.names_class)
			fprintf(stream, ", process class %lu", (unsigned long)
			    v->refusal.quota.class_index);
		if (v->refusal.quota.names_restart)
			fprintf(stream, ", restart %lu", (unsigned long)
			    v->refusal.quota.restart_index);
		if (v->refusal.quota.names_need)
			fprintf(stream, ", need %lu", (unsigned long)
			    v->refusal.quota.need_index);
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_CLASS) {
		fprintf(stream, "refused: %s, process class %lu",
		    class_rule_name(v->refusal.class.rule),
		    (unsigned long)v->refusal.class.class_index);
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_ENDPOINT) {
		fprintf(stream, "refused: %s, class %lu",
		    endpoint_rule_name(v->refusal.endpoint.rule),
		    (unsigned long)v->refusal.endpoint.class_index);
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_SCHEMA) {
		fprintf(stream, "refused: %s",
		    schema_rule_name(v->refusal.schema.rule));
		if (v->refusal.schema.names_descriptor)
			fprintf(stream, ", descriptor %lu",
			    (unsigned long)v->refusal.schema.descriptor);
		if (v->refusal.schema.names_word)
			fprintf(stream, ", word %lu",
			    (unsigned long)v->refusal.schema.word);
		return;
	}
	if (v->refusal.kind == SMLM_REFUSAL_SHAPE) {
		fprintf(stream, "refused: %s",
		    shape_rule_name(v->refusal.shape.rule));
		if (v->refusal.shape.names_shape)
			fprintf(stream, ", shape %lu",
			    (unsigned long)v->refusal.shape.shape.raw);
		return;
	}
	fprintf(stream, "refused: %s, function %lu, pc %lu",
	    reason_name(v->refusal.instruction.rule),
	    (unsigned long)v->refusal.instruction.function.raw,
	    (unsigned long)v->refusal.instruction.pc.raw);
}
