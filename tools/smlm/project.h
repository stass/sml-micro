/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The project of a directory: its project file NAME.toml and the program
 * NAME.sml beside it, how smlmc builds them, and where the project file states
 * what the image holds of it.
 *
 * Every text here is a person's or a file system's, untrusted, and reaches a
 * terminal only escaped.
 */

#ifndef SMLM_PROJECT_H
#define SMLM_PROJECT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "tool_run.h"

#define	PROJECT_NAME_BYTES	256
#define	PROJECT_PATH_BYTES	1024

/* The memory keys of a process class. */
typedef enum project_size_key {
	PROJECT_STACK,
	PROJECT_HEAP,
	PROJECT_SCRATCH,
	PROJECT_MAILBOX,
	PROJECT_SIZES,
} project_size_key_t;

/*
 * What a program's image holds of the project file, with the line that states
 * it, or line 0 where the file does not: each need, by its number, with the name
 * of its kind, its field and the device it asks for; and each process class, by
 * its number, with its memory, 0 bytes where the image has none of a key.
 */
typedef struct project_need {
	uint32_t	line;
	const char	*kind_untrusted;
	const char	*field_untrusted;
	const char	*asked_untrusted;
} project_need_t;

typedef struct project_size {
	uint32_t	line;
	uint32_t	bytes;
} project_size_t;

typedef struct project_class {
	uint32_t	line;
	uint32_t	slots;
	const char	*name_untrusted;
	project_size_t	sizes[PROJECT_SIZES];
} project_class_t;

/* The names of the memory keys, as a project file writes them. */
extern const char *const	project_size_names[PROJECT_SIZES];

/*
 * A project: its name, its two files, and once it is built its places.  text
 * holds the words that the places point into.  It is to begin all zero.
 */
typedef struct project {
	char		name_untrusted[PROJECT_NAME_BYTES];
	char		file_untrusted[PROJECT_NAME_BYTES];
	char		program_untrusted[PROJECT_NAME_BYTES];

	char		*text;
	project_need_t	*needs;
	size_t		need_count;
	project_class_t	*classes;
	size_t		class_count;
} project_t;

/*
 * Finds the project of the current directory; false, with why on the stream
 * to, when it has none, more than one, or one without its program.
 */
bool	project_find(project_t *project, FILE *to);

/*
 * Builds the project with smlmc, whose words go where this program's go: the
 * image to the file at image, the places to the one at places.  *status is as
 * tool_run_openly() gives it.  smlmc is the program in the directory of this one, or
 * else the one that PATH finds.
 */
tool_end_t	project_build(const project_t *project, const char *image,
    const char *places, int (*interrupted)(void), int *status);

/*
 * Reads the places from the length bytes at text, which the project takes as
 * its own, a zero byte after them.  False when they are not places.
 */
bool	project_take_places(project_t *project, char *text, size_t length);

/* Frees what the places hold. */
void	project_release(project_t *project);

#endif /* !SMLM_PROJECT_H */
