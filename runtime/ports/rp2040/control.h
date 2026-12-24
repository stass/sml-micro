/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The bound on what the USB host may ask on the control endpoint, as a pure
 * decision.  TinyUSB copies the data of a control transfer to whatever the
 * request's handler named, by the length of the packet received, and
 * answers most requests without looking at their direction: a request it
 * means to answer, sent as one with data from the host, would have the host
 * write over the answer's buffer and past it.  So one request alone may
 * carry data from the host, the console's line coding, with its own length.
 */

#ifndef SMLM_RP2040_CONTROL_H
#define SMLM_RP2040_CONTROL_H

#include <stdint.h>

enum {
	/* A setup packet: request type, request, value, index, length. */
	SMLM_RP2040_SETUP_BYTES = 8,
	/* The request type's direction bit: data to the host. */
	SMLM_RP2040_SETUP_TO_HOST = 0x80,
	/* The line coding, a class request to an interface. */
	SMLM_RP2040_LINE_CODING_TYPE = 0x21,
	SMLM_RP2040_LINE_CODING_REQUEST = 0x20,
	SMLM_RP2040_LINE_CODING_BYTES = 7,
};

/* Whether TinyUSB may act on the request of a setup packet. */
static inline bool
smlm_rp2040_setup_admitted(const uint8_t setup[static SMLM_RP2040_SETUP_BYTES])
{
	const uint32_t length = setup[6] | (uint32_t)setup[7] << 8;
#ifdef SMLM_RP2040_SEED_DIRECTION_IGNORED
	/* The seed: bounds the request that is meant to carry data alone. */
	const bool from_host = setup[1] == SMLM_RP2040_LINE_CODING_REQUEST;
#else
	const bool from_host = (setup[0] & SMLM_RP2040_SETUP_TO_HOST) == 0;
#endif

	if (from_host && length != 0)
		return (setup[0] == SMLM_RP2040_LINE_CODING_TYPE &&
		    setup[1] == SMLM_RP2040_LINE_CODING_REQUEST &&
		    length == SMLM_RP2040_LINE_CODING_BYTES);
	return (true);
}

#endif /* SMLM_RP2040_CONTROL_H */
