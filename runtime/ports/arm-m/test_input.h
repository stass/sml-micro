/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the test of a board's input pins (test_input.c) asks of its port, beside
 * port_test.h: a stand-in for whatever could be wired to a pin, since nothing is.
 */

#ifndef SMLM_TEST_INPUT_H
#define	SMLM_TEST_INPUT_H

#include <stdbool.h>
#include <stdint.h>

/* The pins that the program's project file names: its button's and its LED's. */
extern const uint32_t	smlm_test_input_button;
extern const uint32_t	smlm_test_input_led;

/*
 * Has the pad hold an input pin of the port at a level, by whatever of its own the
 * pad has, without a change to what the driver asked for, and returns once the
 * input has that level.
 */
void		smlm_test_input_put(uint32_t pin, bool high);

/* Whether a part of the board holds the pin, so that the pad has not both levels. */
bool		smlm_test_input_held(uint32_t pin);

/* Whether a level of the pin is asked for, which a report takes back. */
bool		smlm_test_input_asked(uint32_t pin);

/* A count of the core's cycles, which may start anywhere, and its start. */
void		smlm_test_input_cycles_start(void);
uint32_t	smlm_test_input_cycles(void);

#endif /* !SMLM_TEST_INPUT_H */
