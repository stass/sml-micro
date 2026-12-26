/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The smlm-verify tool (tools/smlm-verify/smlm-verify.c) run as a program
 * against its oracles: every vector of smlm_admission_vectors.h, written as
 * one image, gives the verdict and exit status of its specification;
 * sections cut short or one unit past the format's bound for their kind are
 * refused by admission's rule on their size; an image the container reader
 * refuses gives that rule's name, and an image past the tool's cap, however
 * far, is refused by the reader's rule on its total; files no reader can
 * judge (missing, no regular file) and a verdict that cannot be written give
 * a diagnostic and exit status 2, never a crash; and a path in a diagnostic
 * reaches standard error escaped.  The tool is spawned
 * from argv with the test's environment, so in the sanitizer build it runs
 * under the same sanitizers.
 *
 * Each case works in a fresh directory under the test's build directory
 * and removes what it wrote when it passes.
 */

#define	_XOPEN_SOURCE	700
#ifdef __APPLE__
#define	_DARWIN_C_SOURCE	/* mkdtemp */
#endif

#include <sys/stat.h>
#include <sys/wait.h>

#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "admission.h"
#include "assembly.h"
#include "container_samples.h"
#include "sample_devices.h"
#include "section_file.h"
#include "smlm_admission_vectors.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "unit.h"
#include "vectors.h"

#define	VECTOR_COUNT	(sizeof(smlm_vectors) / sizeof(smlm_vectors[0]))
#define	CONSTANT_VECTOR_COUNT \
	(sizeof(smlm_constant_vectors) / sizeof(smlm_constant_vectors[0]))
#define	SHAPED_PROGRAM_COUNT \
	(sizeof(smlm_shaped_programs) / sizeof(smlm_shaped_programs[0]))

/* What a run of the tool gave; out and err hold its two streams. */
typedef struct run {
	int	status;
	char	out[512];
	char	err[1024];
} run_t;

/* A directory a case works in, and the paths of its files. */
typedef struct workdir {
	char	dir[512];
	char	image[600];
	char	out[600];
	char	err[600];
} workdir_t;

extern char **environ;

static bool	make_workdir(workdir_t *w);
static void	remove_workdir(const workdir_t *w);
static bool	write_file(const char *path, const uint8_t *bytes,
		    size_t size);
static bool	write_sample(const char *path, const smlm_sample_t *s);
static bool	write_image(const char *path, const uint8_t *code,
		    size_t code_bytes, const uint8_t *table,
		    size_t table_bytes);
static bool	write_sections(const char *path, const uint8_t *code,
		    size_t code_bytes, const uint8_t *table,
		    size_t table_bytes, const uint8_t *shapes,
		    size_t shapes_bytes, const uint8_t *constants,
		    size_t constants_bytes);
static bool	write_long_image(const char *path, uint32_t code_bytes,
		    uint32_t total, off_t size);
static bool	read_text(const char *path, char *text, size_t room);
static bool	run_tool(const workdir_t *w, const char *const args[],
		    bool writable, run_t *run);
static const char *role_name(smlm_isa_role_t role);
static const char *form_rule_name(smlm_image_form_rule_t rule);
static const char *reason_name(smlm_isa_reason_t reason);
static const char *constant_rule_name(smlm_image_constant_rule_t rule);
static const char *shape_rule_name(smlm_image_shape_rule_t rule);
static bool	expected_line(const smlm_vector_t *v, char *line,
		    size_t room);
static bool	run_vector(const workdir_t *w, const smlm_vector_t *v,
		    run_t *run);

#define	NAME_CASE(enumerator, name)	case enumerator: return (#name);

/*
 * Ends the case unless the run exited with status and printed exactly
 * line, with nothing on standard error: a sanitizer report exits with
 * status 1 too, so the status alone does not tell it from a refusal.
 */
#define	CHECK_VERDICT(unit, run, want_status, want_line) do {		\
	SMLM_CHECK_EQ((unit), (run).status, (want_status));		\
	SMLM_CHECK((unit), strcmp((run).out, (want_line)) == 0);	\
	SMLM_CHECK((unit), strcmp((run).err, "") == 0);			\
} while (0)

static const char *
role_name(smlm_isa_role_t role)
{
	switch (role) {
	SMLM_ISA_ROLE_LIST(NAME_CASE)
	}
	return ("no_role");
}

static const char *
form_rule_name(smlm_image_form_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_FORM_RULE_LIST(NAME_CASE)
	}
	return ("no_form_rule");
}

static const char *
reason_name(smlm_isa_reason_t reason)
{
	switch (reason) {
	SMLM_ISA_REASON_LIST(NAME_CASE)
	}
	return ("no_reason");
}

static const char *
verifier_rule_name(smlm_isa_verifier_rule_t rule)
{
	switch (rule) {
	SMLM_ISA_VERIFIER_RULE_LIST(NAME_CASE)
	}
	return ("no_verifier_rule");
}

static const char *
constant_rule_name(smlm_image_constant_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_CONSTANT_RULE_LIST(NAME_CASE)
	}
	return ("no_constant_rule");
}

static const char *
shape_rule_name(smlm_image_shape_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_SHAPE_RULE_LIST(NAME_CASE)
	}
	return ("no_shape_rule");
}

static bool
make_workdir(workdir_t *w)
{
	int n;

	n = snprintf(w->dir, sizeof(w->dir), "%s/smlm_verify.XXXXXX",
	    SMLM_TEST_DIR);
	if (n < 0 || (size_t)n >= sizeof(w->dir) || mkdtemp(w->dir) == NULL)
		return (false);
	(void)snprintf(w->image, sizeof(w->image), "%s/image", w->dir);
	(void)snprintf(w->out, sizeof(w->out), "%s/out", w->dir);
	(void)snprintf(w->err, sizeof(w->err), "%s/err", w->dir);
	return (true);
}

static void
remove_workdir(const workdir_t *w)
{
	(void)unlink(w->image);
	(void)unlink(w->out);
	(void)unlink(w->err);
	(void)rmdir(w->dir);
}

static bool
write_file(const char *path, const uint8_t *bytes, size_t size)
{
	FILE *f;
	bool ok;

	f = fopen(path, "wb");
	if (f == NULL)
		return (false);
	ok = size == 0 || fwrite(bytes, 1, size, f) == size;
	return (fclose(f) == 0 && ok);
}

/* Writes the image sample s describes to path. */
static bool
write_sample(const char *path, const smlm_sample_t *s)
{
	const size_t size = s->size != 0 ? s->size : s->total;
	uint8_t *bytes;
	bool ok;

	bytes = malloc(size);
	if (bytes == NULL)
		return (false);
	ok = smlm_sample_encode_into(s, bytes, size) == size &&
	    write_file(path, bytes, size);
	free(bytes);
	return (ok);
}

/*
 * Writes to path an image the container reader accepts, holding code,
 * table, shapes and constants as its code section, function table, shape
 * section and constant section and no other contents.
 */
static bool
write_sections(const char *path, const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const uint8_t *shapes,
    size_t shapes_bytes, const uint8_t *constants, size_t constants_bytes)
{
	smlm_sample_t s;

	if (code_bytes > UINT32_MAX / 5 || table_bytes > UINT32_MAX / 5 ||
	    shapes_bytes > UINT32_MAX / 5 || constants_bytes > UINT32_MAX / 5)
		return (false);
	s = smlm_sample_image(code, (uint32_t)code_bytes, table,
	    (uint32_t)table_bytes, shapes, (uint32_t)shapes_bytes, constants,
	    (uint32_t)constants_bytes);
	return (write_sample(path, &s));
}

/* write_sections() with empty shape and constant sections. */
static bool
write_image(const char *path, const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes)
{
	return (write_sections(path, code, code_bytes, table, table_bytes,
	    NULL, 0, NULL, 0));
}

/* The text of the file at path, which must fit room with its NUL. */
static bool
read_text(const char *path, char *text, size_t room)
{
	FILE *f;
	size_t got;

	f = fopen(path, "rb");
	if (f == NULL)
		return (false);
	got = fread(text, 1, room - 1, f);
	text[got] = '\0';
	/* A stream longer than room is no output a case expects. */
	if (fgetc(f) != EOF) {
		(void)fclose(f);
		return (false);
	}
	return (fclose(f) == 0);
}

/*
 * Runs the tool with args (its argv without the program name) and its
 * streams sent to the work directory's out and err files, out opened for
 * reading only when writable is false, so that every write to standard
 * output fails.  (Closing standard output instead would not do: a file the
 * sanitizer runtime opens at start takes its descriptor.)  False when the
 * tool could not be run, or when it ended other than by exiting: a crash
 * is never a verdict.
 */
static bool
run_tool(const workdir_t *w, const char *const args[], bool writable,
    run_t *run)
{
	posix_spawn_file_actions_t actions;
	char *argv[8];
	size_t i;
	pid_t pid;
	int error, wstatus;

	argv[0] = (char *)(uintptr_t)SMLM_VERIFY_TOOL;
	for (i = 0; args[i] != NULL; i++) {
		if (i + 2 >= sizeof(argv) / sizeof(argv[0]))
			return (false);
		argv[i + 1] = (char *)(uintptr_t)args[i];
	}
	argv[i + 1] = NULL;

	if (posix_spawn_file_actions_init(&actions) != 0)
		return (false);
	error = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO,
	    w->out, (writable ? O_WRONLY : O_RDONLY) | O_CREAT | O_TRUNC, 0600);
	if (error == 0)
		error = posix_spawn_file_actions_addopen(&actions,
		    STDERR_FILENO, w->err, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	if (error == 0)
		error = posix_spawn(&pid, SMLM_VERIFY_TOOL, &actions, NULL,
		    argv, environ);
	(void)posix_spawn_file_actions_destroy(&actions);
	if (error != 0)
		return (false);
	while (waitpid(pid, &wstatus, 0) < 0)
		if (errno != EINTR)
			return (false);
	if (!WIFEXITED(wstatus))
		return (false);
	run->status = WEXITSTATUS(wstatus);
	return (read_text(w->out, run->out, sizeof(run->out)) &&
	    read_text(w->err, run->err, sizeof(run->err)));
}

/*
 * The line the tool must print for v: its specification's verdict.  False
 * for a well-formed image, whose specification judges no instruction, and
 * for a verdict of no known kind.
 */
static bool
expected_line(const smlm_vector_t *v, char *line, size_t room)
{
	const smlm_refusal_t *r = &v->refusal;
	int n;

	switch (v->verdict) {
	case SMLM_VECTOR_ADMITTED:
		if (v->verified)
			n = snprintf(line, room, "admitted\n");
		else if (v->breach.kind == SMLM_BREACH_CONSTANT)
			n = snprintf(line, room, "refused: %s, constant at %lu\n",
			    constant_rule_name(v->breach.constant.rule),
			    (unsigned long)v->breach.constant.offset);
		else
			n = snprintf(line, room,
			    "refused: %s, function %lu, pc %lu\n",
			    verifier_rule_name(v->breach.instruction.rule),
			    (unsigned long)v->breach.instruction.function.raw,
			    (unsigned long)v->breach.instruction.pc.raw);
		break;
	case SMLM_VECTOR_REFUSED:
		if (r->kind == SMLM_REFUSAL_INSTRUCTION)
			n = snprintf(line, room,
			    "refused: %s, function %lu, pc %lu\n",
			    reason_name(r->instruction.rule),
			    (unsigned long)r->instruction.function.raw,
			    (unsigned long)r->instruction.pc.raw);
		else if (r->kind == SMLM_REFUSAL_CONSTANT &&
		    r->constant.names_constant)
			n = snprintf(line, room, "refused: %s, constant at %lu\n",
			    constant_rule_name(r->constant.rule),
			    (unsigned long)r->constant.offset);
		else if (r->kind == SMLM_REFUSAL_CONSTANT)
			n = snprintf(line, room, "refused: %s\n",
			    constant_rule_name(r->constant.rule));
		else if (r->kind == SMLM_REFUSAL_SHAPE && r->shape.names_shape)
			n = snprintf(line, room, "refused: %s, shape %lu\n",
			    shape_rule_name(r->shape.rule),
			    (unsigned long)r->shape.shape.raw);
		else if (r->kind == SMLM_REFUSAL_SHAPE)
			n = snprintf(line, room, "refused: %s\n",
			    shape_rule_name(r->shape.rule));
		else if (r->form.names_function)
			n = snprintf(line, room, "refused: %s, function %lu\n",
			    form_rule_name(r->form.rule),
			    (unsigned long)r->form.function.raw);
		else
			n = snprintf(line, room, "refused: %s\n",
			    form_rule_name(r->form.rule));
		break;
	case SMLM_VECTOR_WELL_FORMED:
	default:
		return (false);
	}
	return (n >= 0 && (size_t)n < room);
}

/* Writes v's sections to the work directory as an image and runs the tool. */
static bool
run_vector(const workdir_t *w, const smlm_vector_t *v, run_t *run)
{
	const char *args[] = { role_name(v->role), w->image, NULL };

	return (write_sections(w->image, v->code, v->code_bytes, v->table,
	    v->table_bytes, v->shapes, v->shapes_bytes, v->constants,
	    v->constants_bytes) &&
	    run_tool(w, args, true, run));
}

/*
 * Every program and image of the specifications, with a shape section or
 * without, and every constant sample: admitted ones that the verifier
 * passes print "admitted" and exit 0; refused ones, and admitted ones the
 * verifier refuses (allocation_exceeds_reservation's forbidden samples and
 * constant_reference_not_start's), print exactly
 * their first refusal, by the rule's name in the specification, and exit
 * 1, with nothing on standard error.  A well-formed image, whose
 * specification judges only its form, is admitted or refused by an
 * instruction rule.
 */
static void
test_vectors(smlm_unit_t *unit)
{
	workdir_t w;
	run_t run;
	char want[256];
	size_t i;

	SMLM_CHECK(unit, make_workdir(&w));
	for (i = 0; i < VECTOR_COUNT + SHAPED_PROGRAM_COUNT +
	    CONSTANT_VECTOR_COUNT; i++) {
		const smlm_vector_t *v = i < VECTOR_COUNT ? &smlm_vectors[i] :
		    i < VECTOR_COUNT + SHAPED_PROGRAM_COUNT ?
		    &smlm_shaped_programs[i - VECTOR_COUNT] :
		    &smlm_constant_vectors[i - VECTOR_COUNT -
		    SHAPED_PROGRAM_COUNT];

		SMLM_CHECK(unit, run_vector(&w, v, &run));
		SMLM_CHECK(unit, strcmp(run.err, "") == 0);
		if (v->verdict == SMLM_VECTOR_WELL_FORMED) {
			SMLM_CHECK(unit, (run.status == 0 &&
			    strcmp(run.out, "admitted\n") == 0) ||
			    (run.status == 1 &&
			    strstr(run.out, ", pc ") != NULL));
			continue;
		}
		SMLM_CHECK(unit, expected_line(v, want, sizeof(want)));
		if (strcmp(run.out, want) != 0)
			fprintf(stderr, "%s: got \"%s\", want \"%s\"\n",
			    v->name, run.out, want);
		SMLM_CHECK(unit, strcmp(run.out, want) == 0);
		SMLM_CHECK_EQ(unit, run.status,
		    v->verdict == SMLM_VECTOR_ADMITTED && v->verified ? 0 : 1);
	}
	remove_workdir(&w);
}

/*
 * A section cut short by one byte is refused as admission refuses it, code
 * for its last instruction, the HALT at 22, and a table for its size: the tool
 * judges the section the image holds and no more.
 */
static void
test_truncated(smlm_unit_t *unit)
{
	const smlm_vector_t *v = smlm_vector_named("isa/golden/golden");
	workdir_t w;
	run_t run;
	const char *args[] = { "app", w.image, NULL };

	SMLM_CHECK(unit, v->verdict == SMLM_VECTOR_ADMITTED &&
	    v->code_bytes > 0 && v->table_bytes > 0);
	SMLM_CHECK(unit, make_workdir(&w));

	SMLM_CHECK(unit, write_image(w.image, v->code, v->code_bytes - 1,
	    v->table, v->table_bytes));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1,
	    "refused: truncated_instruction, function 0, pc 22\n");

	SMLM_CHECK(unit, write_image(w.image, v->code, v->code_bytes,
	    v->table, v->table_bytes - 1));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: function_table_size\n");
	remove_workdir(&w);
}

/*
 * An image the container reader accepts reaches admission, and its code is
 * admitted; one the reader refuses gives the reader's rule by name.
 */
static void
test_container(smlm_unit_t *unit)
{
	const smlm_vector_t *v = smlm_vector_named("isa/golden/golden");
	const smlm_named_sample_t *samples;
	const smlm_sample_t *crc = NULL;
	workdir_t w;
	run_t run;
	const char *args[] = { role_name(v->role), w.image, NULL };
	size_t count, i;

	samples = smlm_samples(&count);
	for (i = 0; i < count; i++)
		if (strcmp(samples[i].name, "crc") == 0)
			crc = &samples[i].sample;
	SMLM_CHECK(unit, crc != NULL);
	SMLM_CHECK(unit, make_workdir(&w));

	SMLM_CHECK(unit, write_image(w.image, v->code, v->code_bytes,
	    v->table, v->table_bytes));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 0, "admitted\n");

	SMLM_CHECK(unit, write_sample(w.image, crc));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: crc_mismatch\n");
	remove_workdir(&w);
}

/*
 * Writes to path the start of an image whose header claims total bytes and
 * a code section of code_bytes, then extends the file to size bytes; the
 * extension is sparse, so a file far past the cap costs no disk.
 */
static bool
write_long_image(const char *path, uint32_t code_bytes, uint32_t total,
    off_t size)
{
	smlm_sample_t s = smlm_sample_image(NULL, code_bytes, NULL, 0, NULL, 0,
	    NULL, 0);

	s.total = total;
	s.size = SMLM_SAMPLE_MAX;
	return (write_sample(path, &s) && truncate(path, size) == 0);
}

/*
 * A section as large as it may be is judged on its content; one unit
 * longer is refused by admission's own rule on the section's size, with the
 * rule on the code section first when both are too large, as admission
 * ranks them.  An image past the tool's cap is read as its first cap bytes,
 * so however far past, it is refused by the container reader's rule on the
 * total: for the size, or, when its header claims the cap itself as the
 * total, for the alignment, which the cap never meets.
 */
static void
test_bounds(smlm_unit_t *unit)
{
	smlm_image_word_info_t word = { .bytes = 0 };
	const size_t code_bound = (size_t)SMLM_IMAGE_MAX_CODE_BYTES;
	const size_t far = (size_t)1 << 24;
	size_t table_bound, cap;
	uint8_t *zeros;
	workdir_t w;
	run_t run;
	const char *args[] = { "app", w.image, NULL };

	SMLM_CHECK(unit, smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION,
	    &word));
	table_bound = (size_t)SMLM_IMAGE_MAX_FUNCTIONS * word.bytes;
	SMLM_CHECK(unit, table_bound < code_bound);
	SMLM_CHECK(unit, image_cap("test_smlm_verify", &cap));
	SMLM_CHECK(unit, cap % SMLM_IMAGE_ALIGNMENT != 0 &&
	    cap < UINT32_MAX - far - SMLM_SAMPLE_MAX);
	/* Zeros for the largest section below. */
	zeros = calloc(code_bound + 1, 1);
	SMLM_CHECK(unit, zeros != NULL);
	SMLM_CHECK(unit, make_workdir(&w));

	/* Code of zeros and no functions: no function tiles it. */
	SMLM_CHECK(unit, write_image(w.image, zeros, code_bound, NULL, 0));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: functions_do_not_tile\n");
	SMLM_CHECK(unit, write_image(w.image, zeros, code_bound + 1,
	    NULL, 0));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: code_section_size\n");

	/* Both too large: the code section's rule ranks first. */
	SMLM_CHECK(unit, write_image(w.image, zeros, code_bound + 1,
	    zeros, table_bound + word.bytes));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: code_section_size\n");

	SMLM_CHECK(unit, write_image(w.image, NULL, 0, zeros,
	    table_bound + word.bytes));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: function_table_size\n");

	/* A table of zero words at its bound: function 0 has no code. */
	SMLM_CHECK(unit, write_image(w.image, NULL, 0, zeros, table_bound));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	CHECK_VERDICT(unit, run, 1,
	    "refused: functions_do_not_tile, function 0\n");

	/*
	 * Past the cap, no verdict: the tool reads no more, so it cannot say
	 * which rule the image breaks, if any.  First an image whose header
	 * claims its true size.
	 */
	SMLM_CHECK(unit, write_long_image(w.image, (uint32_t)(cap + far),
	    (uint32_t)(cap + far + SMLM_SAMPLE_MAX),
	    (off_t)(cap + far + SMLM_SAMPLE_MAX)));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "the most this tool reads") != NULL);

	/* Past the cap, a file whose header claims the cap. */
	SMLM_CHECK(unit, write_long_image(w.image, 0, (uint32_t)cap,
	    (off_t)(cap + far)));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "the most this tool reads") != NULL);
	free(zeros);
	remove_workdir(&w);
}

/*
 * Files no reader can judge: a missing one, a directory and a FIFO, which
 * the tool must not wait on; an empty file, which the container reader
 * refuses; and an image of empty sections, which is judged (an image of no
 * functions is admitted).
 */
static void
test_files(smlm_unit_t *unit)
{
	workdir_t w;
	run_t run;
	const char *image[] = { "app", w.image, NULL };
	const char *directory[] = { "app", w.dir, NULL };

	SMLM_CHECK(unit, make_workdir(&w));
	SMLM_CHECK(unit, run_tool(&w, image, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "/image: ") != NULL);

	SMLM_CHECK(unit, run_tool(&w, directory, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "not a regular file") != NULL);

	SMLM_CHECK(unit, mkfifo(w.image, 0600) == 0);
	SMLM_CHECK(unit, run_tool(&w, image, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "/image: not a regular file") != NULL);
	SMLM_CHECK(unit, unlink(w.image) == 0);

	SMLM_CHECK(unit, write_file(w.image, NULL, 0));
	SMLM_CHECK(unit, run_tool(&w, image, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: header_truncated\n");

	SMLM_CHECK(unit, write_image(w.image, NULL, 0, NULL, 0));
	SMLM_CHECK(unit, run_tool(&w, image, true, &run));
	CHECK_VERDICT(unit, run, 0, "admitted\n");
	remove_workdir(&w);
}

/* A verdict that cannot be written is no verdict: status 2. */
static void
test_closed_output(smlm_unit_t *unit)
{
	workdir_t w;
	run_t run;
	const char *args[] = { "app", w.image, NULL };

	SMLM_CHECK(unit, make_workdir(&w));
	SMLM_CHECK(unit, write_image(w.image, NULL, 0, NULL, 0));
	SMLM_CHECK(unit, run_tool(&w, args, false, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strstr(run.err, "cannot write the verdict") != NULL);
	remove_workdir(&w);
}

/*
 * A command line the tool does not take, the form of two section files
 * included, gives the usage and status 2.
 */
static void
test_usage(smlm_unit_t *unit)
{
	workdir_t w;
	run_t run;
	const char *too_few[] = { "app", NULL };
	const char *too_many[] = { "app", w.image, w.image, NULL };
	const char *no_role[] = { "firmware", w.image, NULL };

	SMLM_CHECK(unit, make_workdir(&w));
	SMLM_CHECK(unit, run_tool(&w, too_few, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "usage: smlm-verify [--kinds KINDS] "
	    "ROLE IMAGE\n") !=
	    NULL);

	SMLM_CHECK(unit, run_tool(&w, too_many, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "usage: smlm-verify") != NULL);

	SMLM_CHECK(unit, run_tool(&w, no_role, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strcmp(run.out, "") == 0);
	SMLM_CHECK(unit, strstr(run.err, "unknown role firmware") != NULL);
	SMLM_CHECK(unit, strstr(run.err, "one of: app test") != NULL);
	remove_workdir(&w);
}

/*
 * A path in a diagnostic reaches standard error escaped: an escape
 * character, a newline, a right-to-left override (U+202E), a byte that is
 * no UTF-8 and a backslash each appear as an escape, and no byte outside
 * printable ASCII is written but the diagnostic's own final newline.
 */
static void
test_escaped_path(smlm_unit_t *unit)
{
	workdir_t w;
	run_t run;
	char path[700];
	const char *args[] = { "app", path, NULL };
	size_t i, length;

	SMLM_CHECK(unit, make_workdir(&w));
	SMLM_CHECK(unit, (size_t)snprintf(path, sizeof(path),
	    "%s/a\x1b[2J\nb\xe2\x80\xae\xff\\c", w.dir) < sizeof(path));
	SMLM_CHECK(unit, run_tool(&w, args, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	SMLM_CHECK(unit, strstr(run.err,
	    "/a\\x1b[2J\\x0ab\\xe2\\x80\\xae\\xff\\\\c: ") != NULL);
	length = strlen(run.err);
	SMLM_CHECK(unit, length > 0 && run.err[length - 1] == '\n');
	for (i = 0; i + 1 < length; i++)
		SMLM_CHECK(unit, run.err[i] >= 0x20 && run.err[i] <= 0x7e);
	remove_workdir(&w);
}

/*
 * An image that needs a device is judged by the kinds of a file, and by none of
 * a file that is cut, or states what no table may.
 */
static void
test_kinds(smlm_unit_t *unit)
{
	/* The magic, one kind, and its one operation of one argument. */
	static const uint8_t table[] = { 'S', 'M', 'K', 'T', 1, 0, 0, 0,
	    'p', 'i', 'n', 0, 1, 2, 3, 4, 1, 0, 0, 0, 1, 0, 0, 1 };
	static const struct {
		size_t	at;
		uint8_t	value;
	} broken[] = {
		{ 0, 0 }, { 4, 0 }, { 4, 2 }, { 7, 0xff }, { 16, 0 }, { 16, 2 },
		{ 19, 0xff }, { 20, 0xff }, { 21, 0xff }, { 22, 0xff },
		{ 23, 0xff },
	};
	const smlm_sample_need_t needs[] = {
		{ .kind = PIN_BYTES, .field = "led", .asked = "D7", .end = 4 },
		{ .kind = PIN_BYTES, .field = "led" } };
	const smlm_class_t class = { .stack_bytes = 64, .heap_space_bytes = 64,
	    SMLM_STARTS(1), .needs = 1 };
	static const uint8_t function[] = { 0, 0, 0, 15 };
	uint8_t image[SMLM_SAMPLE_MAX], bytes[sizeof(table) + 1] = { 0 };
	smlm_asm_t code = { .size = 0 };
	const char *without[3] = { "app" };
	const char *with[5] = { "--kinds" };
	char kinds[640];
	workdir_t w;
	uint32_t code_bytes;
	size_t size;
	run_t run;

	SMLM_CHECK(unit, make_workdir(&w));
	snprintf(kinds, sizeof(kinds), "%s/kinds", w.dir);
	without[1] = with[3] = w.image;
	with[1] = kinds;
	with[2] = "app";
	smlm_op_ret(&code, 0, 0);
	code_bytes = smlm_asm_finish(&code);
	size = smlm_sample_devices_app(code.bytes, code_bytes,
	    function, sizeof(function), &class, 1, needs, image);
	SMLM_CHECK(unit, write_file(w.image, image, size));
	SMLM_CHECK(unit, run_tool(&w, without, true, &run));
	CHECK_VERDICT(unit, run, 1, "refused: need_kind_unknown, need 0\n");
	SMLM_CHECK(unit, write_file(kinds, table, sizeof(table)));
	SMLM_CHECK(unit, run_tool(&w, with, true, &run));
	CHECK_VERDICT(unit, run, 0, "admitted\n");
	/* With a setting beside the need; which kinds admit one a load says. */
	size = smlm_sample_settings_app(code.bytes, code_bytes, function,
	    sizeof(function), &class, 1, needs, 1, 0, image);
	SMLM_CHECK(unit, write_file(w.image, image, size));
	SMLM_CHECK(unit, run_tool(&w, with, true, &run));
	CHECK_VERDICT(unit, run, 0, "admitted\n");

	/* Every shorter file, and a longer one. */
	memcpy(bytes, table, sizeof(table));
	for (size_t n = 0; n <= sizeof(bytes); n++) {
		if (n == sizeof(table))
			continue;
		SMLM_CHECK(unit, write_file(kinds, bytes, n));
		SMLM_CHECK(unit, run_tool(&w, with, true, &run));
		SMLM_CHECK(unit, run.status == 2 && run.out[0] == '\0' &&
		    strncmp(run.err, "smlm-verify: ", 13) == 0);
	}
	for (size_t i = 0; i < sizeof(broken) / sizeof(broken[0]); i++) {
		memcpy(bytes, table, sizeof(table));
		bytes[broken[i].at] = broken[i].value;
		SMLM_CHECK(unit, write_file(kinds, bytes, sizeof(table)));
		SMLM_CHECK(unit, run_tool(&w, with, true, &run));
		SMLM_CHECK(unit, run.status == 2 && run.out[0] == '\0' &&
		    strncmp(run.err, "smlm-verify: ", 13) == 0);
	}
	(void)unlink(kinds);
	SMLM_CHECK(unit, run_tool(&w, with, true, &run));
	SMLM_CHECK_EQ(unit, run.status, 2);
	remove_workdir(&w);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_truncated),
	SMLM_UNIT_CASE(test_container),
	SMLM_UNIT_CASE(test_bounds),
	SMLM_UNIT_CASE(test_files),
	SMLM_UNIT_CASE(test_kinds),
	SMLM_UNIT_CASE(test_closed_output),
	SMLM_UNIT_CASE(test_usage),
	SMLM_UNIT_CASE(test_escaped_path),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
