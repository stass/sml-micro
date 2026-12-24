/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm-verify: the verifier as a host tool.  It judges an image by the
 * runtime's container reader,
 * admission and the verifier's checks at build and by nothing else, so an
 * image it admits is one a load on the device admits:
 *
 *	smlm-verify [--kinds KINDS] ROLE IMAGE
 *
 * ROLE is a role of spec/isa (app, or test for the hand-assembled code of
 * the tests, which alone may hold HALT); IMAGE is a file holding an image
 * (container version 1).  KINDS is the table of kinds that smlmc kinds writes
 * (kinds_file.h), without which an image that needs a device is refused.  The
 * container reader (container.h) judges its
 * header and directory; admission then judges its quota section, function
 * table, code section, shape section, constant section, schema section and
 * root-map table; the
 * verifier (verifier.h) then judges the admitted code by the rules a load
 * does not run.  The debug metadata has no reader yet, so nothing judges its
 * contents.  The judging and the
 * verdict's words are verdict.h's, which smlm shares.
 *
 * The verdict is one line on standard output, and the exit status says
 * which it is:
 *
 *	0  admitted         "admitted"
 *	1  refused          "refused: RULE", then ", function F" where the
 *	                    rule names a function, then ", pc P" for an
 *	                    instruction rule
 *	2  no verdict       a usage error, or a file that cannot be read, is
 *	                    no regular file or changes while it is read; a
 *	                    diagnostic on standard error
 *
 * The image is untrusted input, read by the host tools' one reader of files
 * (section_file.h) once into memory the tool owns, and nothing of its bytes
 * is ever printed.  A path in a diagnostic is the user's text, not the
 * tool's, and reaches the terminal only through put_untrusted(), the tools'
 * one escaping funnel.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "kinds_file.h"
#include "section_file.h"
#include "smlm_isa.h"
#include "verdict.h"

/* The tool's name, which starts every diagnostic. */
#define	TOOL	"smlm-verify"

/* The exit statuses. */
enum {
	VERDICT_ADMITTED = 0,
	VERDICT_REFUSED = 1,
	VERDICT_NONE = 2,
};

static bool		 role_named(const char *word, smlm_isa_role_t *role);
static void		 usage(void);
static bool		 kinds_named(const char *path, kinds_table_t *kinds);

static bool
role_named(const char *word, smlm_isa_role_t *role)
{
#define	ROLE_MATCH(enumerator, name)					\
	if (strcmp(word, #name) == 0) {					\
		*role = (enumerator);					\
		return (true);						\
	}
	SMLM_ISA_ROLE_LIST(ROLE_MATCH)
#undef	ROLE_MATCH
	return (false);
}

static void
usage(void)
{
	fputs("usage: smlm-verify [--kinds KINDS] ROLE IMAGE\n"
	    "ROLE is one of:", stderr);
#define	ROLE_WORD(enumerator, name)	fputs(" " #name, stderr);
	SMLM_ISA_ROLE_LIST(ROLE_WORD)
#undef	ROLE_WORD
	fputc('\n', stderr);
}

/* The table in the file at path, or false with a diagnostic. */
static bool
kinds_named(const char *path, kinds_table_t *kinds)
{
	section_file_t file = { .bytes = NULL };
	const char *why;

	if (!section_read(TOOL, (untrusted_text_t){ path }, KINDS_FILE_MAX, &file))
		return (false);
	why = file.size == KINDS_FILE_MAX ? "the file is too large" :
	    kinds_read(file.bytes, file.size, kinds);
	free(file.bytes);
	if (why == NULL)
		return (true);
	fputs("smlm-verify: ", stderr);
	put_untrusted(stderr, (untrusted_text_t){ path });
	fprintf(stderr, ": %s\n", why);
	return (false);
}

int
main(int argc, char *argv[])
{
	section_file_t file = { .bytes = NULL };
	image_verdict_t verdict;
	smlm_isa_role_t role;
	const char *kinds_path = NULL;
	kinds_table_t kinds = { .kinds = NULL };
	size_t cap;
	int status;

	if (argc > 2 && strcmp(argv[1], "--kinds") == 0) {
		kinds_path = argv[2];
		argc -= 2;
		argv += 2;
	}
	if (argc != 3) {
		usage();
		return (VERDICT_NONE);
	}
	if (!role_named(argv[1], &role)) {
		fputs("smlm-verify: unknown role ", stderr);
		put_untrusted(stderr, (untrusted_text_t){ argv[1] });
		fputc('\n', stderr);
		usage();
		return (VERDICT_NONE);
	}

	if (!image_cap(TOOL, &cap) ||
	    !section_read(TOOL, (untrusted_text_t){ argv[2] }, cap, &file))
		return (VERDICT_NONE);

	/*
	 * A file of cap bytes was cut there: no image is cap bytes long, so
	 * the file is longer than the tool reads, and the reader's verdict on
	 * its first cap bytes would name a rule the image may not break.
	 */
	if (file.size == cap) {
		fprintf(stderr, "smlm-verify: the image is larger than %zu bytes, "
		    "the most this tool reads\n", cap - 1);
		free(file.bytes);
		return (VERDICT_NONE);
	}

	if (kinds_path != NULL && !kinds_named(kinds_path, &kinds)) {
		free(file.bytes);
		return (VERDICT_NONE);
	}
	verdict = image_judge(role, kinds.kinds, kinds.count, file.bytes,
	    file.size);
	free(file.bytes);
	kinds_free(&kinds);
	switch (verdict.kind) {
	case IMAGE_ADMITTED:
		status = VERDICT_ADMITTED;
		break;
	case IMAGE_REFUSED:
		status = VERDICT_REFUSED;
		break;
	case IMAGE_UNJUDGED:
	default:
		fputs("smlm-verify: ", stderr);
		image_verdict_put(stderr, &verdict);
		fputc('\n', stderr);
		return (VERDICT_NONE);
	}
	image_verdict_put(stdout, &verdict);
	putchar('\n');

	/* A verdict that did not reach its stream is no verdict. */
	if (fflush(stdout) != 0 || ferror(stdout)) {
		fputs("smlm-verify: cannot write the verdict\n", stderr);
		return (VERDICT_NONE);
	}
	return (status);
}
