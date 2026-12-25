/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A board's serial console: one that is only listened to, opened for reading
 * alone, or the port that a board is loaded through.  What arrives is neither
 * changed nor echoed.
 */

#ifndef SMLM_CONSOLE_H
#define SMLM_CONSOLE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The descriptor of the console at path, or -1. */
int	console_open(const char *path);

/*
 * The descriptor of the port at path, to read and to write at that rate, or -1
 * with the reason in errno, which is EINVAL where the port does not take the
 * rate.  While it is open no other program can open the port, unless the system
 * lets that one do anything.
 */
int	console_open_port(const char *path, uint32_t baud);

/* Writes the bytes.  False when they did not go within the time. */
bool	console_write(int fd, const uint8_t *bytes, size_t count, int within_ms);

/*
 * The bytes read within wait_ms, 0 for none, or -1 once the console is gone.
 */
int	console_read(int fd, uint8_t *bytes, size_t room, int wait_ms);

#endif /* !SMLM_CONSOLE_H */
