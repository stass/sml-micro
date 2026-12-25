/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Where the program that runs lies on this computer. */

#ifndef SMLM_OWN_PATH_H
#define SMLM_OWN_PATH_H

#include <stdbool.h>
#include <stddef.h>

/*
 * The path of this program's own file, its symbolic links resolved, so that
 * what an installation has beside it is found from a link to it too.  False
 * when the system does not tell it or it does not fit.
 */
bool	own_path(char *path, size_t room);

#endif /* !SMLM_OWN_PATH_H */
