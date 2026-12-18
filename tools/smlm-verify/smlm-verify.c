/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm-verify: the verifier as a host tool (design section 10,
 * "Verification").  It judges an image by the runtime's container reader,
 * admission and the verifier's checks at build and by nothing else, so an
 * image it admits is one a load on the device admits:
 *
 *	smlm-verify ROLE IMAGE
 *
 * ROLE is a role of spec/isa (app, or test for the hand-assembled code of
 * the tests, which alone may hold HALT); IMAGE is a file holding an image
 * (container version 1).  The container reader (container.h) judges its
 * header and directory; admission then judges its function table, code
 * section and shape section; the verifier (verifier.h) then judges the
 * admitted code by allocation_exceeds_reservation, a rule a load does not
 * run.  The other sections (constants, message schemas,
 * imports, quotas and process classes, root maps, debug metadata) have no
 * reader yet, so nothing judges their contents (tracker
 * smlm_verify_reads_sections).  The judging and the verdict's words are
 * verdict.h's, which smlm shares.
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
	fputs("usage: smlm-verify ROLE IMAGE\nROLE is one of:", stderr);
#define	ROLE_WORD(enumerator, name)	fputs(" " #name, stderr);
	SMLM_ISA_ROLE_LIST(ROLE_WORD)
#undef	ROLE_WORD
	fputc('\n', stderr);
}

int
main(int argc, char *argv[])
{
	section_file_t file = { .bytes = NULL };
	image_verdict_t verdict;
	smlm_isa_role_t role;
	size_t cap;
	int status;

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

	verdict = image_judge(role, file.bytes, file.size);
	free(file.bytes);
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
