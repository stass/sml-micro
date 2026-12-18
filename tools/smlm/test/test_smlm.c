/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The tests of smlm (tools/smlm/smlm.c) and its host loop (host_loop.h),
 * design section 21, "smlm".
 *
 * The loop's decision after a run is a pure function, tested over every
 * reason a run returns.  The signal path runs in this process: a signal
 * caught before the loop ends it through the stop request; a second signal
 * ends a child process at once, by that signal.  smlm itself runs as a
 * child, spawned from argv, on image files written to a fresh directory:
 * an admitted image loads and smlm ends on an idle engine; an image the
 * verifier refuses, one the loader refuses, a file that cannot be read, a
 * file longer than the bound on an image and a command line without images
 * each end smlm with the refusal status and one diagnostic, and a path's
 * bytes reach the diagnostic escaped.
 *
 * Three seeded faults (runtime/CMakeLists.txt, SMLM_SMLM_SEED_*) prove the
 * checks bite: with the bound on an image removed, smlm_refuses_large fails;
 * with a path printed past the escaping funnel, smlm_usage fails; with the
 * loop's decision ending on an idle run that has a wake time,
 * loop_decides fails.
 *
 * The admitted image is the process "yield" of spec/isa with its HALT,
 * which an app may not hold, made RET r0,1 (as in test_run.c); the image
 * the verifier refuses keeps the HALT.  smlm_load() starts no process
 * (loader.c), so the admitted image runs nothing and the engine is idle
 * from its first run.
 */

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "container_samples.h"
#include "host_loop.h"
#include "section_file.h"
#include "smlm_posix.h"
#include "smlmicro.h"
#include "unit.h"
#include "vectors.h"

extern char **environ;

/* What a spawned smlm did: its wait status and its standard error. */
typedef struct outcome {
	int	status;
	char	err[1024];
	size_t	err_bytes;
	size_t	out_bytes;
} outcome_t;

/* The directory the image files of one case are written to. */
static char	dir[64];

static void
dir_open(smlm_unit_t *unit)
{
	const char *base = getenv("TMPDIR");

	snprintf(dir, sizeof(dir), "%s/smlm-test.XXXXXX",
	    base != NULL && strlen(base) < 32 ? base : "/tmp");
	SMLM_CHECK(unit, mkdtemp(dir) != NULL);
}

/* Removes the files a case wrote, then the directory. */
static void
dir_close(const char *const names[], size_t count)
{
	char path[128];

	for (size_t i = 0; i < count; i++) {
		snprintf(path, sizeof(path), "%s/%s", dir, names[i]);
		(void)unlink(path);
	}
	(void)rmdir(dir);
}

static void
path_of(char path[128], const char *name)
{
	snprintf(path, 128, "%s/%s", dir, name);
}

/*
 * The image of the yield process, as an app may hold it (ret) or with its
 * HALT (refused by the verifier in the role app), with a Shapes section of
 * shapes bytes: contents, or the encoder's nonzero pattern when NULL.
 */
static size_t
yield_image(bool ret, uint32_t shapes, const uint8_t *contents,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	const smlm_vector_edit_t edit = { .at = 3, .was = 0x0700,
	    .now = 0x2201 };
	const smlm_process_vector_t *p =
	    smlm_process_vector_named("isa/yield/yield");
	uint8_t code[SMLM_SAMPLE_MAX];
	smlm_vector_t v;
	smlm_sample_t s;

	v = *p->program;
	if (ret)
		v = smlm_vector_edited(p->program, code, sizeof(code), &edit,
		    1);
	s = smlm_sample_image(v.code, (uint32_t)v.code_bytes, v.table,
	    (uint32_t)v.table_bytes);
	if (shapes != 0) {
		s.records[2].bytes = shapes;
		s.records[2].contents = contents;
		for (int k = 3; k < 7; k++)
			s.records[k].offset = s.total + shapes;
		s.total += shapes;
	}
	return (smlm_sample_encode(&s, out));
}

static void
write_file(smlm_unit_t *unit, const char *name, const uint8_t *bytes,
    size_t size)
{
	char path[128];
	FILE *f;

	path_of(path, name);
	f = fopen(path, "wb");
	SMLM_CHECK(unit, f != NULL);
	if (f == NULL)
		return;
	SMLM_CHECK(unit, fwrite(bytes, 1, size, f) == size);
	SMLM_CHECK_EQ(unit, fclose(f), 0);
}

static void
write_image(smlm_unit_t *unit, const char *name, bool ret, uint32_t shapes,
    const uint8_t *contents)
{
	uint8_t bytes[SMLM_SAMPLE_MAX];

	write_file(unit, name, bytes, yield_image(ret, shapes, contents,
	    bytes));
}

/* Reads up to room - 1 bytes of the file at path, NUL-terminated. */
static size_t
slurp(const char *path, char *buf, size_t room)
{
	FILE *f = fopen(path, "rb");
	size_t n = 0;

	if (f != NULL) {
		n = fread(buf, 1, room - 1, f);
		fclose(f);
	}
	buf[n] = '\0';
	return (n);
}

/*
 * Runs smlm on args (NULL-terminated, smlm's own name first), with its
 * standard output and error sent to files of the case's directory, and
 * with its three standard descriptors closed when closed is true.
 */
static outcome_t
run_smlm(smlm_unit_t *unit, const char *const args[], bool closed)
{
	posix_spawn_file_actions_t actions;
	char out_path[128], err_path[128], store[4][160];
	char *argv[5] = { NULL };
	outcome_t o = { .status = -1 };
	pid_t pid;
	int rc;

	/* posix_spawn() takes argv as writable strings: copies of args. */
	for (size_t i = 0; i < 4 && args[i] != NULL; i++) {
		snprintf(store[i], sizeof(store[i]), "%s", args[i]);
		argv[i] = store[i];
	}
	path_of(out_path, "stdout");
	path_of(err_path, "stderr");
	if (posix_spawn_file_actions_init(&actions) != 0) {
		smlm_unit_fail(unit, __FILE__, __LINE__, "spawn actions");
		return (o);
	}
	if (closed) {
		for (int fd = 0; fd < 3; fd++)
			posix_spawn_file_actions_addclose(&actions, fd);
	} else {
		posix_spawn_file_actions_addopen(&actions, 1, out_path,
		    O_WRONLY | O_CREAT | O_TRUNC, 0600);
		posix_spawn_file_actions_addopen(&actions, 2, err_path,
		    O_WRONLY | O_CREAT | O_TRUNC, 0600);
	}
	rc = posix_spawn(&pid, SMLM_BINARY, &actions, NULL, argv, environ);
	posix_spawn_file_actions_destroy(&actions);
	if (rc != 0) {
		smlm_unit_fail(unit, __FILE__, __LINE__, "posix_spawn");
		return (o);
	}
	while (waitpid(pid, &o.status, 0) < 0 && errno == EINTR)
		continue;
	o.err_bytes = slurp(err_path, o.err, sizeof(o.err));
	{
		char ignored[64];

		o.out_bytes = slurp(out_path, ignored, sizeof(ignored));
	}
	return (o);
}

static bool
exited(const outcome_t *o, int code)
{
	int status = o->status;

	return (WIFEXITED(status) && WEXITSTATUS(status) == code);
}

static const char *const files[] = { "good", "halt", "shapes", "empty",
    "stdout", "stderr" };

/* An admitted image loads; nothing runs, so smlm ends idle, silently. */
static void
smlm_ends_idle(smlm_unit_t *unit)
{
	char path[128];
	outcome_t o;

	dir_open(unit);
	write_image(unit, "good", true, 0, NULL);
	path_of(path, "good");
	o = run_smlm(unit, (const char *const[]){ "smlm", path, path, NULL },
	    false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_IDLE));
	SMLM_CHECK(unit, o.err_bytes == 0);
	SMLM_CHECK(unit, o.out_bytes == 0);
	dir_close(files, 6);
}

/* With its three standard descriptors closed, smlm still runs an image. */
static void
smlm_runs_with_console_closed(smlm_unit_t *unit)
{
	char path[128];
	outcome_t o;

	dir_open(unit);
	write_image(unit, "good", true, 0, NULL);
	path_of(path, "good");
	o = run_smlm(unit, (const char *const[]){ "smlm", path, NULL }, true);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_IDLE));
	dir_close(files, 6);
}

/*
 * The verifier refuses the image that holds HALT: smlm names the image and
 * the rule, loads nothing (the admitted image before it included) and ends
 * with the refusal status.
 */
static void
smlm_refuses_unverified(smlm_unit_t *unit)
{
	char good[128], halt[128], want[200];
	outcome_t o;

	dir_open(unit);
	write_image(unit, "good", true, 0, NULL);
	write_image(unit, "halt", false, 0, NULL);
	path_of(good, "good");
	path_of(halt, "halt");
	o = run_smlm(unit, (const char *const[]){ "smlm", good, halt, NULL },
	    false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	snprintf(want, sizeof(want), "smlm: %s: refused: ", halt);
	SMLM_CHECK(unit, strncmp(o.err, want, strlen(want)) == 0);
	SMLM_CHECK(unit, strstr(o.err, ", function 0, pc ") != NULL);
	SMLM_CHECK(unit, strchr(o.err, '\n') == o.err + o.err_bytes - 1);
	dir_close(files, 6);
}

/* A byte changed after the CRC was written: the container reader's rule. */
static void
smlm_refuses_container(smlm_unit_t *unit)
{
	uint8_t bytes[SMLM_SAMPLE_MAX];
	char path[128], want[200];
	size_t size;
	outcome_t o;

	dir_open(unit);
	size = yield_image(true, 0, NULL, bytes);
	bytes[size - 1] ^= 0x01;
	write_file(unit, "good", bytes, size);
	path_of(path, "good");
	o = run_smlm(unit, (const char *const[]){ "smlm", path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	snprintf(want, sizeof(want), "smlm: %s: refused: crc_mismatch\n",
	    path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	dir_close(files, 6);
}

/*
 * A Shapes section is judged with the image: one whose head counts more
 * shapes than the section holds is refused as an image error, naming the
 * image and ending with the refusal status, and an empty table loads.
 */
static void
smlm_refuses_at_load(smlm_unit_t *unit)
{
	static const uint8_t empty[4];
	char path[128], want[200];
	outcome_t o;

	dir_open(unit);
	write_image(unit, "shapes", true, 8, NULL);
	path_of(path, "shapes");
	o = run_smlm(unit, (const char *const[]){ "smlm", path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	snprintf(want, sizeof(want), "smlm: %s: refused: shape_section_size\n",
	    path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	write_image(unit, "empty", true, sizeof(empty), empty);
	path_of(path, "empty");
	o = run_smlm(unit, (const char *const[]){ "smlm", path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_IDLE));
	SMLM_CHECK(unit, o.err_bytes == 0);
	dir_close(files, 6);
}

/*
 * A path that names nothing, with an escape byte in it, and a directory:
 * each is refused, and the escape byte reaches standard error escaped.
 */
static void
smlm_refuses_unreadable(smlm_unit_t *unit)
{
	char path[128];
	outcome_t o;

	dir_open(unit);
	snprintf(path, sizeof(path), "%s/no\x1b[2Jimage", dir);
	o = run_smlm(unit, (const char *const[]){ "smlm", path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, "no\\x1b[2Jimage") != NULL);
	SMLM_CHECK(unit, strchr(o.err, '\x1b') == NULL);

	o = run_smlm(unit, (const char *const[]){ "smlm", dir, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strncmp(o.err, "smlm: ", 6) == 0);
	dir_close(files, 6);
}

/*
 * A file one byte longer than the bound on an image: smlm refuses it for its
 * size, reading no more than the bound and one byte, before the verifier
 * sees it.  The file is sparse, so it costs no disk.
 */
static void
smlm_refuses_large(smlm_unit_t *unit)
{
	char path[128], want[200];
	size_t cap;
	outcome_t o;
	int fd;

	dir_open(unit);
	if (!image_cap("test_smlm", &cap)) {
		smlm_unit_fail(unit, __FILE__, __LINE__, "image_cap");
		return;
	}
	path_of(path, "good");
	fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	SMLM_CHECK(unit, fd >= 0);
	if (fd >= 0) {
		SMLM_CHECK_EQ(unit, ftruncate(fd, (off_t)cap), 0);
		SMLM_CHECK_EQ(unit, close(fd), 0);
	}
	o = run_smlm(unit, (const char *const[]){ "smlm", path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	snprintf(want, sizeof(want), "smlm: %s: the image is larger than the "
	    "most smlm reads\n", path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	dir_close(files, 6);
}

/*
 * No image, or an option this build does not offer: usage.  The option's
 * escape byte reaches standard error escaped.
 */
static void
smlm_usage(smlm_unit_t *unit)
{
	outcome_t o;

	dir_open(unit);
	o = run_smlm(unit, (const char *const[]){ "smlm", NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strncmp(o.err, "usage: smlm ", 12) == 0);
	o = run_smlm(unit, (const char *const[]){ "smlm", "-x\x1b[2J", NULL },
	    false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strncmp(o.err, "smlm: -x\\x1b[2J: no such option\n",
	    32) == 0);
	SMLM_CHECK(unit, strchr(o.err, '\x1b') == NULL);
	SMLM_CHECK(unit, strstr(o.err, "usage: smlm ") != NULL);
	dir_close(files, 6);
}

/* The loop's decision after each kind of run. */
static void
loop_decides(smlm_unit_t *unit)
{
	const smlm_result_t idle = { .reason = SMLM_RUN_IDLE,
	    .wake = SMLM_NEVER };
	const smlm_result_t timer = { .reason = SMLM_RUN_IDLE, .wake = 9 };
	const smlm_result_t ended = { .reason = SMLM_RUN_ENDED };
	const smlm_result_t stop = { .reason = SMLM_RUN_STOP };
	const smlm_result_t deadline = { .reason = SMLM_RUN_DEADLINE };
	const smlm_result_t grant = { .reason = SMLM_RUN_GRANT, .needed = 3 };

	SMLM_CHECK_EQ(unit, host_loop_next(idle, false), HOST_END_IDLE);
	SMLM_CHECK_EQ(unit, host_loop_next(timer, false), HOST_WAIT);
	SMLM_CHECK_EQ(unit, host_loop_next(ended, false), HOST_END_ENDED);
	SMLM_CHECK_EQ(unit, host_loop_next(stop, false), HOST_RUN);
	SMLM_CHECK_EQ(unit, host_loop_next(deadline, false), HOST_RUN);
	SMLM_CHECK_EQ(unit, host_loop_next(grant, false), HOST_RUN);
	SMLM_CHECK_EQ(unit, host_loop_next(idle, true), HOST_END_SIGNALED);
	SMLM_CHECK_EQ(unit, host_loop_next(timer, true), HOST_END_SIGNALED);
	SMLM_CHECK_EQ(unit, host_loop_next(ended, true), HOST_END_SIGNALED);
	SMLM_CHECK_EQ(unit, host_loop_next(stop, true), HOST_END_SIGNALED);
	SMLM_CHECK_EQ(unit, host_loop_next(grant, true), HOST_END_SIGNALED);
}

/* An engine of one app slot, empty, on a real-time port, attached. */
static bool
engine_open(smlm_posix_t **p, smlm_engine_t **e, void **arena)
{
	smlm_config_t cfg = { .apps = 1 };
	smlm_arena_t a;
	size_t bytes;

	if (smlm_posix_create_real(p) != 0)
		return (false);
	bytes = smlm_required(&cfg, SMLM_MEMORY_NORMAL);
	*arena = aligned_alloc(SMLM_ARENA_ALIGN, bytes);
	if (*arena == NULL)
		return (false);
	a = (smlm_arena_t){ *arena, bytes, SMLM_MEMORY_NORMAL };
	return (smlm_init(e, &a, 1, &cfg, smlm_posix_port(*p)) == SMLM_OK &&
	    smlm_posix_attach(*p, *e) == 0 && smlm_start(*e) == SMLM_OK);
}

/*
 * A signal caught before the loop has requested a stop and rung the
 * doorbell, so the loop ends on its first run, by the signal, and the
 * signal is the one recorded.
 */
static void
signal_ends_loop(smlm_unit_t *unit)
{
	smlm_engine_t *e;
	smlm_posix_t *p;
	void *arena;

	SMLM_CHECK(unit, engine_open(&p, &e, &arena));
	SMLM_CHECK_EQ(unit, host_catch_signals(e, p), 0);
	SMLM_CHECK_EQ(unit, host_signal(), 0);
	SMLM_CHECK_EQ(unit, raise(SIGTERM), 0);
	SMLM_CHECK_EQ(unit, host_signal(), SIGTERM);
	SMLM_CHECK_EQ(unit, host_loop(e, p), HOST_END_SIGNALED);
	/* The handler must not reach the engine once it is gone. */
	host_release_signals();
	smlm_posix_destroy(p);
	free(arena);
}

/*
 * A second signal ends the process at once, by that signal, in a child
 * that the first signal only asked to stop.
 */
static void
second_signal_ends_at_once(smlm_unit_t *unit)
{
	int status = 0;
	pid_t pid;

	pid = fork();
	SMLM_CHECK(unit, pid >= 0);
	if (pid == 0) {
		smlm_engine_t *e;
		smlm_posix_t *p;
		void *arena;

		if (!engine_open(&p, &e, &arena) ||
		    host_catch_signals(e, p) != 0)
			_exit(3);
		(void)raise(SIGINT);
		if (host_signal() != SIGINT)
			_exit(4);
		(void)raise(SIGINT);
		_exit(5);
	}
	while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
		continue;
	SMLM_CHECK(unit, WIFSIGNALED(status));
	SMLM_CHECK_EQ(unit, WIFSIGNALED(status) ? WTERMSIG(status) : 0,
	    SIGINT);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(loop_decides),
	SMLM_UNIT_CASE(second_signal_ends_at_once),
	SMLM_UNIT_CASE(signal_ends_loop),
	SMLM_UNIT_CASE(smlm_ends_idle),
	SMLM_UNIT_CASE(smlm_runs_with_console_closed),
	SMLM_UNIT_CASE(smlm_refuses_unverified),
	SMLM_UNIT_CASE(smlm_refuses_container),
	SMLM_UNIT_CASE(smlm_refuses_at_load),
	SMLM_UNIT_CASE(smlm_refuses_unreadable),
	SMLM_UNIT_CASE(smlm_refuses_large),
	SMLM_UNIT_CASE(smlm_usage),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
