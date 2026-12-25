/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <inttypes.h>
#include <string.h>

#include "container.h"
#include "fault_words.h"
#include "load.h"
#include "section_file.h"
#include "smlm_image.h"
#include "smlm_isa.h"

/* The text, which no zero byte ends, through the funnel in pieces. */
static void
put_name(FILE *to, source_name_t name)
{
#ifndef SMLM_BOARD_SEED_RAW_SOURCE_NAME
	char piece[64];
	size_t count;

	for (size_t at = 0; at < name.length; at += count) {
		count = name.length - at;
		if (count > sizeof(piece) - 1)
			count = sizeof(piece) - 1;
		memcpy(piece, name.untrusted + at, count);
		piece[count] = '\0';
		put_untrusted(to, (untrusted_text_t){ piece });
	}
#else
	fwrite(name.untrusted, 1, name.length, to);
#endif
}

/* ---- the image ------------------------------------------------------------- */

void
fault_image_read(fault_image_t *out, const uint8_t *image, size_t size)
{
	const smlm_container_section_t *debug, *quotas;
	smlm_container_t container;

	*out = (fault_image_t){ .has_debug = false };
	if (smlm_container_read(image, size, &container) !=
	    SMLM_CONTAINER_ACCEPTED)
		return;
	quotas = &container.sections[
	    SMLM_IMAGE_SECTION_KIND_NEEDS_QUOTAS_AND_PROCESS_CLASSES - 1];
	if (SMLM_IMAGE_APP_QUOTA_SIZE + (uint64_t)container.process_classes *
	    SMLM_IMAGE_PROCESS_CLASS_SIZE <= quotas->size) {
		out->classes = quotas->bytes + SMLM_IMAGE_APP_QUOTA_SIZE;
		out->class_count = container.process_classes;
	}
	debug = &container.sections[SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA - 1];
	out->has_debug = container.debug;
	if (container.debug)
		(void)source_map_read(&out->lines, debug->bytes, debug->size);
}

/* ---- the fault ------------------------------------------------------------- */

static smlm_isa_fault_t
fault_of(const char *name)
{
#define	SAME_NAME(enumerator, text)					\
	if (strcmp(name, #text) == 0)					\
		return (enumerator);
	SMLM_ISA_FAULT_LIST(SAME_NAME)
#undef SAME_NAME
	return (0);
}

/* What a process did, or NULL for a name of no fault. */
static const char *
what_it_did(const char *name)
{
	switch (fault_of(name)) {
	case SMLM_ISA_FAULT_OVERFLOW:
		return ("a number left the range of its type (Overflow)");
	case SMLM_ISA_FAULT_DIVIDE_BY_ZERO:
		return ("it divided by zero (DivideByZero)");
	case SMLM_ISA_FAULT_BOUNDS:
		return ("it went past the end of something (Bounds)");
	case SMLM_ISA_FAULT_REGION_LIMIT:
		return ("a region was full (RegionLimit)");
	case SMLM_ISA_FAULT_HEAP_LIMIT:
		return ("it ran out of heap (HeapLimit)");
	case SMLM_ISA_FAULT_OBJECT_TOO_LARGE:
		return ("it made a value that is too large (ObjectTooLarge)");
	case SMLM_ISA_FAULT_STACK_LIMIT:
		return ("it ran out of stack (StackLimit)");
	case SMLM_ISA_FAULT_LOAN_EXPIRED:
		return ("it used a buffer after its loan ended (LoanExpired)");
	case SMLM_ISA_FAULT_QUOTA:
		return ("it passed one of its limits (Quota)");
	case SMLM_ISA_FAULT_UNREACHABLE:
		return ("it came to a place that it calls unreachable "
		    "(Unreachable)");
	case SMLM_ISA_FAULT_BAD_MESSAGE:
		return ("a message was not of its type (BadMessage)");
	}
	return (NULL);
}

static void
say_who(FILE *to, const project_t *project, const fault_told_t *fault)
{
	if (project != NULL && fault->class_number < project->class_count) {
		fputs("he process ", to);
		put_untrusted(to, (untrusted_text_t){
		    project->classes[fault->class_number].name_untrusted });
	} else {
		fprintf(to, "he process %" PRIu32, fault->process);
	}
}

/*
 * ", in nth, basis/list.sml:12, reached from main": where in the library the
 * program was, and the function of its own that the line named is in.  That line
 * need not be the call: one in tail position leaves no trace, and code that
 * several calls share does not tell which was made.
 */
static void
say_library(FILE *to, const source_stop_t *stop)
{
	const source_place_t *const at = &stop->at;

	fputs(", in ", to);
	put_name(to, at->function);
	fputs(", ", to);
	put_name(to, at->file);
	fprintf(to, ":%" PRIu32, at->line);
	if (stop->has_own) {
		fputs(", reached from ", to);
		put_name(to, stop->own.function);
	}
}

void
fault_say(FILE *to, const fault_image_t *image, const project_t *project,
    const fault_told_t *fault)
{
	const char *const did = what_it_did(fault->name_untrusted);
	source_stop_t stop = { .has_own = false };
	const bool placed = source_map_stop(&image->lines, fault->offset,
	    fault->callers, fault->caller_count, &stop);

	if (stop.has_own) {
		put_name(to, stop.own.file);
		fprintf(to, ":%" PRIu32 ": t", stop.own.line);
	} else if (fault->image_untrusted != NULL) {
		fputs("smlm: ", to);
		put_untrusted(to, (untrusted_text_t){ fault->image_untrusted });
		fputs(": t", to);
	} else {
		fputc('T', to);
	}
	say_who(to, project, fault);
	fputs(" stopped: ", to);
	if (did != NULL) {
		fputs(did, to);
	} else {
		fputs("it ended by the fault ", to);
		put_untrusted(to, (untrusted_text_t){ fault->name_untrusted });
	}
	if (placed && stop.at.in_library)
		say_library(to, &stop);
	if (!placed)
		fprintf(to, ", at code offset %" PRIu32, fault->offset);
	fputc('.', to);
}

/* ---- a size that ran out --------------------------------------------------- */

/* A memory key of a class: its name to a reader, and where the image has it. */
typedef struct memory_key {
	project_size_key_t	key;
	const char		*name;
	size_t			offset;
} memory_key_t;

/* The key that bounds what the fault ran out of, or NULL. */
static const memory_key_t *
key_of(smlm_isa_fault_t fault)
{
	static const memory_key_t stack = { PROJECT_STACK, "stack",
	    SMLM_IMAGE_PROCESS_CLASS_STACK_BYTES_OFFSET };
	static const memory_key_t heap = { PROJECT_HEAP, "heap",
	    SMLM_IMAGE_PROCESS_CLASS_HEAP_SPACE_BYTES_OFFSET };
	static const memory_key_t scratch = { PROJECT_SCRATCH, "scratch",
	    SMLM_IMAGE_PROCESS_CLASS_SCRATCH_BYTES_OFFSET };

	switch (fault) {
	case SMLM_ISA_FAULT_STACK_LIMIT:
		return (&stack);
	case SMLM_ISA_FAULT_HEAP_LIMIT:
		return (&heap);
	case SMLM_ISA_FAULT_REGION_LIMIT:
		return (&scratch);
	case SMLM_ISA_FAULT_OVERFLOW:
	case SMLM_ISA_FAULT_DIVIDE_BY_ZERO:
	case SMLM_ISA_FAULT_BOUNDS:
	case SMLM_ISA_FAULT_OBJECT_TOO_LARGE:
	case SMLM_ISA_FAULT_LOAN_EXPIRED:
	case SMLM_ISA_FAULT_QUOTA:
	case SMLM_ISA_FAULT_UNREACHABLE:
	case SMLM_ISA_FAULT_BAD_MESSAGE:
		break;
	}
	return (NULL);
}

/*
 * The process slots that share the default memory: every slot of every class
 * that states no heap.
 */
static uint32_t
sharing_slots(const project_t *project)
{
	uint32_t slots = 0;

	for (size_t i = 0; i < project->class_count; i++)
		if (project->classes[i].sizes[PROJECT_HEAP].line == 0)
			slots += project->classes[i].slots;
	return (slots);
}

/*
 * After "To try more", where: in place of the line that states the key, in the
 * class's own table, or in a table that the file is to get.
 */
static void
say_where(FILE *to, const project_t *project, const project_class_t *class,
    uint32_t line)
{
	if (project == NULL) {
		fputs(", write in the project file:\n", to);
		return;
	}
	if (line != 0)
		fprintf(to, ", change line %" PRIu32 " of ", line);
	else if (class->line != 0)
		fprintf(to, ", add to the table on line %" PRIu32 " of ",
		    class->line);
	else
		fputs(", add to ", to);
	put_untrusted(to, (untrusted_text_t){ project->file_untrusted });
	fputs(":\n", to);
}

static void
say_size(FILE *to, const memory_key_t *key, uint32_t bytes,
    const project_t *project, const project_class_t *class)
{
	const uint32_t line = class == NULL ? 0 : class->sizes[key->key].line;
	uint32_t slots;

	fprintf(to, "Its %s is %" PRIu32 " bytes", key->name, bytes);
	if (class != NULL && line == 0) {
		fputs(", the default", to);
		if (key->key == PROJECT_HEAP) {
			slots = sharing_slots(project);
			fprintf(to, " for %s%" PRIu32 " process%s",
			    slots == 1 ? "" : "each of ", slots,
			    slots == 1 ? "" : "es");
		}
	}
	fputc('.', to);
	if (key->key == PROJECT_SCRATCH)
		fputs(" That may be what ran out, or the limit that the program "
		    "gave the region.", to);
	fputs(key->key == PROJECT_HEAP ?
	    " To try more, if the board has room" : " To try more", to);
	say_where(to, class == NULL ? NULL : project, class, line);
	if (class == NULL || class->line == 0)
		fputs("    [[process]]\n", to);
	/* Sizes are whole words, and twice the largest is no size. */
	fprintf(to, "    %s = %" PRIu32 "\n", project_size_names[key->key],
	    bytes > UINT32_MAX / 2 ? UINT32_MAX - 3 : 2 * bytes);
}

void
fault_say_more(FILE *to, const fault_image_t *image, const project_t *project,
    const fault_told_t *fault)
{
	const memory_key_t *const key = key_of(fault_of(fault->name_untrusted));
	const project_class_t *class = NULL;
	const uint8_t *entry;
	uint32_t bytes;

	if (image->lines.run_count == 0)
		fputs(image->has_debug ? "The image's lines of the source are "
		    "damaged. Build it again.\n" : "The image was built without the "
		    "lines of its source. smlmc build --debug keeps them.\n", to);
	if (key == NULL || fault->class_number >= image->class_count)
		return;
	if (project != NULL && fault->class_number < project->class_count)
		class = &project->classes[fault->class_number];
	entry = image->classes + (size_t)fault->class_number *
	    SMLM_IMAGE_PROCESS_CLASS_SIZE;
	bytes = smlm_load_le(entry + key->offset, sizeof(bytes));
	if (bytes != 0)
		say_size(to, key, bytes, project, class);
}
