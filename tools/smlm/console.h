/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A board's serial console, read and never written: it is opened for reading
 * alone, and what arrives is neither changed nor echoed.
 */

#ifndef SMLM_CONSOLE_H
#define SMLM_CONSOLE_H

#include <stddef.h>
#include <stdint.h>

/* The descriptor of the console at path, or -1. */
int	console_open(const char *path);

/*
 * The bytes read within wait_ms, 0 for none, or -1 once the console is gone.
 */
int	console_read(int fd, uint8_t *bytes, size_t room, int wait_ms);

#endif /* !SMLM_CONSOLE_H */
