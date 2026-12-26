/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What every driver of a Stream.reader and of a Stream.writer does, as cases that
 * a test runs over a driver whose hardware it plays.  They reach the driver as the
 * engine does, through the functions of its device, and look at its ready flag.
 * They are freestanding: a board runs them over its driver as a host does.
 */

#ifndef SMLM_STREAM_CASES_H
#define SMLM_STREAM_CASES_H

#include <stdbool.h>
#include <stdint.h>

#include "smlmicro.h"

/*
 * The room of a stream under test, in bytes: enough for the frames of a case, and
 * more than a writer's hardware holds of what it was handed.
 */
enum { STREAM_ROOM_LEAST = 8, STREAM_ROOM_MOST = 256 };

typedef struct smlm_stream smlm_stream_t;

/* The ways in which the hardware of a stream can stop, as bits. */
enum { STREAM_CLOSES = 1, STREAM_FAILS = 2 };

/*
 * A stream under test.  What the hardware does is done, and published to the
 * driver's functions, when the function that plays it returns, and the hardware
 * does nothing else by itself.  room is what a reader answers for its room; of a
 * writer it is the least room that it has with nothing left to go out.
 */
struct smlm_stream {
	const smlm_device_t	*device;
	void			*hardware;
	uint32_t		 room;
	uint32_t		 stops;		/* STREAM_ bits */
	/* A reader's source waits where there is no room, and loses nothing. */
	bool			 waits;
	/* As after the device's configuration with this end policy, and quiet. */
	void		(*renew)(void *hardware, uint32_t end);
	/*
	 * What a reset or a close left to be done is done and published: the
	 * abort of a transfer, bytes that waited for room.
	 */
	void		(*settle)(void *hardware);
	/*
	 * The stream ends or fails, and a writer's accepted bytes with it: how is
	 * the number of the case.  After a reset the hardware works again.
	 */
	void		(*stop)(void *hardware, uint32_t how);
	/* Bytes arrive, or wait at their source; null for a writer. */
	void		(*arrive)(void *hardware, const uint8_t *bytes,
			    uint32_t count);
	/*
	 * Up to most of the accepted bytes go out, into bytes: answers how many;
	 * null for a reader.
	 */
	uint32_t	(*send)(void *hardware, uint8_t *bytes, uint32_t most);
};

/*
 * A case answers 0, or the line of the check that the driver failed.  seed is
 * the one of a random run, for the cases that have one.
 */
typedef struct {
	const char	*name;
	uint32_t	(*run)(const smlm_stream_t *stream, uint32_t seed);
} smlm_stream_case_t;

enum { SMLM_READER_CASES = 12, SMLM_WRITER_CASES = 8 };

extern const smlm_stream_case_t smlm_reader_cases[SMLM_READER_CASES];
extern const smlm_stream_case_t smlm_writer_cases[SMLM_WRITER_CASES];

#endif /* !SMLM_STREAM_CASES_H */
