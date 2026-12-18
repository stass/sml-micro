/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm: runs images on a POSIX host (design section 21, "smlm"), a small
 * program over the runtime (include/smlmicro.h) and the POSIX port
 * (smlm_posix.h), in real time:
 *
 *	smlm IMAGE...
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
 *     the port, initializes and attaches the engine, loads every image and
 *     starts the engine;
 *  5. runs the host loop (host_loop.h) with SIGINT and SIGTERM caught;
 *  6. releases what it holds, in reverse order of acquisition, and ends.
 *
 * main() runs everything through run() and then releases once, through
 * release(), whatever run() acquired (the signals, the port, the arena and
 * the images), on every path, a refusal's included; a process the second
 * signal ends by its default action frees nothing, as its end frees all.
 *
 * It ends with HOST_EXIT_REFUSED (2) and one diagnostic, having run
 * nothing, at any refusal of steps 1 to 4; with HOST_EXIT_IDLE (0) when the
 * engine is idle with nothing outstanding; with HOST_EXIT_ENDED (1) when a
 * run finds the end of the engine's time; and by the signal itself, its
 * default action restored and the signal raised again once the port is
 * quiet, at the first SIGINT or SIGTERM, so the shell that started smlm
 * sees how it ended.  This build's loader starts no process (loader.c), so
 * an image that loads runs nothing and the engine is idle from its first
 * run.  smlm offers no status from how each process ended, no exit route,
 * no orderly end and no logical time (plan M9c.7 and M2.5c; tracker
 * smlm_idle_end_stands_in).
 *
 * Every diagnostic starts "smlm: ".  A path is the user's text and reaches
 * standard error only through put_untrusted(), the host tools' one escaping
 * funnel; nothing of an image's bytes is printed, and a refusal's words are
 * the verifier's (image_verdict_put).
 */

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "engine.h"
#include "host_loop.h"
#include "section_file.h"
#include "smlm_isa.h"
#include "smlm_posix.h"
#include "smlmicro.h"
#include "verdict.h"

/* The program's name, which starts every diagnostic. */
#define	TOOL	"smlm"

/*
 * The most bytes the images of one command line hold together: the memory
 * a command line can make smlm read and keep, past the bound on one image.
 */
#define	IMAGES_TOTAL_MAX	((size_t)256 << 20)

/* An image as read and judged: its bytes, which smlm keeps, and its path. */
typedef struct image {
	section_file_t	 file;
	size_t		 code_bytes;
	const char	*path;
} image_t;

/*
 * What smlm acquires, in order: the images, whose bytes the engine borrows,
 * the arena the engine lives in, and the port.  A member not yet acquired is
 * NULL; release() gives back the rest, after run() returns.
 */
typedef struct held {
	image_t		*images;
	size_t		 count;
	void		*arena;
	smlm_posix_t	*port;
} held_t;

static bool		 add_room(uint32_t *share, size_t bytes);
static bool		 hold_console(void);
static const char	*load_refusal(smlm_err err);
static bool		 read_images(image_t images[], size_t count);
static void		 release(held_t *h);
static int		 run(held_t *h, int argc, char *argv[]);
static bool		 size_engine(const image_t images[], size_t count,
			    smlm_config_t *cfg);
static void		 say(const char *path, const char *what);
static void		 say_prefix(const char *path);
static void		 say_verdict(const char *path,
			    const image_verdict_t *v);
static void		 usage(void);

static void
usage(void)
{
	fputs("usage: smlm IMAGE...\n", stderr);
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
 * the cap is longer than either allows and is refused unread past it.
 */
static bool
read_images(image_t images[], size_t count)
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

		verdict = image_judge(SMLM_ISA_ROLE_APP, image->file.bytes,
		    image->file.size);
		if (verdict.kind != IMAGE_ADMITTED) {
			say_verdict(image->path, &verdict);
			return (false);
		}
		image->code_bytes = verdict.code_bytes;
	}
	return (true);
}

/*
 * Adds bytes, rounded up to SMLM_ARENA_ALIGN as the engine's funnel rounds
 * each block (design section 14, "Reservation"), to a share of the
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
 * loads that follow find the same room for theirs (design section 14,
 * "Reservation").
 */
static bool
size_engine(const image_t images[], size_t count, smlm_config_t *cfg)
{
	smlm_demand_t demand;
	size_t scratch = 0;

	if (count > UINT32_MAX)
		return (false);
	*cfg = (smlm_config_t){ .apps = (uint32_t)count };
	for (size_t i = 0; i < count; i++) {
		demand = smlm_load_demand(images[i].code_bytes,
		    (cfg->options & SMLM_OPTION_NO_BLOCK_CHARGING) == 0);
		if (!add_room(&cfg->fast_bytes, demand.fast) ||
		    !add_room(&cfg->normal_bytes, demand.normal))
			return (false);
		if (demand.scratch > scratch)
			scratch = demand.scratch;
	}
	return (add_room(&cfg->normal_bytes, scratch));
}

/* Why smlm_load() refused an image the verifier admitted. */
static const char *
load_refusal(smlm_err err)
{
	switch (err) {
	case SMLM_ERR_UNSUPPORTED:
		return ("not loaded: it needs what this build does not offer "
		    "(unsupported): a policy, or a section beyond its code, "
		    "function table, shapes and debug metadata");
	case SMLM_ERR_IMAGE:
		return ("not loaded: the loader refused the image");
	case SMLM_ERR_ARENA_OVERLAP:
		return ("not loaded: the image shares a byte with an arena");
	case SMLM_ERR_APPS:
		return ("not loaded: every app slot holds an app");
	case SMLM_ERR_MEMORY:
		/* smlm sized the engine for every image: a bug of smlm's. */
		return ("not loaded: the engine has no room left for it, "
		    "which smlm sized for every image (a bug)");
	default:
		return ("not loaded: the loader gave an error of no known "
		    "kind");
	}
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
	free(h->arena);
	if (h->images != NULL) {
		for (size_t i = h->count; i > 0; i--)
			free(h->images[i - 1].file.bytes);
		free(h->images);
	}
	*h = (held_t){ .images = NULL };
}

/*
 * Steps 1 to 5: returns the exit status, with what it acquired left in h
 * for main() to release.
 */
static int
run(held_t *h, int argc, char *argv[])
{
	smlm_config_t cfg;
	smlm_engine_t *e;
	smlm_posix_t *p;
	smlm_arena_t arena;
	size_t count, normal, fast;
	smlm_err err;
	int rc;

	if (!hold_console()) {
		/* Heard only if standard error is open. */
		say(NULL, "cannot hold a closed standard descriptor");
		return (HOST_EXIT_REFUSED);
	}
	if (argc < 2) {
		usage();
		return (HOST_EXIT_REFUSED);
	}
	/* Options are reserved: an image whose name starts so is ./NAME. */
	for (int i = 1; i < argc; i++) {
		if (argv[i][0] == '-') {
			say(argv[i], "no such option");
			usage();
			return (HOST_EXIT_REFUSED);
		}
	}

	count = (size_t)argc - 1;
	h->images = calloc(count, sizeof(h->images[0]));
	if (h->images == NULL) {
		say(NULL, "out of memory");
		return (HOST_EXIT_REFUSED);
	}
	h->count = count;
	for (size_t i = 0; i < count; i++)
		h->images[i].path = argv[i + 1];
	if (!read_images(h->images, count))
		return (HOST_EXIT_REFUSED);

	if (!size_engine(h->images, count, &cfg)) {
		say(NULL, "the images need more memory than one engine holds");
		return (HOST_EXIT_REFUSED);
	}
	normal = smlm_required(&cfg, SMLM_MEMORY_NORMAL);
	fast = smlm_required(&cfg, SMLM_MEMORY_FAST);
	/* Without a FAST arena, the NORMAL arena holds both figures. */
	if (normal == SIZE_MAX || fast == SIZE_MAX ||
	    ckd_add(&arena.bytes, normal, fast)) {
		say(NULL, "the images need more memory than one engine holds");
		return (HOST_EXIT_REFUSED);
	}
	arena.memory_class = SMLM_MEMORY_NORMAL;
	arena.base = h->arena = aligned_alloc(SMLM_ARENA_ALIGN, arena.bytes);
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
	err = smlm_init(&e, &arena, 1, &cfg, smlm_posix_port(p));
	if (err != SMLM_OK) {
		/* The configuration and arena are smlm's own: a bug. */
		fprintf(stderr, TOOL ": the engine refused its configuration "
		    "(error %lu)\n", (unsigned long)err);
		return (HOST_EXIT_REFUSED);
	}
	rc = smlm_posix_attach(p, e);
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
			say(h->images[i].path, load_refusal(err));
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

	return (host_loop(e, p) == HOST_END_IDLE ? HOST_EXIT_IDLE :
	    HOST_EXIT_ENDED);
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
	int signo;

	release(&h);
	signo = host_signal();
	if (signo != 0) {
		(void)raise(signo);
		return (128 + signo);
	}
	return (status);
}
