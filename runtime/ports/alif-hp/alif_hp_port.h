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
#include "smlmicro.h"
#include "timer.h"

/*
 * The firmware's entry, which startup calls once the core is set up
 * (startup.c), with interrupts masked, every interrupt line disabled, and
 * the timer and the console stopped.  It never returns.  Each firmware
 * defines it, and starts the clock before it waits on anything.
 */
[[noreturn]] void	smlm_alif_hp_firmware(void);

/*
 * The system bus clock, which the universal timer counts; on this board it
 * runs at the core's rate.  The engine's tick is that count's.
 */
#define	SMLM_ALIF_HP_BUS_HZ	400000000u
#ifndef SMLM_ALIF_HP_TICK_HZ
#define	SMLM_ALIF_HP_TICK_HZ	SMLM_ALIF_HP_BUS_HZ
#endif

/*
 * The counter, one channel of the timer, over its 32 bits.  channel_start
 * makes it count up from count, whatever an earlier life left, with its
 * compare's event the one that is not masked; channel_stop stops it with
 * every event masked and clear.  Only the clock and startup call the two;
 * the timer's operations on the channel are declared with the timer.
 * counter_advances tells whether it counts at all, in a few reads.
 */
void		smlm_alif_hp_channel_start(uint32_t count);
void		smlm_alif_hp_channel_stop(void);
bool		smlm_alif_hp_counter_advances(void);

/*
 * The engine's clock, in ticks, extended from the counter.  clock_start
 * starts it at a time, with no deadline, and enables the compare's
 * interrupt; the time is right as long as that interrupt is then never held
 * off for half a period of the counter, 5.4 s.  now and alarm are the
 * engine's port functions, on the engine thread; an alarm at SMLM_NEVER
 * disarms.  timer_irq is the compare's handler, for the vector table.
 */
void		smlm_alif_hp_clock_start(uint64_t time);
uint64_t	smlm_alif_hp_now(void);
void		smlm_alif_hp_alarm(uint64_t at);
void		smlm_alif_hp_timer_irq(void);

/*
 * An engine on this port, whose runs the alarm stops.  The port holds one,
 * because it has one alarm: a second is refused with SMLM_ERR_PORT, and so
 * is any engine while an interrupt source other than the clock is on.
 * init_scripted is the same on the port given, whose time is not the clock's.
 * post gives a record to a queue of the engine from any handler or the
 * engine thread; false when the queue is full or the port holds no engine.
 * quiesce is the port's share of making the arenas quiet, on the engine
 * thread outside a run: every interrupt source but the clock off, with
 * nothing pending, then the engine forgotten.  The clock keeps its time, and
 * its handler then serves no engine.  Transfers and sources the port does
 * not know are the firmware's to quiet first.
 */
smlm_err	smlm_alif_hp_init(smlm_engine_t **out,
		    const smlm_arena_t arenas[], size_t count,
		    const smlm_config_t *cfg);
smlm_err	smlm_alif_hp_init_scripted(smlm_engine_t **out,
		    const smlm_arena_t arenas[], size_t count,
		    const smlm_config_t *cfg, const smlm_port_t *port);
bool		smlm_alif_hp_post(uint32_t queue, const smlm_event_t *event);
void		smlm_alif_hp_quiesce(void);

/*
 * SysTick stopped, every interrupt line disabled with nothing pending, and
 * PendSV and SysTick's pending states cleared.  For startup, which calls it
 * before DTCM is loaded, so it reads nothing there, and quiesce.
 */
void		smlm_alif_hp_interrupts_off(void);

/*
 * The handler of a level that an input pin was asked for, on the pin's own line,
 * whose priority is the lowest, so that the timer's handler comes first.
 */
void		smlm_alif_hp_input_irq(void);
#define	SMLM_ALIF_HP_LOWEST_PRIORITY	255u

/*
 * The host loop's doorbell and idle.  Whoever gives the loop work makes the
 * work visible and rings; the loop clears the doorbell before each run.
 * idle_until sleeps until the doorbell rings or the clock reaches wake; it
 * is called outside a run on the engine thread, with interrupts unmasked,
 * and handlers run while it waits.
 */
void		smlm_alif_hp_doorbell_ring(void);
void		smlm_alif_hp_doorbell_clear(void);
void		smlm_alif_hp_idle_until(uint64_t wake);

/* Ticks a byte takes on the line, ten bits at 115200 baud, rounded up. */
#define	SMLM_ALIF_HP_BYTE_TICKS	\
	((10u * SMLM_ALIF_HP_BUS_HZ + 115199u) / 115200u)

/* The bound of the receive: the line's time and as much again. */
#define	SMLM_ALIF_HP_RECEIVE_TICKS	\
	(2u * SMLM_RUN_RUNNER_LINE_BYTES * SMLM_ALIF_HP_BYTE_TICKS)

/*
 * The console: UART4, 115200 baud, eight data bits, no parity, polled.
 * console_init programs it from any state and drops every byte the receiver
 * holds and any error it has reported.  console_stop resets the UART, which
 * ends any transfer and disables its interrupts.
 * console_write puts bytes into the transmit FIFO, waiting for room no
 * longer than the FIFO's line time and as much again; false when a wait
 * ended for want of room, with the rest of the bytes unsent.
 * console_poll reads the counter and then the receiver once, as the receive
 * (receive.h) takes a poll.
 */

void			smlm_alif_hp_console_init(void);
void			smlm_alif_hp_console_stop(void);
bool			smlm_alif_hp_console_write(const char *bytes,
			    size_t length);
smlm_alif_hp_poll_t	smlm_alif_hp_console_poll(void);

/*
 * The run's frame of a test firmware, whose clock has been started.
 * run_begin reads and clears the reset status word and, unless the counter
 * stands still, which it says in a line instead, writes the ready line with
 * the load token, takes the runner's one line and returns only on a start line,
 * with the result block open; any other line is refused and the boot waits.
 * The run outlives its block, since a fault inside it ends it.
 * run_none, startup's first step, states that no run has begun; it reads
 * nothing.  run_resume programs the console and takes up a run whose block an
 * earlier life of the same boot left open.
 * run_out writes the test's own text into the block, and run_trace a trace
 * record; false, with nothing written, when a line cannot carry the record.
 * run_end closes it with
 * the result and waits.  A console write that fails ends the boot in the
 * wait, since nothing more can reach the runner; so does a text the run
 * format cannot carry (empty, too long, or with a character it refuses),
 * and the runner then sees a block that never closes.
 */
typedef struct smlm_alif_hp_run {
	uint64_t	execution;
	smlm_run_crc_t	block;	/* of the block's bytes so far */
} smlm_alif_hp_run_t;

void			smlm_alif_hp_run_begin(smlm_alif_hp_run_t *run,
			    uint32_t build);
void			smlm_alif_hp_run_none(void);
void			smlm_alif_hp_run_resume(smlm_alif_hp_run_t *run);
void			smlm_alif_hp_run_out(smlm_alif_hp_run_t *run,
			    const char *text);
bool			smlm_alif_hp_run_trace(smlm_alif_hp_run_t *run,
			    const uint8_t *record, size_t count);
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
