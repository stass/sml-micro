/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of what smlm hears from a board on a serial port: a whole
 * command over a computer with one port, which gives the bytes of the input.
 * Whatever they are, the command ends in bounded time, writes nothing before the
 * port has said a line of SMLMicro's that names the board, claims a result only
 * after the line of a result with its number, and says printable words alone.
 */

#ifndef SMLM_FUZZ_SERIAL_BOARD_H
#define SMLM_FUZZ_SERIAL_BOARD_H

#include <stddef.h>
#include <stdint.h>

/*
 * The first byte of an input has these.  Of the bytes after it, which are the
 * port's, each zero is a silence until the time that smlm waits for.
 */
enum {
	SMLM_FUZZ_SERIAL_BOARD_STOP = 1,	/* smlm stop, not smlm run */
	SMLM_FUZZ_SERIAL_BOARD_STAY = 2,	/* smlm run of a project */
	SMLM_FUZZ_SERIAL_BOARD_REPAIR = 4,	/* each line's check */
	SMLM_FUZZ_SERIAL_BOARD_LOST = 8,	/* the port goes with the input */
};

/* The number that the command draws. */
#define	SMLM_FUZZ_SERIAL_BOARD_NUMBER	0x00000007

/* The image that it loads: so many bytes that are zero. */
#define	SMLM_FUZZ_SERIAL_BOARD_IMAGE	400

/* Runs the command over the input; aborts if a promise is broken. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif /* !SMLM_FUZZ_SERIAL_BOARD_H */
