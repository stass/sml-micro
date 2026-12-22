/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * frame-decoder: a decoder of serial frames, fed one byte at a time.
 *
 * Usage: frame-decoder [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 40603, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration builds a line of 13 frames, decodes it 10 times and takes a
 * checksum of the events and of the frames.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 40603 };

/*
 * The framing of RFC 1662: a frame ends in its 16-bit check sequence, low
 * byte first, and stands between flag bytes; a flag or an escape inside it
 * is sent as an escape and the byte with bit 5 changed.
 */
enum { FLAG = 0x7E, ESCAPE = 0x7D };

static uint16_t crc_table[256];

static void
make_crc_table(void)
{
	for (unsigned int i = 0; i < 256; i++) {
		unsigned int crc = i;

		for (int n = 0; n < 8; n++)
			crc = (crc & 1) != 0 ? crc >> 1 ^ 0x8408 : crc >> 1;
		crc_table[i] = (uint16_t)crc;
	}
}

static uint16_t
crc_byte(uint16_t crc, uint8_t byte)
{
	return (uint16_t)(crc >> 8 ^ crc_table[(crc ^ byte) & 0xFF]);
}

/*
 * The check sequence before its first byte, and after the last byte of a
 * frame with its own check sequence.
 */
enum { CRC_START = 0xFFFF, CRC_GOOD = 0xF0B8 };

typedef enum {
	HUNTING,	/* no flag seen since the last error */
	INSIDE,
	ESCAPED		/* the byte before was an escape */
} decoder_state_t;

typedef enum { QUIET, FRAME, BAD_CHECK, TOO_LONG, ABORTED } event_t;

enum { FRAME_LIMIT = 90 };

/*
 * A decoder: where it stands, and the bytes and check sequence of the frame
 * it is in. After FRAME, frame is the length of the frame in bytes, until
 * the next byte.
 */
typedef struct decoder {
	decoder_state_t state;
	uint16_t crc;
	int length, frame;
	uint8_t bytes[FRAME_LIMIT];
} decoder_t;

static void
restart(decoder_t *d, decoder_state_t next)
{
	d->state = next;
	d->crc = CRC_START;
	d->length = 0;
}

static event_t
store(decoder_t *d, uint8_t byte)
{
	if (d->length == FRAME_LIMIT) {
		restart(d, HUNTING);
		return TOO_LONG;
	}
	d->bytes[d->length++] = byte;
	d->crc = crc_byte(d->crc, byte);
	d->state = INSIDE;
	return QUIET;
}

/* Ends what the decoder is in at a flag. */
static event_t
end_frame(decoder_t *d)
{
	if (d->state == HUNTING)
		return QUIET;
	if (d->state == ESCAPED)
		return ABORTED;
	if (d->length == 0)
		return QUIET;
	if (d->length <= 2 || d->crc != CRC_GOOD)
		return BAD_CHECK;
	d->frame = d->length - 2;
	return FRAME;
}

/* Takes one byte of the line. */
static event_t
feed(decoder_t *d, uint8_t byte)
{
	if (byte == FLAG) {
		event_t event = end_frame(d);

		restart(d, INSIDE);
		return event;
	}
	switch (d->state) {
	case HUNTING:
		return QUIET;
	case ESCAPED:
		return store(d, byte ^ 0x20);
	case INSIDE:
		if (byte != ESCAPE)
			return store(d, byte);
		d->state = ESCAPED;
		return QUIET;
	}
	abort();
}

enum { LINE_BYTES = 1000 };

typedef struct line {
	int length;
	uint8_t bytes[LINE_BYTES];
} line_t;

static void
put(line_t *line, uint8_t byte)
{
	if (line->length == LINE_BYTES)
		abort();
	line->bytes[line->length++] = byte;
}

static void
put_escaped(line_t *line, uint8_t byte)
{
	if (byte == FLAG || byte == ESCAPE) {
		put(line, ESCAPE);
		byte ^= 0x20;
	}
	put(line, byte);
}

static void
put_frame(line_t *line, int seed, int length)
{
	uint16_t crc = CRC_START;

	put(line, FLAG);
	for (int i = 0; i < length; i++) {
		uint8_t byte = (uint8_t)(seed * 37 + i * 11);

		put_escaped(line, byte);
		crc = crc_byte(crc, byte);
	}
	crc = (uint16_t)~crc;
	put_escaped(line, (uint8_t)crc);
	put_escaped(line, (uint8_t)(crc >> 8));
	put(line, FLAG);
}

/*
 * A line with frames of several lengths; one is damaged and one is longer
 * than the decoder takes. Before the last stands the start of a frame
 * broken off by an abort.
 */
static void
make_line(line_t *line)
{
	int damaged;

	for (int seed = 0; seed < 10; seed++)
		put_frame(line, seed, 16 + seed * 7);
	damaged = line->length + 5;
	put_frame(line, 10, 40);
	line->bytes[damaged] ^= 1;
	put_frame(line, 11, 100);
	put(line, 1);
	put(line, ESCAPE);
	put(line, FLAG);
	put_frame(line, 12, 64);
}

static int
mix(int sum, int x)
{
	return (sum * 31 + x) % 65521;
}

/*
 * Builds the line and decodes it 10 times; the answer is a checksum of the
 * events and of the frames' bytes.
 */
static int
benchmark(void)
{
	line_t line = { 0 };
	decoder_t decoder;
	int sum = 0;

	if (crc_table[1] == 0)
		make_crc_table();
	make_line(&line);
	restart(&decoder, HUNTING);
	for (int n = 0; n < 10; n++) {
		for (int i = 0; i < line.length; i++) {
			event_t event = feed(&decoder, line.bytes[i]);

			if (event == QUIET)
				continue;
			sum = mix(sum, (int)event);
			if (event != FRAME)
				continue;
			for (int j = 0; j < decoder.frame; j++)
				sum = mix(sum, decoder.bytes[j]);
		}
	}
	return sum;
}

/*
 * The iteration count: the one argument, a decimal from 1 to INT_MAX, or
 * 1 without one; 0 for anything else, which main refuses.
 */
static int
count_argument(int argc, char *argv[])
{
	char *end;
	long n;

	if (argc == 1)
		return 1;
	if (argc != 2)
		return 0;
	errno = 0;
	n = strtol(argv[1], &end, 10);
	if (errno != 0 || end == argv[1] || *end != '\0' || n < 1 ||
	    n > INT_MAX)
		return 0;
	return (int)n;
}

int
main(int argc, char *argv[])
{
	int iterations = count_argument(argc, argv);
	int result = CHECK;

	if (iterations == 0) {
		fprintf(stderr, "usage: frame-decoder [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
