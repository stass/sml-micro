/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP core port's own interface, for the port's sources and its
 * firmware.  No name of CMSIS appears here; only the port's C files
 * include it, through alif_hp.h.
 */

#ifndef SMLM_ALIF_HP_PORT_H
#define SMLM_ALIF_HP_PORT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "receive.h"
#include "run_line.h"

/*
 * The firmware's entry, which startup calls once the core is set up
 * (startup.c) and which never returns.  Each firmware defines it.
 */
[[noreturn]] void	smlm_alif_hp_firmware(void);

/*
 * The counter: one channel of the universal timer, counting upward over
 * its 32 bits at the system bus clock, which on this board runs at the
 * core's rate.  counter_start makes the channel count from zero with every
 * event masked, whatever an earlier life left; the console's bounds read it.
 */
#define	SMLM_ALIF_HP_TICK_HZ	400000000u

void		smlm_alif_hp_counter_start(void);
uint32_t	smlm_alif_hp_counter(void);

/* Ticks a byte takes on the line, ten bits at 115200 baud, rounded up. */
#define	SMLM_ALIF_HP_BYTE_TICKS	\
	((10u * SMLM_ALIF_HP_TICK_HZ + 115199u) / 115200u)

/* The bound of the receive: the line's time and as much again. */
#define	SMLM_ALIF_HP_RECEIVE_TICKS	\
	(2u * SMLM_RUN_RUNNER_LINE_BYTES * SMLM_ALIF_HP_BYTE_TICKS)

/*
 * The console: UART4, 115200 baud, eight data bits, no parity, polled.
 * console_init programs it from any state, with the counter running, and
 * drops every byte the receiver holds and any error it has reported.
 * console_write puts bytes into the transmit FIFO, waiting for room no
 * longer than the FIFO's line time and as much again; false when a wait
 * ended for want of room, with the rest of the bytes unsent.
 * console_poll reads the counter and then the receiver once, as the receive
 * (receive.h) takes a poll.
 */

void			smlm_alif_hp_console_init(void);
bool			smlm_alif_hp_console_write(const char *bytes,
			    size_t length);
smlm_alif_hp_poll_t	smlm_alif_hp_console_poll(void);

/*
 * The run's frame of a test firmware.  run_begin reads and clears the
 * reset status word, writes the ready line with the load token, takes the
 * runner's one line and returns only on a start line, with the result
 * block open; any other line is refused and the boot waits.  run_out writes
 * the test's own text into the block; run_end closes it with the result
 * and waits.  A console write that fails ends the boot in the wait, since
 * nothing more can reach the runner; so does a text the run format cannot
 * carry (empty, too long, or with a character it refuses), and the runner
 * then sees a block that never closes.
 */
typedef struct smlm_alif_hp_run {
	uint64_t	execution;
	smlm_run_crc_t	block;	/* of the block's bytes so far */
} smlm_alif_hp_run_t;

smlm_alif_hp_run_t	smlm_alif_hp_run_begin(uint32_t build);
void			smlm_alif_hp_run_out(smlm_alif_hp_run_t *run,
			    const char *text);
[[noreturn]] void	smlm_alif_hp_run_end(smlm_alif_hp_run_t *run,
			    smlm_run_result_t result, uint32_t status);

/*
 * The load token's field: 64 bits in the image's initial data, holding the
 * run format's placeholder as built.  A runner that loads tokens writes its
 * token into the copy of the image it loads, at this symbol's place in the
 * load image; startup's copy brings it to DTCM, and the ready line reads it.
 */
extern uint64_t	smlm_alif_hp_load_token;

#endif /* SMLM_ALIF_HP_PORT_H */
