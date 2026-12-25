/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The devices of the runners: one for each need of the image, bound to it, so
 * an app runs with as many as it asks for.  Their driver keeps little and has no
 * clock: a strip's frame is on the wire until a call is refused for it, a button is
 * pressed or let go behind each of its first five reads, and an operation without a
 * result or an argument asks a probe for its signal.  It prints
 * each call,
 *
 *	S G called DEVICE OPERATION ARGUMENTS = ANSWERS
 *
 * for the device in that place among those of the process in slot S, of
 * generation G, with a number for each argument and for each part of the
 * answer, a number of a signed type with its sign.  Its kinds are a release's and
 * the kind that the differential test of apps declares.
 */

#ifndef SMLM_RUNNER_DEVICES_H
#define SMLM_RUNNER_DEVICES_H

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "smlmicro.h"

enum { RUNNER_DEVICES = 64 };

typedef struct {
	uint32_t	slot;		/* of the holder */
	uint32_t	place;		/* among the holder's devices */
	uint32_t	serial;		/* the conversions or reads so far */
	bool		out;		/* a strip's frame is on the wire */
	smlm_ready_t	*ready;
} runner_device_state_t;

typedef struct {
	smlm_device_t		devices[RUNNER_DEVICES];
	smlm_board_t		board;
	char			names[RUNNER_DEVICES][12];
	runner_device_state_t	states[RUNNER_DEVICES];
	smlm_ready_t		ready[RUNNER_DEVICES];
	smlm_binding_t		bindings[RUNNER_DEVICES];
	char			fields[RUNNER_DEVICES][64];
	smlm_policy_t		policy;
} runner_devices_t;

/*
 * Fills d with a device for each need of the image, and cfg's tables, which it
 * keeps.  False where the image has a need of no kind here, too many or one of
 * a long name.
 */
bool	runner_devices_of(const smlm_sections_t *sections, runner_devices_t *d,
	    smlm_config_t *cfg);

#endif /* !SMLM_RUNNER_DEVICES_H */
