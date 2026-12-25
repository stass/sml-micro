/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm run and smlm stop on this computer (board.h, board_command()): the
 * host's one lock for an RP2040 board, the signals that end the command, the
 * directory for picotool's files, and the calls of board_host_t over them.
 */

#define	_XOPEN_SOURCE	700
#if defined(__APPLE__)
#define	_DARWIN_C_SOURCE	/* flock, mkdtemp */
#elif defined(__FreeBSD__)
#define	__BSD_VISIBLE	1	/* flock */
#else
#define	_DEFAULT_SOURCE		/* flock */
#endif

#include <sys/types.h>
#include <sys/file.h>
#include <sys/stat.h>

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "board.h"
#include "console.h"
#include "host_loop.h"

/*
 * The lock of the RP2040 board that a computer has, under the user's home
 * directory: whatever drives the board holds it.
 */
#define	LOCK_DIRECTORY	".smlm-board"
#define	LOCK_NAME	"board-rp2040"

#define	PATH_ROOM	900

/* The signals that end the command, once picotool is ended. */
static const int	ending[] = { SIGINT, SIGTERM, SIGHUP, SIGQUIT };
#define	ENDING		(sizeof(ending) / sizeof(ending[0]))

/* The signal that came, or 0. */
static volatile sig_atomic_t	caught;

/* What a command holds on this computer: -1 and "" while it does not. */
typedef struct computer {
	int			lock;
	int			console;
	char			directory[PATH_ROOM];
	struct sigaction	before[ENDING];
} computer_t;

static void
on_signal(int signo)
{
	caught = signo;
}

static int
was_interrupted(void)
{
	return (caught != 0);
}

/* ---- the calls of board_host_t ------------------------------------------ */

static bool
list_devices(void *context, usb_devices_t *out)
{
	(void)context;
	return (usb_devices_list(out));
}

static tool_end_t
run_tool(void *context, char *const argv[], unsigned seconds,
    tool_output_t *out)
{
	(void)context;
	return (tool_run(argv, seconds, was_interrupted, out));
}

static bool
open_console(void *context, const usb_device_t *device)
{
	computer_t *const c = context;
	char path[USB_CONSOLE_PATH];

	if (!usb_devices_console(device, path))
		return (false);
	c->console = console_open(path);
	return (c->console != -1);
}

static int
read_console(void *context, uint8_t *bytes, size_t room, int wait_ms)
{
	const computer_t *const c = context;
	const int count = console_read(c->console, bytes, room, wait_ms);

	return (count >= 0 ? count : BOARD_CONSOLE_LOST);
}

static void
close_console(void *context)
{
	computer_t *const c = context;

	(void)close(c->console);
	c->console = -1;
}

static int64_t
now_ms(void *context)
{
	struct timespec t;

	(void)context;
	(void)clock_gettime(CLOCK_MONOTONIC, &t);
	return ((int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

static void
sleep_ms(void *context, int ms)
{
	(void)context;
	(void)poll(NULL, 0, ms);
}

static bool
interrupted(void *context)
{
	(void)context;
	return (was_interrupted() != 0);
}

/*
 * A pipe whose reader has left says so; a file never does.  macOS tells it only
 * of a pipe that is asked for room.
 */
static bool
is_read(void *context)
{
	struct pollfd p = { .fd = STDOUT_FILENO, .events = POLLOUT };

	(void)context;
	return (poll(&p, 1, 0) <= 0 || (p.revents & (POLLERR | POLLHUP)) == 0);
}

static void
found(void *context, const smlm_slot_identity_t *identity)
{
	(void)context;
	board_say_found(stdout, identity);
	(void)fflush(stdout);
}

static void
fares(void *context, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report)
{
	(void)context;
	board_say_fares(stdout, program, was, report);
	(void)fflush(stdout);
}

/* ---- what the command holds --------------------------------------------- */

/*
 * Takes the lock, which each program started inherits with its descriptor:
 * should smlm be killed, a picotool that is still at work keeps it.
 */
static bool
take_lock(computer_t *c)
{
	const struct passwd *const user = getpwuid(getuid());
	char path[PATH_ROOM];
	int length;

	if (user == NULL)
		return (false);
	length = snprintf(path, sizeof(path), "%s/" LOCK_DIRECTORY,
	    user->pw_dir);
	if (length <= 0 || (size_t)length >= sizeof(path) ||
	    (mkdir(path, 0700) == -1 && errno != EEXIST))
		return (false);
	length = snprintf(path, sizeof(path), "%s/" LOCK_DIRECTORY "/"
	    LOCK_NAME, user->pw_dir);
	if (length <= 0 || (size_t)length >= sizeof(path))
		return (false);
	c->lock = open(path, O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
	return (c->lock != -1);
}

static bool
make_directory(computer_t *c)
{
	const char *base = getenv("TMPDIR");
	int length;

	if (base == NULL || base[0] != '/')
		base = "/tmp";
	length = snprintf(c->directory, sizeof(c->directory),
	    "%s/smlm.XXXXXX", base);
	if (length > 0 && (size_t)length < sizeof(c->directory) &&
	    mkdtemp(c->directory) != NULL)
		return (true);
	c->directory[0] = '\0';
	return (false);
}

/* Removes the directory with the files in it, which are the command's own. */
static void
remove_directory(const char *directory)
{
	const struct dirent *entry;
	DIR *const d = opendir(directory);

	if (d == NULL)
		return;
	while ((entry = readdir(d)) != NULL)
		(void)unlinkat(dirfd(d), entry->d_name, 0);
	(void)closedir(d);
	(void)rmdir(directory);
}

/*
 * A reader of smlm's words that leaves must not end it with the board half
 * way, nor at its exit, so SIGPIPE is ignored to the end of smlm.  A SIGCHLD
 * that the caller had ignored would hide how picotool ended.  SIGTTOU is ignored
 * for smlmc, which writes from a process group that is not the terminal's.
 */
static void
catch_signals(computer_t *c)
{
	struct sigaction action = { .sa_handler = on_signal };

	(void)signal(SIGPIPE, SIG_IGN);
	(void)signal(SIGCHLD, SIG_DFL);
	(void)signal(SIGTTOU, SIG_IGN);
	(void)sigemptyset(&action.sa_mask);
	for (size_t i = 0; i < ENDING; i++) {
		(void)sigaction(ending[i], NULL, &c->before[i]);
		/* A signal that the caller had ignored stays ignored. */
		if (c->before[i].sa_handler != SIG_IGN)
			(void)sigaction(ending[i], &action, NULL);
	}
}

static void
release(computer_t *c)
{
	if (c->directory[0] != '\0')
		remove_directory(c->directory);
	if (c->lock != -1)
		(void)close(c->lock);
	for (size_t i = 0; i < ENDING; i++)
		(void)sigaction(ending[i], &c->before[i], NULL);
}

/* The board of this computer; false with a message when it is not had. */
static bool
hold_board(computer_t *c)
{
	if (!take_lock(c)) {
		fputs("The lock of the board, ~/" LOCK_DIRECTORY "/" LOCK_NAME
		    ", could not be opened.\n", stderr);
		return (false);
	}
	if (flock(c->lock, LOCK_EX | LOCK_NB) == -1) {
		if (errno != EWOULDBLOCK) {
			fprintf(stderr, "The lock of the board, ~/"
			    LOCK_DIRECTORY "/" LOCK_NAME ", could not be "
			    "taken: %s.\n", strerror(errno));
			return (false);
		}
		fputs("Another command is using the board, such as an smlm run "
		    "in another window. End it with Ctrl-C or wait for it, and "
		    "run this again.\n", stderr);
		return (false);
	}
	return (true);
}

/* How smlm exits when a command that had the board ended so. */
static int
status_of(const board_outcome_t *o)
{
	if (o->end == BOARD_RUNS || o->end == BOARD_CLEARED ||
	    o->end == BOARD_LEFT || (o->end == BOARD_PROGRAM_ENDED &&
	    !board_has_fault(&o->report)))
		return (HOST_EXIT_SUCCESS);
	return (o->changed ? HOST_EXIT_FAILED : HOST_EXIT_REFUSED);
}

/* The work on the board, with its words; smlm's exit status. */
static int
work(computer_t *c, const board_program_t *program)
{
	const board_host_t host = {
		.context = c,
		.directory = c->directory,
		.list = list_devices,
		.tool = run_tool,
		.open_console = open_console,
		.read_console = read_console,
		.close_console = close_console,
		.now_ms = now_ms,
		.sleep_ms = sleep_ms,
		.interrupted = interrupted,
		.is_read = is_read,
		.found = found,
		.fares = fares,
	};
	board_outcome_t *outcome;
	int status;

	if (!hold_board(c))
		return (HOST_EXIT_REFUSED);
	outcome = malloc(sizeof(*outcome));
	if (outcome == NULL) {
		fputs("smlm: out of memory\n", stderr);
		return (HOST_EXIT_REFUSED);
	}
	board_write_slot(&host, program, outcome);
	status = status_of(outcome);
	board_say(status == HOST_EXIT_SUCCESS ? stdout : stderr, outcome,
	    SMLM_RELEASE);
	free(outcome);
	return (status);
}

int
board_command(board_maker_t *make, void *context, int *signo)
{
	computer_t computer = { .lock = -1, .console = -1 };
	board_program_t program = { .image = NULL };
	int status = HOST_EXIT_REFUSED;

	caught = 0;
	catch_signals(&computer);
	if (!make_directory(&computer))
		fputs("No directory for temporary files could be made. "
		    "Nothing was written.\n", stderr);
	else if (make == NULL)
		status = work(&computer, NULL);
	else if (make(context, computer.directory, was_interrupted, &program,
	    &status))
		status = work(&computer, &program);
	release(&computer);
	*signo = (int)caught;
	return (status);
}
