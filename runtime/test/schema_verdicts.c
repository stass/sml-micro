/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The verdicts of admission on schema sections, for schema_admission.rb.
 *
 *   schema_verdicts < FRAMES
 *
 * FRAMES holds a frame of fuzz_tables.h for each: its size in four bytes,
 * least significant first, and its bytes.  A line is printed for each:
 * "admitted", or the rule, the descriptor and the word of the refusal.
 */

#include <stdio.h>
#include <stdlib.h>

#include "fuzz_tables.h"
#include "load.h"
#include "smlm_image.h"

#define	NAME_CASE(rule, name)						\
	case rule:							\
		return (#name);

static const char *
rule_name(smlm_image_schema_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_SCHEMA_RULE_LIST(NAME_CASE)
	}
	return ("no_rule");
}

int
main(void)
{
	smlm_refusal_t refusal;
	uint8_t head[4], *frame;
	uint32_t size;

	while (fread(head, 1, sizeof(head), stdin) == sizeof(head)) {
		size = smlm_load_le(head, sizeof(head));
		frame = malloc((size_t)size + 1);
		if (frame == NULL || fread(frame, 1, size, stdin) != size) {
			fprintf(stderr, "schema_verdicts: a frame cut short\n");
			return (1);
		}
		if (smlm_fuzz_tables(frame, size, &refusal) == SMLM_ADMITTED)
			printf("admitted\n");
		else if (refusal.kind != SMLM_REFUSAL_SCHEMA)
			printf("refused before its schemas\n");
		else
			printf("%s %lu %lu\n", rule_name(refusal.schema.rule),
			    (unsigned long)refusal.schema.descriptor,
			    (unsigned long)refusal.schema.word);
		free(frame);
	}
	return (0);
}
