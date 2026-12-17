/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm-verify: the verifier as a host tool (design section 10,
 * "Verification").  It judges code by the runtime's admission and by
 * nothing else, so its verdict is the one a load on the device gives:
 *
 *	smlm-verify ROLE FUNCTIONS CODE
 *
 * ROLE is a role of spec/isa (app, or test for the hand-assembled code of
 * the tests, which alone may hold HALT); FUNCTIONS and CODE are files
 * holding the bytes of a function table and of a code section, the two
 * sections the runtime has a reader for; the tool takes no image container
 * (tracker smlm_verify_reads_sections).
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
 * instruction rule), from the generated tables.  The files are untrusted
 * input, read by the host tools' one reader of section files
 * (section_file.h): each is read once into memory the tool owns, and
 * nothing of their bytes is ever printed.  A path in a diagnostic is the
 * user's text, not the tool's, and reaches the terminal only through
 * put_untrusted(), the tools' one escaping funnel.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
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

static const char	*form_rule_name(smlm_image_form_rule_t rule);
static const char	*reason_name(smlm_isa_reason_t reason);
static bool		 role_named(const char *word, smlm_isa_role_t *role);
static void		 usage(void);
static int		 verify(smlm_isa_role_t role,
			    const section_file_t *table,
			    const section_file_t *code);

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
	fputs("usage: smlm-verify ROLE FUNCTIONS CODE\nROLE is one of:",
	    stderr);
#define	ROLE_WORD(enumerator, name)	fputs(" " #name, stderr);
	SMLM_ISA_ROLE_LIST(ROLE_WORD)
#undef	ROLE_WORD
	fputc('\n', stderr);
}

/*
 * Admits the two sections in the role and prints the verdict; returns the
 * exit status.  Admission is the judge: this only lends it the memory it
 * asks for and prints what it found.
 */
static int
verify(smlm_isa_role_t role, const section_file_t *table,
    const section_file_t *code)
{
	smlm_sections_t sections = {
		.table = table->bytes,
		.code = code->bytes,
		.table_bytes = table->size,
		.code_bytes = code->size,
	};
	smlm_code_storage_t storage;
	const smlm_code_t *admitted;
	smlm_refusal_t refusal;
	smlm_admission_outcome_t outcome;
	size_t scratch_bytes;
	void *scratch;

	scratch_bytes = smlm_admission_scratch_bytes(code->size);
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
	section_file_t table = { .bytes = NULL }, code = { .bytes = NULL };
	smlm_isa_role_t role;
	size_t table_cap, code_cap;
	int status;

	if (argc != 4) {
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

	if (!section_caps(TOOL, &table_cap, &code_cap))
		return (VERDICT_NONE);

	status = VERDICT_NONE;
	if (section_read(TOOL, (untrusted_text_t){ argv[2] }, table_cap,
	    &table) &&
	    section_read(TOOL, (untrusted_text_t){ argv[3] }, code_cap, &code))
		status = verify(role, &table, &code);
	free(table.bytes);
	free(code.bytes);

	/* A verdict that did not reach its stream is no verdict. */
	if (fflush(stdout) != 0 || ferror(stdout)) {
		fputs("smlm-verify: cannot write the verdict\n", stderr);
		return (VERDICT_NONE);
	}
	return (status);
}
