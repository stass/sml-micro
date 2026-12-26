/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Streams whose driver is the generated fake: a function of a device writes the
 * script's next step from what the hardware played by the test has done, and
 * the fake answers and lends by it.  One reader and one writer, each under test by
 * the cases of every stream's driver.
 */

#ifndef SMLM_FAKE_STREAM_H
#define SMLM_FAKE_STREAM_H

#include <stdint.h>

#include "stream_cases.h"

/* The entries of a board's table, reader and writer, each its own unit. */
enum { FAKE_READER, FAKE_WRITER, FAKE_STREAMS };

extern const smlm_device_t fake_devices[FAKE_STREAMS];

/*
 * The hardware of a stream.  A reader's source loses what finds no room; or it
 * waits, and what waited comes when the driver has settled, or inside a close.  A
 * writer's hardware frees the room of each byte that goes out; or it takes some
 * bytes ahead, out of the room; or it frees the room of a transfer at its end.
 */
enum {
	FAKE_LOSES = 0,
	FAKE_WAITS = 1,
	FAKE_WAITS_FOR_CLOSE = 2,
	FAKE_BY_BYTES = 0,
	FAKE_AHEAD = 1,
	FAKE_BY_TRANSFERS = 2,
	FAKE_MANNERS = 3
};

/* The stream of a device from its next renewal on, with room bytes of room. */
smlm_stream_t	fake_stream(uint32_t which, uint32_t room, uint32_t manner);

/* The openings, closes and discards that no script foresaw. */
uint32_t	fake_strays(void);

#endif /* !SMLM_FAKE_STREAM_H */
