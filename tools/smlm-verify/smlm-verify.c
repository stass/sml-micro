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
 * input: each is read once into memory the tool owns, and nothing of their
 * bytes is ever printed.  A path in a diagnostic is the user's text, not
 * the tool's, and reaches the terminal only through put_untrusted(), the
 * tool's one escaping funnel.
 */

#include <sys/stat.h>

#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "admission.h"
#include "smlm_image.h"
#include "smlm_isa.h"

/* The exit statuses. */
enum {
	VERDICT_ADMITTED = 0,
	VERDICT_REFUSED = 1,
	VERDICT_NONE = 2,
};

/*
 * Text the user or a file system gave the tool.  Only put_untrusted()
 * reads it, so it reaches a stream escaped or not at all.
 */
typedef struct untrusted_text {
	const char	*bytes;
} untrusted_text_t;

/* A section read from its file into memory the tool owns. */
typedef struct section_file {
	uint8_t	*bytes;
	size_t	 size;
} section_file_t;

static void		 complain_about(untrusted_text_t path);
static const char	*form_rule_name(smlm_image_form_rule_t rule);
static void		 put_untrusted(FILE *stream, untrusted_text_t text);
static bool		 read_section(untrusted_text_t path, size_t cap,
			    section_file_t *out);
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

/*
 * The one escaping funnel: every byte of printable ASCII but the
 * backslash as itself, the backslash as "\\" and every other byte as
 * "\xHH".  Controls (C0, C1), bidirectional overrides, invisible format
 * characters and invalid UTF-8 all lie outside printable ASCII, so none of
 * them reaches the stream as itself; a name outside ASCII is shown escaped
 * too, which a diagnostic can afford.
 */
static void
put_untrusted(FILE *stream, untrusted_text_t text)
{
	const unsigned char *p;

	for (p = (const unsigned char *)text.bytes; *p != '\0'; p++) {
		if (*p == '\\')
			fputs("\\\\", stream);
		else if (*p >= 0x20 && *p <= 0x7e)
			fputc(*p, stream);
		else
			fprintf(stream, "\\x%02x", *p);
	}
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

/* Prints "smlm-verify: PATH: " to standard error, the path escaped. */
static void
complain_about(untrusted_text_t path)
{
	fputs("smlm-verify: ", stderr);
	put_untrusted(stderr, path);
	fputs(": ", stderr);
}

/*
 * Reads the regular file at path into memory the tool allocates, whole or
 * up to cap bytes, or prints why it cannot and returns false.  The caller
 * sets cap one code unit or function word past the most a section of its
 * kind may hold, so that a longer file still reaches admission as a
 * section too large, which admission refuses by its own rule on the
 * section's size (spec/image), as it would refuse the whole file: the cap
 * bounds the memory a file can take and judges nothing.  The file is
 * opened without blocking, so a FIFO or a device named in its place does
 * not stop the tool, and is read once: should it grow or shrink while
 * being read, so that what was read is not what its size promised, it is
 * refused rather than judged on a part.
 */
static bool
read_section(untrusted_text_t path, size_t cap, section_file_t *out)
{
	struct stat st;
	uint8_t *bytes;
	size_t capacity, got, want;
	ssize_t n;
	bool longer;
	int fd, error;

	fd = open(path.bytes, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
	if (fd < 0) {
		error = errno;
		complain_about(path);
		fprintf(stderr, "%s\n", strerror(error));
		return (false);
	}
	if (fstat(fd, &st) != 0) {
		error = errno;
		complain_about(path);
		fprintf(stderr, "%s\n", strerror(error));
		(void)close(fd);
		return (false);
	}
	if (!S_ISREG(st.st_mode)) {
		complain_about(path);
		fputs("not a regular file\n", stderr);
		(void)close(fd);
		return (false);
	}
	if (st.st_size < 0) {
		complain_about(path);
		fputs("has a negative size\n", stderr);
		(void)close(fd);
		return (false);
	}
	longer = (uintmax_t)st.st_size > cap;
	want = longer ? cap : (size_t)st.st_size;

	/*
	 * One byte more than wanted: for a file of at most cap bytes, to see
	 * it grow; for a longer one, to see it is still longer than cap.
	 */
	capacity = want + 1;
	bytes = malloc(capacity);
	if (bytes == NULL) {
		complain_about(path);
		fputs("out of memory\n", stderr);
		(void)close(fd);
		return (false);
	}
	got = 0;
	while (got < capacity) {
		n = read(fd, bytes + got, capacity - got);
		if (n == 0)
			break;
		if (n < 0) {
			if (errno == EINTR)
				continue;
			error = errno;
			complain_about(path);
			fprintf(stderr, "%s\n", strerror(error));
			free(bytes);
			(void)close(fd);
			return (false);
		}
		got += (size_t)n;
	}
	(void)close(fd);
	if (got != (longer ? capacity : want)) {
		complain_about(path);
		fputs("changed while being read\n", stderr);
		free(bytes);
		return (false);
	}
	out->bytes = bytes;
	out->size = want;
	return (true);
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
	smlm_image_word_info_t word = { .bytes = 0 };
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

	/*
	 * The caps of read_section(): one function word or code unit past the
	 * most each section may hold (spec/image).  A table without the
	 * function word's row would make a cap of no bytes, which would hide
	 * a table from admission, so it is no verdict.
	 */
	if (!smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word) ||
	    word.bytes == 0 ||
	    ckd_mul(&table_cap, (size_t)SMLM_IMAGE_MAX_FUNCTIONS + 1,
	    (size_t)word.bytes) ||
	    ckd_mul(&code_cap, (size_t)SMLM_IMAGE_MAX_CODE_UNITS + 1,
	    (size_t)SMLM_ISA_CODE_UNIT_BYTES)) {
		fputs("smlm-verify: the generated tables give no bound on a "
		    "section\n", stderr);
		return (VERDICT_NONE);
	}

	status = VERDICT_NONE;
	if (read_section((untrusted_text_t){ argv[2] }, table_cap, &table) &&
	    read_section((untrusted_text_t){ argv[3] }, code_cap, &code))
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
