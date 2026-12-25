/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A run of another program from an argument list, under a deadline.  The
 * program and every process it starts are a group of their own, and none of
 * the group is left when the run returns.
 */

#ifndef SMLM_TOOL_RUN_H
#define SMLM_TOOL_RUN_H

#include <stddef.h>

typedef enum tool_end {
	TOOL_DONE,		/* it exited with 0 */
	TOOL_FAILED,		/* it exited with another status or by a signal */
	TOOL_STOPPED,		/* it passed its deadline and was killed */
	TOOL_INTERRUPTED,	/* the caller's interrupted() came: killed */
	TOOL_MISSING,		/* there is no such program */
} tool_end_t;

#define	TOOL_OUTPUT_BYTES	4096

/*
 * The last bytes, at most TOOL_OUTPUT_BYTES of them, that a run wrote to its
 * standard output and error: untrusted text.
 */
typedef struct tool_output tool_output_t;

struct tool_output {
	size_t	length;
	char	untrusted[TOOL_OUTPUT_BYTES];
};

/*
 * Runs argv[0], which PATH finds, with the arguments argv, which ends with
 * NULL, its standard input empty.  It inherits the descriptors that do not
 * close on exec.  interrupted is asked between short waits, and tells that
 * the run is to end.  The caller does not ignore SIGCHLD.
 */
tool_end_t	tool_run(char *const argv[], unsigned seconds,
    int (*interrupted)(void), tool_output_t *out);

/*
 * The same, but the program writes to the standard output and error of this
 * one, and *status is its exit status, 128 and the number of the signal that
 * ended it, or -1 when it did not start.
 */
tool_end_t	tool_run_openly(char *const argv[], unsigned seconds,
    int (*interrupted)(void), int *status);

#endif /* !SMLM_TOOL_RUN_H */
