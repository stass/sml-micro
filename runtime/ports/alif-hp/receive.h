/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The receive of the runner's line, the one line a boot takes, as a pure
 * decision.  The console polls the receiver and hands each poll to
 * smlm_alif_hp_receive_step, which keeps the bytes in the receive's own
 * buffer and says when the receive is over and what it took.  Pure, so the
 * host drives it with every arrival the serial peer could arrange, and the
 * firmware does nothing with a received byte but pass it here.
 *
 * The bytes are untrusted.  The receive takes exactly the runner's line
 * length and no more, so a buffer can never be overrun, and the run format's
 * reader judges the line's form and CRC-32.  It is bounded in time as in
 * length: from the poll that saw its first byte, the line has bound ticks of
 * the counter to complete.  Before the first byte there is no bound; the
 * runner's deadline ends a wait for a line that never starts.  A receive
 * that the bound ends, or in which the receiver reports an overrun, a parity
 * or framing error or a break, is refused for its form, whatever its bytes.
 */

#ifndef SMLM_ALIF_HP_RECEIVE_H
#define	SMLM_ALIF_HP_RECEIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "run_line.h"

/*
 * A receive: the bytes taken so far, when the first came, and whether a
 * step has said it is over, after which it takes nothing more.
 */
typedef struct smlm_alif_hp_receive {
	uint8_t		line[SMLM_RUN_RUNNER_LINE_BYTES];
	size_t		count;
	uint32_t	first;	/* the counter at the poll of the first byte */
	bool		spent;
} smlm_alif_hp_receive_t;

/*
 * One poll of the receiver: the counter, read before the receiver's status;
 * whether a byte was waiting, and the byte; and whether the status reported
 * an overrun, a parity or framing error or a break.
 */
typedef struct smlm_alif_hp_poll {
	uint32_t	now;
	bool		ready;
	uint8_t		byte;
	bool		fault;
} smlm_alif_hp_poll_t;

/*
 * What a poll decided: over is false while the line is still to come; else
 * taken is the decision on the line, as the run format's reader gives it
 * for a whole line received in time, and a refusal for its form otherwise.
 */
typedef struct smlm_alif_hp_received {
	bool			over;
	smlm_run_taken_t	taken;
} smlm_alif_hp_received_t;

/* A receive with nothing taken. */
smlm_alif_hp_receive_t	smlm_alif_hp_receive_begin(void);

/*
 * Takes one poll into *receive, given a bound in counter ticks; the counter
 * is 32 bits and wraps, and the bound is less than half its range.  Once a
 * step has said over, every later step refuses for its form and takes
 * nothing, so a boot that keeps polling still takes one line at most.
 */
smlm_alif_hp_received_t	smlm_alif_hp_receive_step(
			    smlm_alif_hp_receive_t *receive,
			    smlm_alif_hp_poll_t poll, uint32_t bound);

#endif /* !SMLM_ALIF_HP_RECEIVE_H */
