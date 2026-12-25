/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A new project: a directory with a program that blinks an LED. */

#ifndef SMLM_NEW_PROJECT_H
#define SMLM_NEW_PROJECT_H

#include <stdbool.h>

/*
 * Makes the directory name_untrusted here, with the program and the project
 * file of its name, and says on standard output what to do next.  False, with
 * why on standard error, when the name does not do, something of that name is
 * here already, or a file could not be written; what it made is then removed.  A signal that
 * ends the program in between leaves what is there.
 */
bool	new_project(const char *name_untrusted);

#endif /* !SMLM_NEW_PROJECT_H */
