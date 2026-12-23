/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm-inspect: what an image holds, as text for a reader.
 *
 *	smlm-inspect IMAGE
 *
 * IMAGE is a file holding an image (container version 1).  The container
 * reader (container.h) finds its sections, and the tool shows the message
 * descriptors of its schema section (schema_text.h).  It judges nothing a
 * load judges: an image it shows may be refused, by smlm-verify and by a
 * device alike.
 *
 * The exit status is 0 when the text was written, 1 when the image or its
 * schema section cannot be read as one, with the reason on standard error and
 * no text, and 2 for a usage error or a file that cannot be read.
 *
 * The image is untrusted input.  Only numbers read from it are printed, and
 * names of the format itself; the path in a diagnostic is the user's text and
 * reaches the terminal through put_untrusted().
 */

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

#include "container.h"
#include "schema_text.h"
#include "section_file.h"

#define	TOOL	"smlm-inspect"

enum {
	SHOWN = 0,
	NOT_READ = 1,
	NO_ANSWER = 2,
};

static int	 show(const uint8_t *image, size_t size);

static int
show(const uint8_t *image, size_t size)
{
	smlm_container_t container;
	smlm_container_section_t schemas;
	smlm_container_rule_t rule;
	schema_fault_t fault;

	rule = smlm_container_read(image, size, &container);
	if (rule != SMLM_CONTAINER_ACCEPTED) {
		fprintf(stderr, TOOL ": not an image: container rule %d\n",
		    (int)rule);
		return (NOT_READ);
	}
	schemas = smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS);
	if (!schema_text(schemas.bytes, schemas.size, NULL, &fault)) {
		fprintf(stderr, TOOL ": the schema section, word %" PRIu32
		    ": %s\n", fault.word, fault.what);
		return (NOT_READ);
	}
	(void)schema_text(schemas.bytes, schemas.size, stdout, &fault);
	if (fflush(stdout) != 0 || ferror(stdout)) {
		fputs(TOOL ": cannot write the text\n", stderr);
		return (NO_ANSWER);
	}
	return (SHOWN);
}

int
main(int argc, char *argv[])
{
	section_file_t file = { .bytes = NULL };
	size_t cap;
	int status;

	if (argc != 2) {
		fputs("usage: " TOOL " IMAGE\n", stderr);
		return (NO_ANSWER);
	}
	if (!image_cap(TOOL, &cap) ||
	    !section_read(TOOL, (untrusted_text_t){ argv[1] }, cap, &file))
		return (NO_ANSWER);
	status = show(file.bytes, file.size);
	free(file.bytes);
	return (status);
}
