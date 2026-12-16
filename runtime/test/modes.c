/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "modes.h"
#include "support.h"
#include "unit.h"

/*
 * The command line of one list: the program name, then the names on the
 * command line of that list's cases.  argc is 1 when the command line
 * names none of them.
 */
typedef struct command command_t;

struct command {
	char	**argv;
	int	  argc;
};

static bool	has_case(const smlm_unit_case_t cases[], size_t count,
    const char *name);
static command_t command_of(const smlm_unit_case_t cases[], size_t count,
    int argc, char *argv[]);

/* The number of the mode being run (smlm_mode_number). */
static size_t	running;

int
smlm_modes_main(const smlm_unit_case_t each_mode[], size_t each_count,
    const smlm_unit_case_t once[], size_t once_count, int argc, char *argv[])
{
	command_t each_command, once_command;
	smlm_mode_t mode;
	int first_failure, i, status;
	bool each_selected, once_selected;

	for (i = 1; i < argc; i++)
		if (!has_case(each_mode, each_count, argv[i]) &&
		    !has_case(once, once_count, argv[i])) {
			fprintf(stderr, "%s: no case named %s\n", argv[0],
			    argv[i]);
			return (2);
		}
	each_command = command_of(each_mode, each_count, argc, argv);
	once_command = command_of(once, once_count, argc, argv);
	each_selected = argc <= 1 || each_command.argc > 1;
	once_selected = argc <= 1 || once_command.argc > 1;
	first_failure = 0;
	for (running = 0; each_selected && running < SMLM_MODES; running++) {
		mode = smlm_mode_number(running);
		printf("%s dispatch, block charging %s\n",
		    smlm_strategy_name(mode.strategy),
		    mode.block_charging ? "on" : "off");
		status = smlm_unit_main(each_mode, each_count,
		    each_command.argc, each_command.argv);
		if (first_failure == 0)
			first_failure = status;
	}
	running = 0;
	if (once_selected) {
		printf("cases run once\n");
		status = smlm_unit_main(once, once_count, once_command.argc,
		    once_command.argv);
		if (first_failure == 0)
			first_failure = status;
	}
	free(each_command.argv);
	free(once_command.argv);
	return (first_failure);
}

smlm_mode_t
smlm_mode(void)
{
	return (smlm_mode_number(running));
}

static bool
has_case(const smlm_unit_case_t cases[], size_t count, const char *name)
{
	size_t i;

	for (i = 0; i < count; i++)
		if (strcmp(cases[i].name, name) == 0)
			return (true);
	return (false);
}

static command_t
command_of(const smlm_unit_case_t cases[], size_t count, int argc,
    char *argv[])
{
	command_t c;
	int i;

	c.argv = malloc(((size_t)argc + 1) * sizeof(*c.argv));
	if (c.argv == NULL) {
		fprintf(stderr, "%s: out of memory\n", argv[0]);
		exit(1);
	}
	c.argv[0] = argv[0];
	c.argc = 1;
	for (i = 1; i < argc; i++)
		if (has_case(cases, count, argv[i]))
			c.argv[c.argc++] = argv[i];
	c.argv[c.argc] = NULL;
	return (c);
}
