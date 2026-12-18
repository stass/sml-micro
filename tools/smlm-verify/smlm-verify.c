/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm-verify: the verifier as a host tool (design section 10,
 * "Verification").  It judges an image by the runtime's container reader
 * and admission and by nothing else, so its verdict is the one a load on
 * the device gives:
 *
 *	smlm-verify ROLE IMAGE
 *
 * ROLE is a role of spec/isa (app, or test for the hand-assembled code of
 * the tests, which alone may hold HALT); IMAGE is a file holding an image
 * (container version 1).  The container reader (container.h) judges its
 * header and directory; admission then judges its function table and code
 * section.  The other sections (shapes, constants, message schemas,
 * imports, quotas and process classes, root maps, debug metadata) have no
 * reader yet, so nothing judges their contents (tracker
 * smlm_verify_reads_sections).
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
 * RULE is the rule's name in spec/image (a rule on form) or spec/isa (an
 * instruction rule), from the generated tables; or, for a rule of the
 * container reader, its name in container.h in lower case without the
 * prefix (crc_mismatch for SMLM_CONTAINER_CRC_MISMATCH), since the reader
 * exports no names and spec/image states only some of its rules (tracker
 * image_spec_container_refusals).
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

#include "admission.h"
#include "container.h"
#include "section_file.h"
#include "smlm_image.h"
#include "smlm_isa.h"

/* The tool's name, which starts every diagnostic. */
#define	TOOL	"smlm-verify"

/* The exit statuses. */
enum {
	VERDICT_ADMITTED = 0,
	VERDICT_REFUSED = 1,
	VERDICT_NONE = 2,
};

static const char	*container_rule_name(smlm_container_rule_t rule);
static const char	*form_rule_name(smlm_image_form_rule_t rule);
static const char	*reason_name(smlm_isa_reason_t reason);
static bool		 role_named(const char *word, smlm_isa_role_t *role);
static void		 usage(void);
static int		 verify(smlm_isa_role_t role,
			    const smlm_container_t *image);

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
reason_name(smlm_isa_reason_t reason)
{
	switch (reason) {
	SMLM_ISA_REASON_LIST(NAME_CASE)
	}
	return ("unknown_reason");
}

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

/*
 * Admits the function table and code section of an image the container
 * reader accepted, in the role, and prints the verdict; returns the exit
 * status.  Admission is the judge: this only lends it the memory it asks
 * for and prints what it found.
 */
static int
verify(smlm_isa_role_t role, const smlm_container_t *image)
{
	const smlm_container_section_t table = smlm_container_section(image,
	    SMLM_IMAGE_SECTION_KIND_FUNCTIONS);
	const smlm_container_section_t code = smlm_container_section(image,
	    SMLM_IMAGE_SECTION_KIND_CODE);
	smlm_sections_t sections = {
		.table = table.bytes,
		.code = code.bytes,
		.table_bytes = table.size,
		.code_bytes = code.size,
	};
	smlm_code_storage_t storage;
	const smlm_code_t *admitted;
	smlm_refusal_t refusal;
	smlm_admission_outcome_t outcome;
	size_t scratch_bytes;
	void *scratch;

	scratch_bytes = smlm_admission_scratch_bytes(code.size);
	/* malloc(0) may return NULL; one byte more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	if (scratch == NULL) {
		fputs("smlm-verify: out of memory\n", stderr);
		return (VERDICT_NONE);
	}
	outcome = smlm_admit(role, &sections, scratch, scratch_bytes, NULL, 0,
	    &storage, &admitted, &refusal);
	free(scratch);

	switch (outcome) {
	case SMLM_ADMITTED:
		puts("admitted");
		return (VERDICT_ADMITTED);
	case SMLM_REFUSED:
		break;
	case SMLM_SCRATCH_TOO_SMALL:
	case SMLM_ADVANCES_TOO_SMALL:
	default:
		/* The memory lent is what admission asked for: a tool bug. */
		fprintf(stderr, "smlm-verify: admission gave no verdict "
		    "(outcome %d)\n", (int)outcome);
		return (VERDICT_NONE);
	}

	switch (refusal.kind) {
	case SMLM_REFUSAL_FORM:
		printf("refused: %s", form_rule_name(refusal.form.rule));
		if (refusal.form.names_function)
			printf(", function %lu",
			    (unsigned long)refusal.form.function.raw);
		break;
	case SMLM_REFUSAL_INSTRUCTION:
		printf("refused: %s, function %lu, pc %lu",
		    reason_name(refusal.instruction.rule),
		    (unsigned long)refusal.instruction.function.raw,
		    (unsigned long)refusal.instruction.pc.raw);
		break;
	default:
		fprintf(stderr, "smlm-verify: admission gave a refusal of no "
		    "known kind (%d)\n", (int)refusal.kind);
		return (VERDICT_NONE);
	}
	putchar('\n');
	return (VERDICT_REFUSED);
}

int
main(int argc, char *argv[])
{
	section_file_t file = { .bytes = NULL };
	smlm_container_t image;
	smlm_container_rule_t rule;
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

	/* The image's sections are ranges of file.bytes, freed after them. */
	rule = smlm_container_read(file.bytes, file.size, &image);
	if (rule == SMLM_CONTAINER_ACCEPTED) {
		status = verify(role, &image);
	} else {
		printf("refused: %s\n", container_rule_name(rule));
		status = VERDICT_REFUSED;
	}
	free(file.bytes);

	/* A verdict that did not reach its stream is no verdict. */
	if (fflush(stdout) != 0 || ferror(stdout)) {
		fputs("smlm-verify: cannot write the verdict\n", stderr);
		return (VERDICT_NONE);
	}
	return (status);
}
