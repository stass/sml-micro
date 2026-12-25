/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* One run of another program (tool_run.h). */

#define	_XOPEN_SOURCE	700

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "tool_run.h"

extern char **environ;

/* How long the program's exit or an interrupt can go unseen. */
#define	LOOK_MS		20
/* More reads than a pipe can hold once no one writes to it. */
#define	LAST_READS	512

static int64_t
now_ms(void)
{
	struct timespec t;

	(void)clock_gettime(CLOCK_MONOTONIC, &t);
	return ((int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

/* Adds count bytes to out, whose oldest bytes make room for them. */
static void
keep(tool_output_t *out, const char *bytes, size_t count)
{
	size_t over;

	if (out->length + count > TOOL_OUTPUT_BYTES) {
		over = out->length + count - TOOL_OUTPUT_BYTES;
		memmove(out->untrusted, out->untrusted + over,
		    out->length - over);
		out->length -= over;
	}
	memcpy(out->untrusted + out->length, bytes, count);
	out->length += count;
}

/*
 * Has the program meet a closed pipe as programs do, which its caller may have
 * ignored: an ignored signal stays ignored across exec, a caught one does not.
 */
static int
give_signals(posix_spawnattr_t *attributes)
{
	sigset_t usual;

	(void)sigemptyset(&usual);
	(void)sigaddset(&usual, SIGPIPE);
	return (posix_spawnattr_setsigdefault(attributes, &usual));
}

/*
 * Starts argv in a process group of its own, its output going to the
 * descriptor output, or with -1 where this program's goes.  Returns 0 or the
 * error.
 */
static int
start(pid_t *pid, char *const argv[], int output)
{
	posix_spawn_file_actions_t files;
	posix_spawnattr_t attributes;
	int rc;

	rc = posix_spawn_file_actions_init(&files);
	if (rc != 0)
		return (rc);
	rc = posix_spawnattr_init(&attributes);
	if (rc != 0) {
		(void)posix_spawn_file_actions_destroy(&files);
		return (rc);
	}
	if ((rc = posix_spawn_file_actions_addopen(&files, STDIN_FILENO,
	    "/dev/null", O_RDONLY, 0)) == 0 &&
	    (output == -1 ||
	    ((rc = posix_spawn_file_actions_adddup2(&files, output,
	    STDOUT_FILENO)) == 0 &&
	    (rc = posix_spawn_file_actions_adddup2(&files, output,
	    STDERR_FILENO)) == 0)) &&
	    (rc = posix_spawnattr_setflags(&attributes,
	    POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF)) == 0 &&
	    (rc = give_signals(&attributes)) == 0 &&
	    (rc = posix_spawnattr_setpgroup(&attributes, 0)) == 0)
		rc = posix_spawnp(pid, argv[0], &files, &attributes, argv,
		    environ);
	(void)posix_spawnattr_destroy(&attributes);
	(void)posix_spawn_file_actions_destroy(&files);
	return (rc);
}

/*
 * Keeps what one read of the pipe gives within wait_ms; false when it gives
 * nothing.  One read at a time, so that a program that never stops writing
 * cannot hold the caller past its deadline.
 */
static bool
drain(int from, int wait_ms, tool_output_t *out)
{
	struct pollfd p = { .fd = from, .events = POLLIN };
	char bytes[TOOL_OUTPUT_BYTES];
	ssize_t count;

	if (poll(&p, 1, wait_ms) <= 0)
		return (false);
	count = read(from, bytes, sizeof(bytes));
	if (count <= 0) {
		/* Its end: the program's exit is still to come. */
		(void)poll(NULL, 0, wait_ms);
		return (false);
	}
	keep(out, bytes, (size_t)count);
	return (true);
}

/*
 * Whether the program has exited.  Its status is left to be taken, so its
 * number, which is its group's, belongs to nothing else yet; that needs a
 * SIGCHLD that is not ignored, as the caller sees to.
 */
static bool
exited(pid_t pid)
{
	siginfo_t info = { .si_pid = 0 };

	return (waitid(P_PID, (id_t)pid, &info, WEXITED | WNOHANG |
	    WNOWAIT) == 0 && info.si_pid == pid);
}

/*
 * Kills the program and its group, and takes the program's status.  A process
 * that the program was starting as it was killed may have missed the first
 * signal: it is in the group once the program has exited, so the second one
 * meets it, sent while the program's number is still its group's.
 */
static int
end_group(pid_t pid)
{
	siginfo_t info;
	int status = 0;

#ifndef SMLM_BOARD_SEED_GROUP_LEFT
	(void)kill(-pid, SIGKILL);
#endif
	(void)kill(pid, SIGKILL);
	while (waitid(P_PID, (id_t)pid, &info, WEXITED | WNOWAIT) == -1 &&
	    errno == EINTR)
		continue;
#ifndef SMLM_BOARD_SEED_GROUP_LEFT
	(void)kill(-pid, SIGKILL);
#endif
	while (waitpid(pid, &status, 0) == -1 && errno == EINTR)
		continue;
	return (status);
}

/* Why the wait for the program is over before its exit, or TOOL_DONE. */
static tool_end_t
cut_short(int64_t ends, int (*interrupted)(void))
{
	return (interrupted() ? TOOL_INTERRUPTED :
	    now_ms() >= ends ? TOOL_STOPPED : TOOL_DONE);
}

/* How a program ended whose wait ended so, and which had this status. */
static tool_end_t
ended(tool_end_t end, int status)
{
	return (end == TOOL_DONE && (!WIFEXITED(status) ||
	    WEXITSTATUS(status) != 0) ? TOOL_FAILED : end);
}

tool_end_t
tool_run(char *const argv[], unsigned seconds, int (*interrupted)(void),
    tool_output_t *out)
{
	const int64_t ends = now_ms() + (int64_t)seconds * 1000;
	tool_end_t end = TOOL_DONE;
	int output[2], rc, status;
	const char *why;
	pid_t pid;

	out->length = 0;
	if (pipe(output) != 0)
		return (TOOL_FAILED);
	(void)fcntl(output[0], F_SETFD, FD_CLOEXEC);
	(void)fcntl(output[1], F_SETFD, FD_CLOEXEC);
	rc = start(&pid, argv, output[1]);
	(void)close(output[1]);
	if (rc != 0) {
		(void)close(output[0]);
		why = strerror(rc);
		keep(out, why, strlen(why));
		return (rc == ENOENT ? TOOL_MISSING : TOOL_FAILED);
	}

	while (!exited(pid)) {
		end = cut_short(ends, interrupted);
		if (end != TOOL_DONE)
			break;
		(void)drain(output[0], LOOK_MS, out);
	}
	status = end_group(pid);
	for (int i = 0; i < LAST_READS && drain(output[0], 0, out); i++)
		continue;
	(void)close(output[0]);
	return (ended(end, status));
}

tool_end_t
tool_run_openly(char *const argv[], unsigned seconds,
    int (*interrupted)(void), int *status)
{
	const int64_t ends = now_ms() + (int64_t)seconds * 1000;
	tool_end_t end = TOOL_DONE;
	int rc, how;
	pid_t pid;

	*status = -1;
	rc = start(&pid, argv, -1);
	if (rc != 0)
		return (rc == ENOENT ? TOOL_MISSING : TOOL_FAILED);
	while (end == TOOL_DONE && !exited(pid)) {
		(void)poll(NULL, 0, LOOK_MS);
		end = cut_short(ends, interrupted);
	}
	how = end_group(pid);
	*status = WIFEXITED(how) ? WEXITSTATUS(how) : 128 + WTERMSIG(how);
	return (ended(end, how));
}
