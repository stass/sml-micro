/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The tests every M-profile port runs over its own clock, doorbell, idle
 * and posting: the host loop's (test_loop.c) and posting's (test_post.c),
 * each a firmware of the port over an engine with nothing loaded; and the
 * compiled programs' (test_app.c), loaded and run by the engine, and the
 * blinking pin's (test_blink.c), on a port with a driver of one.  The port
 * gives what is declared first, and a firmware that calls run after its
 * start and ends with its result.
 */

#ifndef SMLM_PORT_TEST_H
#define	SMLM_PORT_TEST_H

#include <stdbool.h>
#include <stdint.h>

#include "smlmicro.h"

/* ---- what the port gives ---- */

/* The clock's ticks in a millisecond, rounded up. */
extern const uint32_t	smlm_port_test_ms;

/*
 * Whether the clock is the board's own.  An emulator's is its host's, which
 * can hold the core up for any time.
 */
extern const bool	smlm_port_test_board_clock;

/*
 * Whether an idle entered with interrupts masked returns with them masked
 * and no handler run.  Otherwise it runs handlers as they come and returns
 * with interrupts unmasked.
 */
extern const bool	smlm_port_test_idle_keeps_mask;

/* The port's functions of the same names. */
uint64_t	smlm_port_test_now(void);
void		smlm_port_test_doorbell_ring(void);
void		smlm_port_test_doorbell_clear(void);
void		smlm_port_test_idle_until(uint64_t wake);
bool		smlm_port_test_post(uint32_t queue, const smlm_event_t *event);
void		smlm_port_test_quiesce(void);

/* An engine of this configuration, in arenas of the port's choice. */
smlm_err	smlm_port_test_init(smlm_engine_t **out,
		    const smlm_config_t *config);

/*
 * A device: device_at makes it interrupt once at a time, at once for a time
 * that has passed; device_fired, called by its handler, lowers its line and
 * tells whether it had interrupted; device_off turns it and its line off.
 */
void		smlm_port_test_device_at(uint64_t at);
bool		smlm_port_test_device_fired(void);
void		smlm_port_test_device_off(void);

/*
 * source_on turns on the source of a number, from zero, one for each way
 * the port can find a source on; false past the last.  None interrupts
 * while a test lasts.  sources_off turns them all off.  quiet tells whether
 * the machine is as the port's quiesce leaves it.
 */
bool		smlm_port_test_source_on(uint32_t number);
void		smlm_port_test_sources_off(void);
bool		smlm_port_test_quiet(void);

/*
 * A pass of a test's loop that works for long and writes nothing meanwhile,
 * called before each piece of the work: a port whose watchdog runs feeds it
 * here.  An engine that does not return makes no pass.
 */
void		smlm_port_test_pass(void);

/*
 * For the test of ticks alone (test_tick.c): the microseconds since the clock
 * reached a tick, to the microsecond, and a count that goes on at one rate
 * while the core is awake, wrapping at 32 bits, and stands while it sleeps.
 */
uint64_t	smlm_port_test_us_since(uint64_t tick);
void		smlm_port_test_awake_start(void);
uint32_t	smlm_port_test_awake(void);

/*
 * The pins of the tests of the board's table alone (test_blink.c, test_pins.c),
 * which their firmware has beside the rest: the printed name of the pin that
 * blinks; the level of a pin itself, not what was written for it, meaningful
 * while the pin is driven, and whether it is.  spoil writes a level for the pin
 * and then leaves it as none of the driver's functions does: an input, its
 * control another part's.
 */
extern const char smlm_port_test_pin_name[];
bool		smlm_port_test_pin_high(uint32_t pin);
bool		smlm_port_test_pin_driven(uint32_t pin);
void		smlm_port_test_pin_spoil(uint32_t pin, bool high);

/*
 * Whether the board pulls the pin against the port's reading of it, so that
 * pin_high says nothing of what drives it: a port that reads a pin only while it
 * does not drive it has such pins, and names them.
 */
bool		smlm_port_test_pin_unreadable(uint32_t pin);

/* Writes a line of the test's own text. */
void		smlm_port_test_say(const char *line);

/* ---- what the tests give ---- */

/* Runs the firmware's cases, interrupts unmasked; false when one failed. */
bool		smlm_port_test_run(void);

/* The device's handler, for the port's vector table. */
void		smlm_port_test_device_irq(void);

/* Writes "NAME: WHAT HHHHHHHH" for a check that failed; returns false. */
bool		smlm_port_test_fail(const char *name, const char *what,
		    uint32_t value);

/* Writes "NAME: WHAT HHHHHHHH", a figure the test found. */
void		smlm_port_test_value(const char *name, const char *what,
		    uint32_t value);

/* Writes "NAME ok" when ok; returns ok. */
bool		smlm_port_test_report(const char *name, bool ok);

/* An engine of this configuration, or null and a failure's line. */
smlm_engine_t	*smlm_port_test_engine(const smlm_config_t *config);

#endif /* SMLM_PORT_TEST_H */
