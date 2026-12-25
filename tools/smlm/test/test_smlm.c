/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The tests of smlm (tools/smlm/smlm.c) and its host loop (host_loop.h).
 *
 * The loop's decision after a run is a pure function, tested over every
 * reason a run returns, as is the status a value on the exit route
 * gives.  The signal path runs in this process: a signal
 * caught before the loop ends it through the stop request; a second signal
 * ends a child process at once, by that signal.  smlm itself runs as a
 * child, spawned from argv, on image files written to a fresh directory:
 * an admitted image loads and smlm ends on an idle engine; an image the
 * verifier refuses, one the loader refuses, a file that cannot be read, a
 * file longer than the bound on an image and a command line without images
 * each end smlm with the refusal status and one diagnostic, and a path's
 * bytes reach the diagnostic escaped.
 *
 * Five seeded faults (runtime/CMakeLists.txt, SMLM_SMLM_SEED_*) prove the
 * checks bite: with the bound on an image removed, smlm_refuses_large fails;
 * with a path printed past the escaping funnel, smlm_usage fails; with the
 * loop's decision ending on an idle run that has a wake time,
 * loop_decides fails; with a run's intake count unchecked,
 * smlm_refuses_schedule fails; with a partial trace passed as complete,
 * smlm_reports_partial_trace fails.
 *
 * The admitted image is the process "yield" of spec/isa with its HALT,
 * which an app may not hold, made RET r0,1 (as in test_run.c); the image
 * the verifier refuses keeps the HALT.  It has no
 * process class, so the admitted image runs nothing and the engine is idle
 * from its first run.
 */

#define	_XOPEN_SOURCE	700
#ifdef __APPLE__
#define	_DARWIN_C_SOURCE	/* mkdtemp */
#endif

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

#include "blink_images.h"
#include "container_samples.h"
#include "host_loop.h"
#include "section_file.h"
#include "smlm_image.h"
#include "smlm_posix.h"
#include "smlm_trace.h"
#include "smlmicro.h"
#include "trace_reader.h"
#include "trace_text.h"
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
	smlm_asm_t p = { .size = 0 };
	const smlm_vector_t v = ret ? smlm_vector_yield_app(&p, 7) :
	    *smlm_process_vector_named("isa/yield/yield")->program;
	smlm_sample_t s;

	s = smlm_sample_image(v.code, (uint32_t)v.code_bytes, v.table,
	    (uint32_t)v.table_bytes, contents, shapes, NULL, 0);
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
	char out_path[128], err_path[128], store[6][160];
	char *argv[7] = { NULL };
	outcome_t o = { .status = -1 };
	pid_t pid;
	int rc;

	/* posix_spawn() takes argv as writable strings: copies of args. */
	for (size_t i = 0; i < 6 && args[i] != NULL; i++) {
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
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_SUCCESS));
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
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_SUCCESS));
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
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_SUCCESS));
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

/*
 * What is refused before anything is asked of a board: a command line that is
 * no whole command, a file that is not there, and an image that the verifier
 * does not admit.  An image file named run is given by a path.
 */
static void
smlm_board_refusals(smlm_unit_t *unit)
{
	static const char *const lines[][5] = {
		{ "smlm", "run", "a.img", "b.img", NULL },
		{ "smlm", "run", "--schedule", NULL },
		{ "smlm", "stop", "a.img", NULL },
	};
	char path[128];
	outcome_t o;

	dir_open(unit);
	for (size_t i = 0; i < sizeof(lines) / sizeof(lines[0]); i++) {
		o = run_smlm(unit, lines[i], false);
		SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
		SMLM_CHECK(unit, strncmp(o.err, "usage: smlm ", 12) == 0);
	}
	path_of(path, "halt.img");
	o = run_smlm(unit, (const char *const[]){ "smlm", "run", path, NULL },
	    false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, "halt.img: ") != NULL);
	write_image(unit, "halt.img", false, 0, NULL);
	o = run_smlm(unit, (const char *const[]){ "smlm", "run", path, NULL },
	    false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, "halt.img: ") != NULL);
	SMLM_CHECK_EQ(unit, (intmax_t)o.out_bytes, 0);
	dir_close((const char *const[]){ "halt.img" }, 1);
}

/*
 * An image that needs a device is none for this host, and one for a board: smlm
 * run judges it by the boards' kinds and goes on, here to find no picotool, or
 * the board's lock with another program.
 */
static void
smlm_board_device_image(smlm_unit_t *unit)
{
	const char *const search = getenv("PATH");
	char path[128];
	outcome_t o;

	dir_open(unit);
	write_file(unit, "blink.img", smlm_blink_ends_low.image,
	    smlm_blink_ends_low.bytes);
	path_of(path, "blink.img");
	o = run_smlm(unit, (const char *const[]){ "smlm", path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, "need_kind_unknown") != NULL);
	SMLM_CHECK(unit, search != NULL && setenv("PATH", "/nonexistent", 1) == 0);
	o = run_smlm(unit, (const char *const[]){ "smlm", "run", path, NULL },
	    false);
	SMLM_CHECK(unit, setenv("PATH", search, 1) == 0);
	SMLM_CHECK(unit, strstr(o.err, "blink.img: ") == NULL);
	SMLM_CHECK(unit, o.err[0] != '\0');
	dir_close((const char *const[]){ "blink.img" }, 1);
}

/*
 * Schedules.  init's configuration is one app with one queue of two
 * records; the engine runs nothing (no image is loaded), so each run
 * observes on entry, takes its admissions and returns idle, or stopped at
 * the stop the schedule records at the entry poll.
 */
#define	TEXT_OF(value)	#value
#define	NUMBER_TEXT(macro)	TEXT_OF(macro)
#define	PROFILE_TEXT	"cost_profile=" NUMBER_TEXT(SMLM_IMAGE_COST_PROFILE)

#define	INIT_LINE							\
	"init at=0 format_version=1 " PROFILE_TEXT " tick_hz=1000 "	\
	"event_bytes=8 period=1000 fast_bytes=0 normal_bytes=4096 "	\
	"dma_bytes=0 apps=1 queues=1 queue_records=2 service_cap=0 "	\
	"options=0 arena_classes=4 manifest_digest="			\
	"0000000000000000000000000000000000000000000000000000000000000000 " \
	"build_id=0\n"

/* Two runs: the first admits a record, the second is stopped. */
static const char schedule_text[] =
    INIT_LINE
    "start at=0\n"
    "run at=0 fuel=100 deadline=500\n"
    "observe at=0 clock=3\n"
    "admit at=0 queue=0 count=1\n"
    "record at=0 queue=0 event=0100000002000000\n"
    "run at=0 fuel=100 deadline=500\n"
    "observe at=0 clock=7\n"
    "stop at=0 spent=0\n";

/* The trace of schedule_text's run: its records, and the engine's. */
static const char schedule_trace[] =
    INIT_LINE
    "result at=0 code=0 entry=0 rule=0 place=0\n"
    "start at=0\n"
    "result at=0 code=0 entry=0 rule=0 place=0\n"
    "run at=0 fuel=100 deadline=500\n"
    "observe at=0 clock=3\n"
    "admit at=0 queue=0 count=1\n"
    "record at=0 queue=0 event=0100000002000000\n"
    "return at=0 reason=4 spent=0 needed=0 wake=18446744073709551615\n"
    "run at=0 fuel=100 deadline=500\n"
    "observe at=0 clock=7\n"
    "stop at=0 spent=0\n"
    "return at=0 reason=2 spent=0 needed=0 wake=18446744073709551615\n";

static const char *const schedule_files[] = { "schedule", "trace",
    "again", "stdout", "stderr" };

static uint64_t
no_memory(void *ctx, const uint8_t *init)
{
	(void)ctx;
	(void)init;
	return (0);
}

static const smlm_trace_engine_t this_engine = {
	.cost_profile = SMLM_IMAGE_COST_PROFILE,
	.event_bytes = sizeof(smlm_event_t), .required = no_memory,
};

static const smlm_trace_limits_t open_limits = { .bytes = UINT64_MAX,
    .records = UINT64_MAX, .memory = UINT64_MAX, .fuel = UINT64_MAX,
    .loads = UINT64_MAX };

/*
 * The binary form of a schedule in the text form, which the text reader
 * accepts: each record's header and payload.  Gives its size.
 */
static size_t
binary_of(const char *text, uint8_t *out, size_t cap)
{
	static smlm_trace_text_reader_t t;
	smlm_trace_record_t rec;
	size_t size = 0;

	smlm_trace_text_reader_init(&t, SMLM_TRACE_MODE_SCHEDULE,
	    (const uint8_t *)text, strlen(text), &open_limits, 4096,
	    &this_engine);
	while (smlm_trace_text_next(&t, &rec) == SMLM_TRACE_STATUS_RECORD) {
		if (size + SMLM_TRACE_HEADER_SIZE + rec.length > cap)
			return (0);
		smlm_trace_put_header(out + size,
		    &(smlm_trace_header_fields_t){ .kind = (uint8_t)rec.kind,
		    .length = rec.length, .sequence = rec.sequence,
		    .fuel = rec.fuel });
		memcpy(out + size + SMLM_TRACE_HEADER_SIZE, rec.payload,
		    rec.length);
		size += SMLM_TRACE_HEADER_SIZE + rec.length;
	}
	return (size);
}

/*
 * The text of the binary trace at path, which must read complete, into
 * out (NUL-terminated); an empty text when it does not.
 */
static void
trace_text_of(smlm_unit_t *unit, const char *path, char *out, size_t cap)
{
	static uint8_t bytes[1u << 16];
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	smlm_trace_status_t status;
	FILE *f = fopen(path, "rb");
	size_t size = 0, at = 0;

	out[0] = '\0';
	SMLM_CHECK(unit, f != NULL);
	if (f == NULL)
		return;
	size = fread(bytes, 1, sizeof(bytes), f);
	fclose(f);
	smlm_trace_reader_init(&r, SMLM_TRACE_MODE_TRACE, bytes, size,
	    &open_limits, &this_engine);
	while ((status = smlm_trace_next(&r, &rec)) ==
	    SMLM_TRACE_STATUS_RECORD) {
		const size_t n = smlm_trace_text_print(&rec,
		    (uint8_t *)out + at, cap - at - 1);

		if (n == 0 || n >= cap - at - 1)
			break;
		at += n;
	}
	out[at] = '\0';
	SMLM_CHECK_EQ(unit, status, SMLM_TRACE_STATUS_COMPLETE);
}

/*
 * Runs smlm on the schedule file, in whichever form it is, with a trace to
 * the file named trace.
 */
static outcome_t
run_schedule(smlm_unit_t *unit, const char *trace)
{
	char schedule[128], path[128];

	path_of(schedule, "schedule");
	path_of(path, trace);
	return (run_smlm(unit, (const char *const[]){ "smlm",
	    "--schedule", schedule, "--trace", path, NULL }, false));
}

/*
 * A text schedule drives two runs: the trace smlm writes holds the
 * schedule's records, in order, with the engine's results and returns
 * between them, record for record; the same schedule in the binary form,
 * given through the same option, gives the same trace byte for byte.
 */
static void
smlm_follows_schedule(smlm_unit_t *unit)
{
	static char got[4096], first[1u << 16], second[1u << 16];
	static uint8_t binary[4096];
	char path[128];
	outcome_t o;
	size_t size;

	dir_open(unit);
	write_file(unit, "schedule", (const uint8_t *)schedule_text,
	    strlen(schedule_text));
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_SUCCESS));
	SMLM_CHECK(unit, o.err_bytes == 0);
	path_of(path, "trace");
	trace_text_of(unit, path, got, sizeof(got));
	SMLM_CHECK(unit, strcmp(got, schedule_trace) == 0);

	size = binary_of(schedule_text, binary, sizeof(binary));
	write_file(unit, "schedule", binary, size);
	o = run_schedule(unit, "again");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_SUCCESS));
	size = slurp(path, first, sizeof(first));
	path_of(path, "again");
	SMLM_CHECK(unit, slurp(path, second, sizeof(second)) == size);
	SMLM_CHECK(unit, size > 0 && memcmp(first, second, size) == 0);
	dir_close(schedule_files, 5);
}

/* The same schedule, run twice, gives the same trace byte for byte. */
static void
smlm_schedule_repeats(smlm_unit_t *unit)
{
	static char first[1u << 16], second[1u << 16];
	char path[128];
	outcome_t o;
	size_t size;

	dir_open(unit);
	write_file(unit, "schedule", (const uint8_t *)schedule_text,
	    strlen(schedule_text));
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_SUCCESS));
	o = run_schedule(unit, "again");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_SUCCESS));
	path_of(path, "trace");
	size = slurp(path, first, sizeof(first));
	path_of(path, "again");
	SMLM_CHECK(unit, slurp(path, second, sizeof(second)) == size);
	SMLM_CHECK(unit, size > 0 && memcmp(first, second, size) == 0);
	/* The trace is a new file: an existing one is refused. */
	o = run_schedule(unit, "again");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, "again: cannot create the trace: ") !=
	    NULL);
	dir_close(schedule_files, 5);
}

/*
 * A malformed schedule is refused with its rule and the sequence number of
 * its record, before anything runs, and none of the line's bytes reach
 * standard error; a stop the run never reaches is a departure, named by
 * its record.
 */
static void
smlm_refuses_schedule(smlm_unit_t *unit)
{
	static const char malformed[] = INIT_LINE "start at=0\n"
	    "run at=0 fuel=\x1b[2J\n";
	static const char unreached[] = INIT_LINE "start at=0\n"
	    "run at=0 fuel=100 deadline=500\n"
	    "observe at=0 clock=3\n"
	    "stop at=0 spent=5\n";
	char path[128], want[256];
	outcome_t o;

	dir_open(unit);
	path_of(path, "schedule");
	write_file(unit, "schedule", (const uint8_t *)malformed,
	    strlen(malformed));
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	snprintf(want, sizeof(want), "smlm: %s: refused at record 2: "
	    "malformed_line\n", path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	SMLM_CHECK(unit, strchr(o.err, '\x1b') == NULL);
	/* An empty file has no first byte: it is read as text, without init. */
	write_file(unit, "schedule", (const uint8_t *)"", 0);
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, ": missing_init\n") != NULL);

	write_file(unit, "schedule", (const uint8_t *)unreached,
	    strlen(unreached));
	o = run_schedule(unit, "again");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_DIVERGED));
	snprintf(want, sizeof(want), "smlm: %s: the run departed from the "
	    "schedule at record 4\n", path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	dir_close(schedule_files, 5);
}

/*
 * A schedule recorded under another cost profile, the one before smlm's, is
 * refused at its first record, before anything runs: its turns and polls end
 * at other fuel counts.
 */
static void
smlm_refuses_profile(smlm_unit_t *unit)
{
	char text[sizeof(schedule_text)], path[128], want[256];
	const char *rest = strstr(schedule_text, PROFILE_TEXT);
	outcome_t o;

	if (rest == NULL)
		abort();
	rest += strlen(PROFILE_TEXT);
	snprintf(text, sizeof(text), "init at=0 format_version=1 "
	    "cost_profile=%d%s", SMLM_IMAGE_COST_PROFILE - 1, rest);
	dir_open(unit);
	path_of(path, "schedule");
	write_file(unit, "schedule", (const uint8_t *)text, strlen(text));
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	snprintf(want, sizeof(want), "smlm: %s: refused at record 0: "
	    "unsupported_cost_profile\n", path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	dir_close(schedule_files, 5);
}

/*
 * A run that admits more records than smlm's trace buffer holds (a queue
 * of 65536 records, about 1 MiB of trace) fills the sink: the trace ends
 * with overflow, and smlm says it is partial and ends with the partial
 * status, not with success, though the run followed its schedule.  A
 * refusal keeps its own status and is still reported partial: a second
 * run whose admission the full ring refuses ends smlm refused.
 */
static void
smlm_reports_partial_trace(smlm_unit_t *unit)
{
	static const char init[] = "init at=0 format_version=1 "
	    PROFILE_TEXT " tick_hz=1000 event_bytes=8 period=1000 "
	    "fast_bytes=0 normal_bytes=4194304 dma_bytes=0 apps=1 queues=1 "
	    "queue_records=65536 service_cap=0 options=0 arena_classes=4 "
	    "manifest_digest="
	    "0000000000000000000000000000000000000000000000000000000000000000 "
	    "build_id=0\n"
	    "start at=0\n"
	    "run at=0 fuel=100 deadline=500\n"
	    "observe at=0 clock=3\n"
	    "admit at=0 queue=0 count=65536\n";
	static const char record[] =
	    "record at=0 queue=0 event=0100000002000000\n";
	static const char refused[] = "run at=0 fuel=100 deadline=500\n"
	    "observe at=0 clock=7\n"
	    "admit at=0 queue=0 count=1\n"
	    "record at=0 queue=0 event=0100000002000000\n";
	static char schedule[sizeof(init) + 65536 * sizeof(record) +
	    sizeof(refused)];
	char path[128], want[256];
	size_t size = sizeof(init) - 1;
	outcome_t o;

	memcpy(schedule, init, size);
	for (size_t i = 0; i < 65536; i++) {
		memcpy(schedule + size, record, sizeof(record) - 1);
		size += sizeof(record) - 1;
	}
	dir_open(unit);
	write_file(unit, "schedule", (const uint8_t *)schedule, size);
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_PARTIAL));
	path_of(path, "trace");
	snprintf(want, sizeof(want), "smlm: %s: the trace is partial: the "
	    "trace buffer overflowed\n", path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);

	memcpy(schedule + size, refused, sizeof(refused) - 1);
	size += sizeof(refused) - 1;
	write_file(unit, "schedule", (const uint8_t *)schedule, size);
	SMLM_CHECK_EQ(unit, unlink(path), 0);
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, ": refused at record 65543: ") != NULL);
	SMLM_CHECK(unit, strstr(o.err, want) != NULL);
	dir_close(schedule_files, 5);
}

/*
 * A schedule that loads an image is refused as unsupported, by its record,
 * as is an image named beside a schedule, and a trace or a limit without
 * one.
 */
#define	LOAD_LINE	"load at=0 count=0 selection=null\n"

static void
smlm_refuses_load(smlm_unit_t *unit)
{
	static uint8_t binary[4096];
	char path[128], want[256];
	outcome_t o;
	size_t size;

	dir_open(unit);
	path_of(path, "schedule");
	size = binary_of(INIT_LINE LOAD_LINE, binary, sizeof(binary));
	write_file(unit, "schedule", binary, size);
	o = run_schedule(unit, "trace");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	snprintf(want, sizeof(want), "smlm: %s: record 1 loads an image, "
	    "which this build does not run (unsupported)\n", path);
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	/* The text form says the same of its load line. */
	write_file(unit, "schedule", (const uint8_t *)INIT_LINE LOAD_LINE,
	    strlen(INIT_LINE LOAD_LINE));
	o = run_schedule(unit, "again");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);
	/*
	 * And with comment and empty lines, which are no records: a first
	 * byte '#' is the text form, and the load line is found past them.
	 */
#define	COMMENTED	"# loads an image\n\n" INIT_LINE "# the load\n" LOAD_LINE
	write_file(unit, "schedule", (const uint8_t *)COMMENTED,
	    strlen(COMMENTED));
#undef COMMENTED
	o = run_schedule(unit, "again");
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strcmp(o.err, want) == 0);

	o = run_smlm(unit, (const char *const[]){ "smlm", "--schedule", path,
	    path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, "this build does not load images beside "
	    "a schedule (unsupported)\n") != NULL);
	o = run_smlm(unit, (const char *const[]){ "smlm", "--limit-fuel", "1",
	    path, NULL }, false);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strstr(o.err, "smlm: a trace and the limits are "
	    "read only with a schedule\n") == o.err);
	dir_close(schedule_files, 5);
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

/*
 * One status space: each of smlm's own
 * outcomes lies in its band, below timeout's 124 and env's 125 and a
 * shell's signal statuses;
 * an exit-route value below the band passes through as the status, and any
 * other, in the band, above 127 or negative, gives the out-of-range outcome.
 */
static void
exit_statuses(smlm_unit_t *unit)
{
	static const int own[] = { HOST_EXIT_REFUSED, HOST_EXIT_ENDED,
	    HOST_EXIT_DIVERGED, HOST_EXIT_PARTIAL, HOST_EXIT_OUT_OF_RANGE,
	    HOST_EXIT_FAILED };

	for (size_t i = 0; i < sizeof(own) / sizeof(own[0]); i++)
		SMLM_CHECK(unit, own[i] >= HOST_EXIT_BAND && own[i] < 124);
	SMLM_CHECK_EQ(unit, host_exit_status(0), 0);
	SMLM_CHECK_EQ(unit, host_exit_status(3), 3);
	SMLM_CHECK_EQ(unit, host_exit_status(HOST_EXIT_BAND - 1),
	    HOST_EXIT_BAND - 1);
	SMLM_CHECK_EQ(unit, host_exit_status(HOST_EXIT_BAND),
	    HOST_EXIT_OUT_OF_RANGE);
	SMLM_CHECK_EQ(unit, host_exit_status(HOST_EXIT_DIVERGED),
	    HOST_EXIT_OUT_OF_RANGE);
	SMLM_CHECK_EQ(unit, host_exit_status(127), HOST_EXIT_OUT_OF_RANGE);
	SMLM_CHECK_EQ(unit, host_exit_status(256), HOST_EXIT_OUT_OF_RANGE);
	SMLM_CHECK_EQ(unit, host_exit_status(-1), HOST_EXIT_OUT_OF_RANGE);
	SMLM_CHECK_EQ(unit, host_exit_status(INT64_MIN),
	    HOST_EXIT_OUT_OF_RANGE);
}

/* An engine of one app slot, empty, on a real-time port, attached. */
static bool
engine_open(smlm_posix_t **p, smlm_engine_t **e, void **arena)
{
	smlm_config_t cfg = { .apps = 1 };
	smlm_arena_t a;
	smlm_err refused;
	size_t bytes;

	if (smlm_posix_create_real(p) != 0)
		return (false);
	bytes = smlm_required(&cfg, SMLM_MEMORY_NORMAL);
	*arena = aligned_alloc(SMLM_ARENA_ALIGN, bytes);
	if (*arena == NULL)
		return (false);
	a = (smlm_arena_t){ *arena, bytes, SMLM_MEMORY_NORMAL };
	return (smlm_posix_init(*p, e, &a, 1, &cfg, &refused) == 0 &&
	    smlm_start(*e) == SMLM_OK);
}

/* Counts the runs of a loop. */
static void
count_run(void *ctx)
{
	++*(uint32_t *)ctx;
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
	uint32_t runs = 0;

	SMLM_CHECK(unit, engine_open(&p, &e, &arena));
	SMLM_CHECK_EQ(unit, host_catch_signals(e, p), 0);
	SMLM_CHECK_EQ(unit, host_signal(), 0);
	SMLM_CHECK_EQ(unit, raise(SIGTERM), 0);
	SMLM_CHECK_EQ(unit, host_signal(), SIGTERM);
	SMLM_CHECK_EQ(unit, host_loop(p, count_run, &runs), HOST_END_SIGNALED);
	SMLM_CHECK(unit, runs > 0);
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

/* ---- smlm run --------------------------------------------------------------- */

/* A program of the case's directory that is a shell script. */
static void
put_script(smlm_unit_t *unit, const char *name, const char *text)
{
	char path[128];

	write_file(unit, name, (const uint8_t *)text, strlen(text));
	path_of(path, name);
	SMLM_CHECK_EQ(unit, chmod(path, 0700), 0);
}

/*
 * Runs smlm run in the case's directory, which leads its PATH; /usr/bin is there
 * for the sanitizers, which warn where they find no symbolizer.
 */
static outcome_t
run_project(smlm_unit_t *unit)
{
	const char *const before = getenv("PATH");
	char path[2048], here[sizeof(dir) + 16];
	outcome_t o;

	snprintf(here, sizeof(here), "%s:/usr/bin", dir);
	snprintf(path, sizeof(path), "%s", before != NULL ? before : "");
	if (setenv("PATH", here, 1) != 0 || chdir(dir) != 0)
		smlm_unit_fail(unit, __FILE__, __LINE__, "the directory");
	o = run_smlm(unit, (const char *const[]){ "smlm", "run", NULL }, false);
	if (setenv("PATH", path, 1) != 0 || chdir("/") != 0)
		smlm_unit_fail(unit, __FILE__, __LINE__, "the way back");
	return (o);
}

/*
 * A project that smlmc refuses: its words and its exit status are smlm's, and
 * picotool is not started, though an image and its places lie there.  The two
 * are scripts of the case's directory: no board is reached.
 */
static void
smlm_run_ends_with_the_build(smlm_unit_t *unit)
{
	static const char *const made[] = { "blink.toml", "blink.sml", "smlmc",
	    "picotool", "asked", "run", "image", "stdout", "stderr" };
	char path[128];
	outcome_t o;

	dir_open(unit);
	write_file(unit, "blink.toml", (const uint8_t *)"", 0);
	write_file(unit, "blink.sml", (const uint8_t *)"", 0);
	write_image(unit, "image", true, 0, NULL);
	put_script(unit, "smlmc", "#!/bin/sh\n"
	    "/bin/cp image \"$7\"\n: > \"$4\"\n"
	    "echo \"$1 $2 $3 $5 $6\" >&2\nexit 3\n");
	put_script(unit, "picotool", "#!/bin/sh\n: > asked\nexit 1\n");

	o = run_project(unit);
	SMLM_CHECK(unit, exited(&o, 3));
	path_of(path, "asked");
	SMLM_CHECK(unit, access(path, F_OK) != 0);
	SMLM_CHECK(unit, strcmp(o.err,
	    "build --debug --places blink.toml blink.sml\n") == 0);

	/* A file that smlm run alone could mean as well. */
	write_file(unit, "run", (const uint8_t *)"", 0);
	o = run_project(unit);
	SMLM_CHECK(unit, exited(&o, HOST_EXIT_REFUSED));
	SMLM_CHECK(unit, strcmp(o.err, "smlm: this directory has a file named "
	    "run. To run that image on this computer: smlm ./run. To put the "
	    "project here on a board, give the file another name\n") == 0);
	dir_close(made, sizeof(made) / sizeof(made[0]));
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(loop_decides),
	SMLM_UNIT_CASE(exit_statuses),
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
	SMLM_UNIT_CASE(smlm_board_refusals),
	SMLM_UNIT_CASE(smlm_board_device_image),
	SMLM_UNIT_CASE(smlm_run_ends_with_the_build),
	SMLM_UNIT_CASE(smlm_follows_schedule),
	SMLM_UNIT_CASE(smlm_schedule_repeats),
	SMLM_UNIT_CASE(smlm_refuses_schedule),
	SMLM_UNIT_CASE(smlm_refuses_profile),
	SMLM_UNIT_CASE(smlm_reports_partial_trace),
	SMLM_UNIT_CASE(smlm_refuses_load),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
