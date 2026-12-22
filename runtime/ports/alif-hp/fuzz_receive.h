/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the receive of the runner's line (receive.h): any
 * bytes, read as a counter's start and then a run of polls, three bytes
 * each: what the poll saw (a byte waiting, a receiver fault), how far the
 * counter moved since the last poll, and the byte.  The counter starts
 * anywhere, so runs cross its wrap.  The target steps the receive with each
 * poll and checks every step against its own reading of the polls, which
 * keeps time in 64 bits and the bytes in a buffer of its own: a receive is
 * over exactly when a fault, the bound since the first byte's poll, or the
 * line's last byte comes first, and then refuses for its form or gives the
 * run format reader's decision on those bytes; a spent receive takes
 * nothing more.  A broken promise aborts, which a fuzzing engine reports
 * as a crash.  Polls past the point where the receive is over, or that
 * would let a whole period of the counter pass since the first byte, are
 * not read.
 */

#ifndef SMLM_ALIF_HP_FUZZ_RECEIVE_H
#define	SMLM_ALIF_HP_FUZZ_RECEIVE_H

#include <stddef.h>
#include <stdint.h>

/* The bound the target steps the receive with, in counter ticks. */
#define	SMLM_ALIF_HP_FUZZ_BOUND	1000u

/* Bits of a poll's first byte. */
#define	SMLM_ALIF_HP_FUZZ_READY	0x01u	/* a byte was waiting */
#define	SMLM_ALIF_HP_FUZZ_FAULT	0x02u	/* the receiver reported a fault */
#define	SMLM_ALIF_HP_FUZZ_LONG	0x04u	/* the counter moved 2^16 times as far */

/* Reads data; aborts if the receive breaks a promise. */
void	smlm_alif_hp_fuzz_receive(const uint8_t *data, size_t size);

#endif /* !SMLM_ALIF_HP_FUZZ_RECEIVE_H */
