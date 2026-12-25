/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm: runs images on a POSIX host, a small
 * program over the runtime (include/smlmicro.h) and the POSIX port
 * (smlm_posix.h), in real time or, under a schedule, in logical time, and
 * puts an image on a board that is attached, or removes the one there:
 *
 *	smlm IMAGE...
 *	smlm new NAME
 *	smlm run [IMAGE]
 *	smlm stop
 *	smlm --schedule FILE [--trace FILE]
 *	    [--limit-bytes N] [--limit-records N] [--limit-line N]
 *	    [--limit-memory N] [--limit-fuel N] [--limit-loads N]
 *
 * new makes a directory with a program to start from (new_project.h).  run and
 * stop are commands for a board.  All three are commands only as the first
 * argument; an image file of such a name is given as ./run.  smlm run alone
 * builds the project of the current directory (project.h), and is refused where
 * a file named run lies.  The work on the board is board.h's: smlm reads and
 * judges the image as it does one it runs itself, and nothing is sent to a
 * board before.
 *
 * Each option serves smlm's job of running images on a host, by the host
 * policy its command line states: a schedule
 * (in the binary or the text form, which smlm tells
 * apart by the first byte) is where a test or a replay takes every intake
 * from, the trace is the record of the run, and each limit is the reading tool's bound on a schedule, which the schedule
 * itself never sets.
 *
 * Each IMAGE is a file holding an app's image.  The user who names one
 * vouches for it, as for a native program they run; nothing else makes an
 * image run.  smlm then:
 *
 *  1. holds the three standard descriptors: one that is closed is opened
 *     on /dev/null, so no descriptor opened later takes its number;
 *  2. reads each file once, a regular file only, through the host tools'
 *     one reader of files (section_file.h), under a bound on each image and
 *     on the images together checked before it allocates, into memory that
 *     nothing writes;
 *  3. has the verifier judge each copy whole (verdict.h) and refuses the
 *     first image it does not admit;
 *  4. sizes one engine for the images it admitted, from the loader's own
 *     statement of what a load takes (engine.h, smlm_load_demand), creates
 *     the port, makes the engine on it (smlm_posix_init), loads every
 *     image and starts the engine;
 *  5. runs the host loop (host_loop.h) with SIGINT and SIGTERM caught;
 *  6. releases what it holds, in reverse order of acquisition, and ends.
 *
 * main() runs everything through run() and then releases once, through
 * release(), whatever run() acquired (the signals, the port, the arena and
 * the images), on every path, a refusal's included; a process the second
 * signal ends by its default action frees nothing, as its end frees all.
 *
 * Its exit statuses are host_loop.h's.  It ends with HOST_EXIT_REFUSED and one
 * diagnostic, having
 * run nothing, at any refusal of steps 1 to 4; with HOST_EXIT_SUCCESS when
 * the engine is idle with nothing outstanding and no process has ended by
 * a fault; with HOST_EXIT_FAILED when one has, naming it; with
 * HOST_EXIT_ENDED when a
 * run finds the end of the engine's time; and by the signal itself, its
 * default action restored and the signal raised again once the port is
 * quiet, at the first SIGINT or SIGTERM, so the shell that started smlm
 * sees how it ended.  An image with no process class loads and runs
 * nothing.  A process's result is dropped, since smlm offers no exit route,
 * and it has no orderly end (tracker smlm_idle_end_stands_in).
 *
 * In logical time smlm reads the schedule whole (schedule.h) before
 * anything runs, makes the engine with the configuration and tick rate of
 * its init on a logical-time port that answers every intake from it,
 * writes the trace when asked to a new file only its user can read, and
 * makes the schedule's host calls in order, each run with its recorded
 * fuel and deadline.  After each call it checks that the run took exactly
 * the schedule's intakes up to the next call.  It ends with HOST_EXIT_SUCCESS
 * once the schedule is followed to its end; HOST_EXIT_DIVERGED at the
 * first departure, named by its record's sequence number;
 * HOST_EXIT_REFUSED at a schedule the reader refuses (its rule and the
 * sequence number of the record, never the record's text), one that loads
 * an image or stops an app (not run by this smlm), a schedule a ring
 * finds malformed, a configuration the engine refuses, or a trace that
 * cannot be written; and HOST_EXIT_PARTIAL, in place of HOST_EXIT_SUCCESS,
 * when the trace ended with overflow, which smlm reports whatever the
 * status.  A schedule
 * takes no images on the command line, as this smlm runs no load.
 *
 * Every diagnostic starts "smlm: " but the words on a board, which are
 * sentences to the person (board_say).  A path is the user's text and reaches
 * standard error only through put_untrusted(), the host tools' one escaping
 * funnel; nothing of an image's bytes is printed, and a refusal's words are
 * the verifier's (image_verdict_put).
 */

#define	_XOPEN_SOURCE	700

#include <sys/stat.h>

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <signal.h>
#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "board.h"
#include "engine.h"
#include "fault_words.h"
#include "host_loop.h"
#include "new_project.h"
#include "project.h"
#include "schedule.h"
#include "section_file.h"
#include "smlm_isa.h"
#include "smlm_posix.h"
#include "smlm_kinds.h"
#include "smlmicro.h"
#include "verdict.h"

/* The program's name, which starts every diagnostic. */
#define	TOOL	"smlm"

/*
 * The most bytes the images of one command line hold together: the memory
 * a command line can make smlm read and keep, past the bound on one image.
 */
#define	IMAGES_TOTAL_MAX	((size_t)256 << 20)

/* The most bytes of the places that smlmc writes of a project file. */
#define	PLACES_MAX	((size_t)1 << 20)

/*
 * The defaults of the reader's limits: the bytes and
 * the records of a schedule, which bound what smlm reads and the plan it
 * allocates; a line of the text form; the arenas init's configuration
 * needs, which smlm allocates; the total fuel of the runs, which bounds
 * the work a schedule makes smlm do; and the number of load calls, whose
 * work costs no fuel.
 */
#define	LIMIT_BYTES	((uint64_t)64 << 20)
#define	LIMIT_RECORDS	((uint64_t)1 << 20)
#define	LIMIT_LINE	((uint64_t)4096)
#define	LIMIT_MEMORY	((uint64_t)256 << 20)
#define	LIMIT_FUEL	((uint64_t)1 << 40)
#define	LIMIT_LOADS	((uint64_t)64)

/*
 * The trace's buffer, which holds the records of one run between writes;
 * a run that writes more ends its trace with overflow (partial).
 */
#define	TRACE_BUFFER	((size_t)1 << 20)

/* What the command line asks for. */
typedef struct options {
	const char		*schedule;	/* NULL: real time */
	const char		*trace;		/* NULL: no trace */
	schedule_limits_t	 limits;
	int			 first;		/* argv index of the images */
} options_t;

/* An image as read and judged: its bytes, which smlm keeps, and its path. */
typedef struct image {
	section_file_t	 file;
	smlm_sections_t	 sections;
	const char	*path;
} image_t;

/*
 * What smlm acquires, in order: in real time the images, whose bytes the
 * engine borrows; in logical time the schedule's bytes and its plan, whose
 * intakes the port borrows; then the arenas the engine lives in (in real
 * time one, the NORMAL class's), and the port.  A member not yet acquired
 * is NULL or empty; release() gives back the rest, after run() returns.
 */
typedef struct held {
	image_t		*images;
	size_t		 count;
	section_file_t	 schedule;
	schedule_t	 plan;
	void		*arenas[3];	/* by memory class code - 1 */
	smlm_posix_t	*port;
	uint32_t	*said;		/* of watched_t */
	int		 signo;		/* what ended a board's command */
} held_t;

/*
 * The apps of a run in real time, and for each of their processes, app by app,
 * how many of its ends have been said.
 */
typedef struct {
	const smlm_engine_t	*e;
	const image_t		*images;
	uint32_t		 count;
	uint32_t		*said;
} watched_t;

static bool		 add_room(uint32_t *share, size_t bytes);
static int		 follow(const options_t *o, const schedule_t *plan,
			    smlm_posix_t *p, smlm_engine_t *e);
static bool		 hold_console(void);
static int		 idle_status(const watched_t *w);
static void		 say_faults(void *ctx);
static bool		 parse_limit(const char *name, const char *text,
			    uint64_t *out);
static bool		 parse_options(int argc, char *argv[], options_t *o);
static bool		 read_images(image_t images[], size_t count,
			    bool for_board);
static void		 release(held_t *h);
static int		 run(held_t *h, int argc, char *argv[]);
static bool		 run_board(held_t *h, int argc, char *argv[],
			    int *status);
static int		 run_images(held_t *h, size_t count,
			    char *const paths[]);
static int		 run_schedule(held_t *h, const options_t *o);
static bool		 say_schedule(const char *path, schedule_verdict_t v);
static bool		 size_engine(const image_t images[], size_t count,
			    smlm_config_t *cfg);
static void		 say(const char *path, const char *what);
static void		 say_load_refusal(const char *path, smlm_err err);
static void		 say_prefix(const char *path);
static const char	*section_name(smlm_image_section_kind_t kind);
static void		 say_verdict(const char *path,
			    const image_verdict_t *v);
static bool		 take_images(held_t *h, size_t count,
			    char *const paths[], bool for_board);
static void		 usage(void);

static void
usage(void)
{
	fputs("usage: smlm IMAGE...\n"
	    "       smlm new NAME\n"
	    "       smlm run [IMAGE]\n"
	    "       smlm stop\n"
	    "       smlm --schedule FILE [--trace FILE]\n"
	    "            [--limit-bytes N] [--limit-records N] "
	    "[--limit-line N]\n"
	    "            [--limit-memory N] [--limit-fuel N] "
	    "[--limit-loads N]\n", stderr);
}

/* "smlm: PATH: ", or "smlm: " without a path. */
static void
say_prefix(const char *path)
{
	fputs(TOOL ": ", stderr);
	if (path != NULL) {
#ifdef SMLM_SMLM_SEED_RAW_PATH
		fputs(path, stderr);
#else
		put_untrusted(stderr, (untrusted_text_t){ path });
#endif
		fputs(": ", stderr);
	}
}

/* "smlm: PATH: what", or "smlm: what" without a path, and a newline. */
static void
say(const char *path, const char *what)
{
	say_prefix(path);
	fputs(what, stderr);
	fputc('\n', stderr);
}

/* "smlm: PATH: " and the verifier's words on the image. */
static void
say_verdict(const char *path, const image_verdict_t *v)
{
	say_prefix(path);
	image_verdict_put(stderr, v);
	fputc('\n', stderr);
}

/*
 * Holds each of the three standard descriptors that is closed by opening
 * /dev/null on it: open() takes the lowest free number, so, in order, each
 * closed one is taken by its own.  A closed descriptor gets no output, as
 * before; nothing smlm opens later lands on it.  Returns false when one
 * cannot be held, and then nothing can be said.
 */
static bool
hold_console(void)
{
	for (int fd = 0; fd < 3; fd++) {
		if (fcntl(fd, F_GETFD) != -1 || errno != EBADF)
			continue;
		if (open("/dev/null", O_RDWR | O_CLOEXEC) != fd)
			return (false);
	}
	return (true);
}

/*
 * Reads and judges each image in turn, stopping at the first refusal with
 * its diagnostic.  The bound on an image is the reader's (image_cap); the
 * images together hold at most IMAGES_TOTAL_MAX bytes.  Each file is read
 * under a cap one byte past the smaller of the two, so a file that reaches
 * the cap is longer than either allows and is refused unread past it.  An image
 * for a board may need devices of the kinds that smlm's own release knows, which
 * are its boards'; this host gives an app none.
 */
static bool
read_images(image_t images[], size_t count, bool for_board)
{
	image_verdict_t verdict;
	size_t image_max, left, cap;

	if (!image_cap(TOOL, &cap))
		return (false);
	image_max = cap - 1;
	left = IMAGES_TOTAL_MAX;
	for (size_t i = 0; i < count; i++) {
		image_t *image = &images[i];
		const bool total_binds = left < image_max;

		cap = (total_binds ? left : image_max) + 1;
#ifdef SMLM_SMLM_SEED_NO_IMAGE_BOUND
		cap = SIZE_MAX;
#endif
		if (!section_read(TOOL, (untrusted_text_t){ image->path }, cap,
		    &image->file))
			return (false);
		if (image->file.size == cap) {
			say(image->path, total_binds ?
			    "the images together are larger than the most "
			    "smlm reads" :
			    "the image is larger than the most smlm reads");
			return (false);
		}
		left -= image->file.size;

		verdict = image_judge(SMLM_ISA_ROLE_APP,
		    for_board ? smlm_kinds_table : NULL,
		    for_board ? SMLM_KINDS_COUNT : 0, image->file.bytes,
		    image->file.size);
		if (verdict.kind != IMAGE_ADMITTED) {
			say_verdict(image->path, &verdict);
			return (false);
		}
		image->sections = verdict.sections;
	}
	return (true);
}

/*
 * Adds bytes, rounded up to SMLM_ARENA_ALIGN as the engine's funnel rounds
 * each block, to a share of the
 * configuration; false when the share would pass what it can state.
 */
static bool
add_room(uint32_t *share, size_t bytes)
{
	size_t rounded, sum;

	if (ckd_add(&rounded, bytes, (size_t)SMLM_ARENA_ALIGN - 1))
		return (false);
	rounded &= ~((size_t)SMLM_ARENA_ALIGN - 1);
	if (ckd_add(&sum, (size_t)*share, rounded) || sum > UINT32_MAX)
		return (false);
	*share = (uint32_t)sum;
	return (true);
}

/*
 * The configuration of one engine with an app slot for each image and
 * shares that hold what each load keeps and, past it, the largest working
 * memory of one admission: a load gives its working memory back, so the
 * loads that follow find the same room for theirs.  False with a diagnostic
 * when an image cannot be loaded or no engine holds them all.
 */
static bool
size_engine(const image_t images[], size_t count, smlm_config_t *cfg)
{
	smlm_demand_t demand;
	size_t scratch = 0;
	smlm_err err;
	bool fits;

	*cfg = (smlm_config_t){ .apps = (uint32_t)count };
	fits = count <= UINT32_MAX;
	for (size_t i = 0; fits && i < count; i++) {
		err = smlm_load_demand(&images[i].sections, &demand);
		if (err == SMLM_ERR_MEMORY) {
			say(images[i].path, "not loaded: its processes need "
			    "a block of 2 GiB or more, which no reference "
			    "spans, or more memory than this host addresses");
			return (false);
		}
		if (err != SMLM_OK) {
			say_load_refusal(images[i].path, err);
			return (false);
		}
		fits = add_room(&cfg->fast_bytes, demand.fast) &&
		    add_room(&cfg->normal_bytes, demand.normal);
		if (demand.scratch > scratch)
			scratch = demand.scratch;
	}
	if (!fits || !add_room(&cfg->normal_bytes, scratch)) {
		say(NULL, "the images need more memory than one engine holds");
		return (false);
	}
	return (true);
}

#define	NAME_CASE(enumerator, name)	case enumerator: return (#name);

static const char *
section_name(smlm_image_section_kind_t kind)
{
	switch (kind) {
	SMLM_IMAGE_SECTION_KIND_LIST(NAME_CASE)
	}
	return ("unknown");
}

/*
 * Why smlm_load() refused the image at path, which the verifier admitted.
 * What a load does not offer is the loader's own statement (engine.h).
 */
static void
say_load_refusal(const char *path, smlm_err err)
{
	bool denied = false;

	switch (err) {
	case SMLM_ERR_UNSUPPORTED:
		say_prefix(path);
		fputs("not loaded (unsupported): ", stderr);
		for (uint32_t kind = 1; kind <= SMLM_IMAGE_SECTION_KIND_COUNT;
		    kind++)
			if (!smlm_loads_section(
			    (smlm_image_section_kind_t)kind)) {
				fprintf(stderr, "%s%s", denied ? ", " :
				    "this build loads none of these sections: ",
				    section_name(
				    (smlm_image_section_kind_t)kind));
				denied = true;
			}
		/* What is refused beside a section is a restart of the app. */
		if (!denied)
			fputs("a fault of a process class restarts the whole app, "
			    "which this build does not do", stderr);
		fputc('\n', stderr);
		return;
	case SMLM_ERR_IMAGE:
		say(path, "not loaded: the loader refused the image");
		return;
	case SMLM_ERR_ARENA_OVERLAP:
		say(path, "not loaded: the image shares a byte with an arena");
		return;
	case SMLM_ERR_APPS:
		say(path, "not loaded: every app slot holds an app");
		return;
	case SMLM_ERR_MEMORY:
		/* smlm sized the engine for every image: a bug of smlm's. */
		say(path, "not loaded: the engine has no room left for it, "
		    "which smlm sized for every image (a bug)");
		return;
	default:
		say(path, "not loaded: the loader gave an error of no known "
		    "kind");
		return;
	}
}

/* Says which process a fault ended and where. */
static void
say_fault(const smlm_engine_t *e, const image_t *image, smlm_app_id_t app,
    uint32_t process, const smlm_process_health_t *health)
{
	uint32_t callers[SMLM_HEALTH_CALLERS];
	const fault_told_t fault = { .image_untrusted = image->path,
	    .name_untrusted = health->fault,
	    .process = process, .class_number = health->class_index,
	    .offset = health->fault_at, .callers = callers,
	    .caller_count = smlm_health_callers(e, app, process, callers) };
	fault_image_t lines;

	fault_image_read(&lines, image->file.bytes, image->file.size);
	fault_say(stderr, &lines, NULL, &fault);
	if (health->state != SMLM_PROCESS_STOPPED)
		fputs(" It starts again.", stderr);
	fputc('\n', stderr);
	fault_say_more(stderr, &lines, NULL, &fault);
}

/*
 * Says each fault that has ended a process since the last call, with its place in
 * the source, or with its image where the image holds no such places; of a process
 * that faulted more than once since, the last.
 */
static void
say_faults(void *ctx)
{
	const watched_t *w = ctx;
	smlm_process_health_t health;
	uint32_t *said = w->said;
	uint32_t ends;

	for (uint32_t i = 0; i < w->count; i++) {
		const smlm_app_id_t app = { .number = i + 1 };

		for (uint32_t p = 0; p < smlm_engine_processes(w->e, i);
		    p++, said++) {
			if (!smlm_health_process(w->e, app, p, &health))
				continue;
			ends = health.restarts +
			    (health.state != SMLM_PROCESS_LIVE);
			if (ends == *said)
				continue;
			*said = ends;
			if (health.end == SMLM_END_FAULTED)
				say_fault(w->e, &w->images[i], app, p, &health);
		}
	}
}

/*
 * The status of an engine that has gone idle: HOST_EXIT_FAILED when a fault ended
 * a process that nothing starts again, or an app was stopped because a process had
 * spent its restarts, which is said here, and HOST_EXIT_SUCCESS otherwise.
 */
static int
idle_status(const watched_t *w)
{
	smlm_process_health_t health;
	smlm_app_health_t whole;
	int status = HOST_EXIT_SUCCESS;

	for (uint32_t i = 0; i < w->count; i++) {
		const smlm_app_id_t app = { .number = i + 1 };

		if (smlm_health_app(w->e, app, &whole) &&
		    whole.state == SMLM_APP_ESCALATED) {
			say(w->images[i].path, "stopped: a process that starts "
			    "again ended more often than its restart_limit "
			    "allows");
			status = HOST_EXIT_FAILED;
		}
		for (uint32_t p = 0; p < smlm_engine_processes(w->e, i); p++)
			if (smlm_health_process(w->e, app, p, &health) &&
			    health.end == SMLM_END_FAULTED &&
			    health.state == SMLM_PROCESS_STOPPED)
				status = HOST_EXIT_FAILED;
	}
	return (status);
}

/*
 * The one cleanup funnel: gives back what h holds in reverse order of
 * acquisition.  The signals go first, since their handler
 * reaches the port and the engine in the arena; destroying the port makes it
 * quiet (smlm_posix.h, "Lifetime"), so nothing of it reaches the arena or an
 * image after; the engine lives in the arena and needs no release of its own.
 */
static void
release(held_t *h)
{
	host_release_signals();
	if (h->port != NULL)
		smlm_posix_destroy(h->port);
	for (size_t i = 3; i > 0; i--)
		free(h->arenas[i - 1]);
	schedule_free(&h->plan);
	free(h->schedule.bytes);
	free(h->said);
	if (h->images != NULL) {
		for (size_t i = h->count; i > 0; i--)
			free(h->images[i - 1].file.bytes);
		free(h->images);
	}
	*h = (held_t){ .images = NULL };
}

/*
 * Step 1 and the options, then real time (steps 2 to 5) or logical time:
 * returns the exit status, with what it acquired left in h for main() to
 * release.
 */
static int
run(held_t *h, int argc, char *argv[])
{
	options_t o;
	int status;

	if (!hold_console()) {
		/* Heard only if standard error is open. */
		say(NULL, "cannot hold a closed standard descriptor");
		return (HOST_EXIT_REFUSED);
	}
	if (argc >= 2 && strcmp(argv[1], "new") == 0) {
		if (argc != 3 || argv[2][0] == '-') {
			usage();
			return (HOST_EXIT_REFUSED);
		}
		return (new_project(argv[2]) ?
		    HOST_EXIT_SUCCESS : HOST_EXIT_REFUSED);
	}
	if (run_board(h, argc, argv, &status))
		return (status);
	if (!parse_options(argc, argv, &o))
		return (HOST_EXIT_REFUSED);
	if (o.schedule != NULL)
		return (run_schedule(h, &o));
	return (run_images(h, (size_t)(argc - o.first), argv + o.first));
}

/*
 * A limit's value: decimal digits alone, at most UINT64_MAX; otherwise a
 * diagnostic naming the option.
 */
static bool
parse_limit(const char *name, const char *text, uint64_t *out)
{
	uint64_t v = 0;

	for (const char *c = text; *c != '\0'; c++) {
		if (*c < '0' || *c > '9' || ckd_mul(&v, v, 10) ||
		    ckd_add(&v, v, (uint64_t)(*c - '0'))) {
			say(name, "the limit is not a decimal number below "
			    "2^64");
			return (false);
		}
	}
	if (*text == '\0') {
		say(name, "the limit is empty");
		return (false);
	}
	*out = v;
	return (true);
}

/*
 * The options before the images, each with its value in the next
 * argument.  Options are reserved: an image whose name starts with '-' is
 * named ./NAME.  A schedule takes no images, as this smlm runs no load;
 * real time takes at least one, and neither a trace nor a limit,
 * which only a schedule's run reads (tracker smlm_real_time_trace).
 */
static bool
parse_options(int argc, char *argv[], options_t *o)
{
	static const char *const limit_names[] = { "--limit-bytes",
	    "--limit-records", "--limit-line", "--limit-memory",
	    "--limit-fuel", "--limit-loads" };
	uint64_t *const limits[] = { &o->limits.trace.bytes,
	    &o->limits.trace.records, &o->limits.line,
	    &o->limits.trace.memory, &o->limits.trace.fuel,
	    &o->limits.trace.loads };
	enum { LIMITS = sizeof(limit_names) / sizeof(limit_names[0]) };
	static_assert(sizeof(limits) / sizeof(limits[0]) == LIMITS,
	    "a value for every limit");
	bool given[LIMITS] = { false }, limited = false;
	int i;

	*o = (options_t){ .limits = { .trace = { .bytes = LIMIT_BYTES,
	    .records = LIMIT_RECORDS, .memory = LIMIT_MEMORY,
	    .fuel = LIMIT_FUEL, .loads = LIMIT_LOADS }, .line = LIMIT_LINE } };
	for (i = 1; i < argc && argv[i][0] == '-'; i += 2) {
		const char *name = argv[i];
		size_t k;

		for (k = 0; k < LIMITS && strcmp(name, limit_names[k]) != 0; k++)
			continue;
		if (k == LIMITS && strcmp(name, "--schedule") != 0 &&
		    strcmp(name, "--trace") != 0) {
			say(name, "no such option");
			usage();
			return (false);
		}
		if (i + 1 >= argc) {
			say(name, "the option needs a value");
			usage();
			return (false);
		}
		if (k < LIMITS) {
			if (given[k]) {
				say(name, "the option is given twice");
				return (false);
			}
			if (!parse_limit(name, argv[i + 1], limits[k]))
				return (false);
			given[k] = limited = true;
		} else if (strcmp(name, "--trace") == 0) {
			if (o->trace != NULL) {
				say(name, "the option is given twice");
				return (false);
			}
			o->trace = argv[i + 1];
		} else {
			if (o->schedule != NULL) {
				say(name, "a schedule is given twice");
				return (false);
			}
			o->schedule = argv[i + 1];
		}
	}
	o->first = i;
	if (o->schedule != NULL && i < argc) {
		say(argv[i], "this build does not load images beside a "
		    "schedule (unsupported)");
		return (false);
	}
	if (o->schedule == NULL && (o->trace != NULL || limited)) {
		say(NULL, "a trace and the limits are read only with a "
		    "schedule");
		usage();
		return (false);
	}
	if (o->schedule == NULL && i >= argc) {
		usage();
		return (false);
	}
	return (true);
}

/*
 * The reader's verdict on a schedule: true when it is a plan to run;
 * otherwise false, said with the rule and the sequence number of the
 * record, never with the record's bytes.
 */
static bool
say_schedule(const char *path, schedule_verdict_t v)
{
	const char *rule;

	switch (v.kind) {
	case SCHEDULE_READ:
		return (true);
	case SCHEDULE_REFUSED:
		rule = smlm_trace_refusal_name(v.rule);
		say_prefix(path);
		if (rule != NULL)
			fprintf(stderr, "refused at record %lu: %s\n",
			    (unsigned long)v.sequence, rule);
		else
			fprintf(stderr, "refused at record %lu: rule %ld\n",
			    (unsigned long)v.sequence, (long)v.rule);
		return (false);
	case SCHEDULE_APPS:
		say_prefix(path);
		fprintf(stderr, "record %lu %s, which this build does not run "
		    "(unsupported)\n", (unsigned long)v.sequence,
		    v.record == SMLM_TRACE_KIND_LOAD ? "loads an image" :
		    "stops an app");
		return (false);
	case SCHEDULE_NO_MEMORY:
	default:
		say(NULL, "out of memory");
		return (false);
	}
}

/*
 * Makes the schedule's host calls in order on e, each run with its
 * recorded grant, and checks after each call that the port has given
 * exactly the call's intakes, as the schedule states them: the first
 * intake it gave out of turn, or did not give, is the departure.  A
 * signal caught ends the calls; main() then ends by it.
 */
static int
follow(const options_t *o, const schedule_t *plan, smlm_posix_t *p,
    smlm_engine_t *e)
{
	smlm_result_t result;
	size_t next, at;
	uint64_t sequence;
	uint32_t status;

	for (size_t i = 0; i < plan->call_count; i++) {
		const schedule_call_t *call = &plan->calls[i];

		switch (call->kind) {
		case SCHEDULE_START:
			/* Its result is in the trace; a schedule has none. */
			(void)smlm_start(e);
			break;
		case SCHEDULE_RUN:
			/*
			 * A failed write keeps the records for the next one;
			 * the final flush reports a write that still fails.
			 * No run follows a departure, so none is canceled.
			 */
			(void)smlm_posix_run(p, call->fuel, call->deadline,
			    &result);
			break;
		}
		if (host_signal() != 0)
			return (HOST_EXIT_SUCCESS);
		status = smlm_posix_schedule_status(p, &next);
#ifdef SMLM_SMLM_SEED_STATUS_ONLY
		if (status == SMLM_POSIX_FOLLOWED)
#else
		if (status == SMLM_POSIX_FOLLOWED && next == call->intakes)
#endif
			continue;
		/*
		 * The departure: the intake the port found out of turn,
		 * or, when the run followed the schedule but took more or
		 * fewer intakes than this call's, the first it should not
		 * have taken or the first it did not take.
		 */
		at = status == SMLM_POSIX_FOLLOWED && next > call->intakes ?
		    call->intakes : next;
		sequence = at < plan->intake_count ?
		    plan->origins[at].sequence : plan->records;
		say_prefix(o->schedule);
		if (status == SMLM_POSIX_REFUSED) {
			/* The port refuses only at a POST, which exists. */
			fprintf(stderr, "refused at record %llu: the ring has "
			    "no room for the admission (malformed)\n",
			    (unsigned long long)plan->origins[at].admit);
			return (HOST_EXIT_REFUSED);
		}
		fprintf(stderr, "the run departed from the schedule at "
		    "record %llu\n", (unsigned long long)sequence);
		return (HOST_EXIT_DIVERGED);
	}
	return (HOST_EXIT_SUCCESS);
}

/*
 * Logical time: reads the schedule whole under the limits, makes the
 * engine of its init on a port that answers from it, and follows it.  The
 * trace collected is written out on every path after the engine exists,
 * and one that ended with overflow is reported as partial.
 */
static int
run_schedule(held_t *h, const options_t *o)
{
	const schedule_t *plan = &h->plan;
	smlm_arena_t arenas[3];
	size_t count, cap;
	smlm_engine_t *e;
	smlm_err err;
	int rc, status;

	/* One byte past the limit, so the reader refuses what passes it. */
	cap = o->limits.trace.bytes < SIZE_MAX ?
	    (size_t)o->limits.trace.bytes + 1 : SIZE_MAX;
	if (!section_read(TOOL, (untrusted_text_t){ o->schedule }, cap,
	    &h->schedule))
		return (HOST_EXIT_REFUSED);
	if (!say_schedule(o->schedule, schedule_read(h->schedule.bytes,
	    h->schedule.size, &o->limits, &h->plan)))
		return (HOST_EXIT_REFUSED);
	/* The plan holds everything the run needs of the bytes. */
	free(h->schedule.bytes);
	h->schedule = (section_file_t){ .bytes = NULL };

	/* The reader's memory limit bounded these arenas together. */
	if (!schedule_arenas(&plan->config, plan->arena_classes, arenas,
	    &count)) {
		say(NULL, "the schedule's configuration needs more memory "
		    "than one engine holds");
		return (HOST_EXIT_REFUSED);
	}
	for (size_t i = 0; i < count; i++) {
		/* A multiple of the alignment, as aligned_alloc() takes. */
		arenas[i].base = aligned_alloc(SMLM_ARENA_ALIGN,
		    arenas[i].bytes);
		h->arenas[arenas[i].memory_class - 1] = arenas[i].base;
		if (arenas[i].base == NULL) {
			say(NULL, "out of memory");
			return (HOST_EXIT_REFUSED);
		}
	}

	rc = smlm_posix_create_logical(&h->port, plan->tick_hz,
	    plan->intakes, plan->intake_count);
	if (rc != 0) {
		fprintf(stderr, TOOL ": cannot create the port: %s\n",
		    strerror(rc));
		return (HOST_EXIT_REFUSED);
	}
	if (o->trace != NULL) {
		rc = smlm_posix_trace_to(h->port, o->trace, TRACE_BUFFER);
		if (rc != 0) {
			say_prefix(o->trace);
			fprintf(stderr, "cannot create the trace: %s\n",
			    strerror(rc));
			return (HOST_EXIT_REFUSED);
		}
	}

	rc = smlm_posix_init(h->port, &e, arenas, count, &plan->config,
	    &err);
	if (err != SMLM_OK) {
		/* The replay stops at a refused init. */
		fprintf(stderr, TOOL ": the engine refused the schedule's "
		    "configuration (error %lu)\n", (unsigned long)err);
		status = HOST_EXIT_REFUSED;
	} else if (rc != 0) {
		fprintf(stderr, TOOL ": cannot start the port's thread: %s\n",
		    strerror(rc));
		return (HOST_EXIT_REFUSED);
	} else if ((rc = host_catch_signals(e, h->port)) != 0) {
		fprintf(stderr, TOOL ": cannot catch signals: %s\n",
		    strerror(rc));
		status = HOST_EXIT_REFUSED;
	} else {
		status = follow(o, plan, h->port, e);
	}
	rc = smlm_posix_flush(h->port);
	if (rc != 0) {
		say_prefix(o->trace);
		fprintf(stderr, "cannot write the trace: %s\n", strerror(rc));
		status = HOST_EXIT_REFUSED;
	}
#ifndef SMLM_SMLM_SEED_PARTIAL_UNREPORTED
	/* Never passed off as complete; a failure keeps its own status. */
	if (smlm_posix_trace_partial(h->port)) {
		say_prefix(o->trace);
		fputs("the trace is partial: the trace buffer overflowed\n",
		    stderr);
		if (status == HOST_EXIT_SUCCESS)
			status = HOST_EXIT_PARTIAL;
	}
#endif
	return (status);
}

/*
 * Steps 2 and 3 on the count images at paths, which h then holds: false with
 * a diagnostic when one is not read or not admitted.
 */
static bool
take_images(held_t *h, size_t count, char *const paths[], bool for_board)
{
	h->images = calloc(count, sizeof(h->images[0]));
	if (h->images == NULL) {
		say(NULL, "out of memory");
		return (false);
	}
	h->count = count;
	for (size_t i = 0; i < count; i++)
		h->images[i].path = paths[i];
	return (read_images(h->images, count, for_board));
}

/*
 * What smlm run puts on the board: the image at path, or with path NULL the
 * project of the current directory.  The images read are held's.
 */
typedef struct run_order {
	held_t		*held;
	char		*path;
	char		built[PROJECT_PATH_BYTES];
	project_t	project;
} run_order_t;

static bool
take_board_image(run_order_t *order, char *path, board_program_t *program)
{
	const section_file_t *file;

	if (!take_images(order->held, 1, &path, true))
		return (false);
	file = &order->held->images[0].file;
	if (file->size > BOARD_IMAGE_BYTES) {
		say(order->path, "the image is larger than a board holds");
		return (false);
	}
	program->image = file->bytes;
	program->size = file->size;
	fault_image_read(&program->faults, file->bytes, file->size);
	return (true);
}

/* A count of bytes with its thousands apart. */
static void
put_bytes(size_t bytes)
{
	if (bytes >= 1000)
		printf("%zu,%03zu", bytes / 1000, bytes % 1000);
	else
		printf("%zu", bytes);
}

/*
 * Why the program is not built, but for what smlmc has said itself; status is as
 * project_build() gives it.
 */
static void
say_build(tool_end_t end, int status)
{
	switch (end) {
	case TOOL_DONE:
		return;
	case TOOL_FAILED:
		if (status == -1)
			say(NULL, "smlmc could not be started");
		else if (status > 128)
			say(NULL, "smlmc was ended by a signal");
		return;
	case TOOL_MISSING:
		say(NULL, "smlmc is missing: it belongs beside smlm");
		return;
	case TOOL_STOPPED:
		say(NULL, "smlmc did not end and was stopped");
		return;
	case TOOL_INTERRUPTED:
		fputs("Interrupted. Nothing was written.\n", stderr);
		return;
	}
}

/* Builds the project; *status is smlmc's exit status when it has one. */
static bool
build_project(run_order_t *order, const char *places,
    int (*interrupted)(void), int *status)
{
	int left;
	const tool_end_t end = project_build(&order->project, order->built,
	    places, interrupted, &left);

#ifdef SMLM_SMLM_SEED_BUILD_IGNORED
	/* Seeded fault: what the build said of itself is not looked at. */
	return (true);
#endif
	if (end == TOOL_DONE)
		return (true);
	say_build(end, left);
	if (end == TOOL_FAILED && left > 0)
		*status = left;
	return (false);
}

static bool
read_places(project_t *project, const char *path)
{
	section_file_t file;
	char *text;

	if (!section_read(TOOL, (untrusted_text_t){ path }, PLACES_MAX,
	    &file))
		return (false);
	text = realloc(file.bytes, file.size + 1);
	if (text == NULL) {
		free(file.bytes);
		say(NULL, "out of memory");
		return (false);
	}
	text[file.size] = '\0';
	if (project_take_places(project, text, file.size))
		return (true);
	say(NULL, "smlmc is not of this smlm's release: use the two of one "
	    "release");
	return (false);
}

/* board_maker_t over a run_order_t. */
static bool
make_program(void *context, const char *directory, int (*interrupted)(void),
    board_program_t *program, int *status)
{
	run_order_t *const order = context;
	char places[PROJECT_PATH_BYTES];

	*status = HOST_EXIT_REFUSED;
	if (order->path != NULL)
		return (take_board_image(order, order->path, program));
	if (!project_find(&order->project, stderr))
		return (false);
	if (snprintf(order->built, sizeof(order->built), "%s/program.img",
	    directory) >= (int)sizeof(order->built) ||
	    snprintf(places, sizeof(places), "%s/places", directory) >=
	    (int)sizeof(places)) {
		say(NULL, "the directory for temporary files has too long a "
		    "name");
		return (false);
	}
	if (!build_project(order, places, interrupted, status) ||
	    !read_places(&order->project, places) ||
	    !take_board_image(order, order->built, program))
		return (false);
	program->project = &order->project;
	fputs("Built ", stdout);
	put_untrusted(stdout,
	    (untrusted_text_t){ order->project.name_untrusted });
	fputs(", ", stdout);
	put_bytes(program->size);
	fputs(" bytes.\n", stdout);
	(void)fflush(stdout);
	return (true);
}

/* Whether smlm run alone could mean a file of that name here. */
static bool
is_ambiguous(void)
{
	struct stat found;

	if (stat("run", &found) != 0 || !S_ISREG(found.st_mode))
		return (false);
	say(NULL, "this directory has a file named run. To run that image on "
	    "this computer: smlm ./run. To put the project here on a board, "
	    "give the file another name");
	return (true);
}

/*
 * smlm run and smlm stop.  False when the command line is neither; otherwise
 * *status is the command's.
 */
static bool
run_board(held_t *h, int argc, char *argv[], int *status)
{
	run_order_t order = { .held = h };

	*status = HOST_EXIT_REFUSED;
	if (argc >= 2 && strcmp(argv[1], "stop") == 0) {
		if (argc == 2)
			*status = board_command(NULL, NULL, &h->signo);
		else
			usage();
		return (true);
	}
	if (argc < 2 || strcmp(argv[1], "run") != 0)
		return (false);
	if (argc > 3 || (argc == 3 && argv[2][0] == '-')) {
		usage();
		return (true);
	}
	if (argc == 2 && is_ambiguous())
		return (true);
	order.path = argc == 3 ? argv[2] : NULL;
	*status = board_command(make_program, &order, &h->signo);
	project_release(&order.project);
	return (true);
}

/* Real time: steps 2 to 5 on the count images at paths. */
static int
run_images(held_t *h, size_t count, char *const paths[])
{
	smlm_config_t cfg;
	smlm_engine_t *e;
	watched_t watched;
	uint32_t processes = 0;
	smlm_posix_t *p;
	smlm_arena_t arena;
	smlm_err err;
	int rc;

	if (!take_images(h, count, paths, false))
		return (HOST_EXIT_REFUSED);

	if (!size_engine(h->images, count, &cfg))
		return (HOST_EXIT_REFUSED);
	arena.memory_class = SMLM_MEMORY_NORMAL;
	if (smlm_size_arenas(&arena, 1, &cfg) != SMLM_OK) {
		say(NULL, "the images need more memory than one engine holds");
		return (HOST_EXIT_REFUSED);
	}
	arena.base = h->arenas[SMLM_MEMORY_NORMAL - 1] =
	    aligned_alloc(SMLM_ARENA_ALIGN, arena.bytes);
	if (arena.base == NULL) {
		say(NULL, "out of memory");
		return (HOST_EXIT_REFUSED);
	}

	rc = smlm_posix_create_real(&p);
	if (rc != 0) {
		fprintf(stderr, TOOL ": cannot create the port: %s\n",
		    strerror(rc));
		return (HOST_EXIT_REFUSED);
	}
	h->port = p;
	rc = smlm_posix_init(p, &e, &arena, 1, &cfg, &err);
	if (err != SMLM_OK) {
		/* The configuration and arena are smlm's own: a bug. */
		fprintf(stderr, TOOL ": the engine refused its configuration "
		    "(error %lu)\n", (unsigned long)err);
		return (HOST_EXIT_REFUSED);
	}
	if (rc != 0) {
		fprintf(stderr, TOOL ": cannot start the port's thread: %s\n",
		    strerror(rc));
		return (HOST_EXIT_REFUSED);
	}

	for (size_t i = 0; i < count; i++) {
		const smlm_image_t image = { .bytes = h->images[i].file.bytes,
		    .size = h->images[i].file.size };

		err = smlm_load(e, &image, NULL, NULL);
		if (err != SMLM_OK) {
			say_load_refusal(h->images[i].path, err);
			return (HOST_EXIT_REFUSED);
		}
	}
	err = smlm_start(e);
	if (err != SMLM_OK) {
		fprintf(stderr, TOOL ": the engine did not start (error %lu)\n",
		    (unsigned long)err);
		return (HOST_EXIT_REFUSED);
	}
	rc = host_catch_signals(e, p);
	if (rc != 0) {
		fprintf(stderr, TOOL ": cannot catch signals: %s\n",
		    strerror(rc));
		return (HOST_EXIT_REFUSED);
	}

	for (uint32_t i = 0; i < count; i++)
		processes += smlm_engine_processes(e, i);
	/* One more, since none of no size is no error. */
	h->said = calloc((size_t)processes + 1, sizeof(*h->said));
	if (h->said == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		return (HOST_EXIT_REFUSED);
	}
	watched = (watched_t){ .e = e, .images = h->images,
	    .count = (uint32_t)count, .said = h->said };
	return (host_loop(p, say_faults, &watched) == HOST_END_IDLE ?
	    idle_status(&watched) : HOST_EXIT_ENDED);
}

/*
 * Runs, then releases what the run acquired.  From the release on, a signal
 * takes its default action, and one caught before is raised again here, so
 * none is lost between the loop's end and the exit.
 */
int
main(int argc, char *argv[])
{
	held_t h = { .images = NULL };
	const int status = run(&h, argc, argv);
	int signo = h.signo;

	release(&h);
	if (signo == 0)
		signo = host_signal();
	if (signo != 0) {
		(void)raise(signo);
		return (128 + signo);
	}
	return (status);
}
