/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What smlm hears from a board on a serial port, fuzzed (fuzz_serial_board.h). */

#define	_XOPEN_SOURCE	700

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "board.h"
#include "fuzz_serial_board.h"
#include "line_checks.h"

#define REQUIRE(cond) do {						\
	if (!(cond)) {							\
		fprintf(stderr, "fuzz_serial_board: not so: %s\n",	\
		    #cond);						\
		abort();						\
	}								\
} while (0)

/* The longest that a command may take, in milliseconds. */
#define	LONGEST_MS	900000

/*
 * The computer: size bytes at bytes, of which the first given were taken, and
 * what the port gave of them, without the silences, in said.
 */
typedef struct port_input {
	const uint8_t	*bytes;
	size_t		 size;
	size_t		 given;
	uint8_t		*said;
	size_t		 said_count;
	bool		 lost_after;
	bool		 is_lost;
	int64_t		 now;
	bool		 wrote;
} port_input_t;

static const serial_bridge_t	bridge = { .capacity = 4096 };

/* Whether a line that begins so has been given whole, behind a newline. */
static bool
was_given(const port_input_t *in, const char *begins)
{
	const size_t length = strlen(begins);
	const uint8_t *at = in->said;
	const uint8_t *const end = in->said + in->said_count;

	while ((at = memchr(at, '\n', (size_t)(end - at))) != NULL) {
		at++;
		if ((size_t)(end - at) > length &&
		    memcmp(at, begins, length) == 0 &&
		    memchr(at, '\n', (size_t)(end - at)) != NULL)
			return (true);
	}
	return (false);
}

static bool
list_devices(void *context, usb_devices_t *out)
{
	(void)context;
	out->count = 0;
	return (true);
}

static bool
list_ports(void *context, serial_ports_t *out)
{
	const port_input_t *const in = context;

	out->count = in->is_lost ? 0 : 1;
	out->items[0] = (serial_port_t){ .attachment = 1, .bridge = &bridge,
	    .path_untrusted = "/dev/port" };
	return (true);
}

static int
open_port(void *context, const serial_port_t *port, board_port_t *out)
{
	(void)context;
	(void)port;
	*out = (board_port_t){ .error = 0 };
	return (3);
}

static int
read_port(void *context, int port, uint8_t *bytes, size_t room, int wait_ms)
{
	port_input_t *const in = context;
	size_t count = 0;

	REQUIRE(port == 3 && wait_ms > 0);
	REQUIRE(in->now < LONGEST_MS);
	while (count < room && in->given < in->size &&
	    in->bytes[in->given] != 0)
		bytes[count++] = in->bytes[in->given++];
	if (count != 0) {
		memcpy(in->said + in->said_count, bytes, count);
		in->said_count += count;
		in->now++;
		return ((int)count);
	}
	if (in->given < in->size) {
		in->given++;
	} else if (in->lost_after) {
		in->is_lost = true;
		return (BOARD_CONSOLE_LOST);
	}
	in->now += wait_ms;
	return (0);
}

static bool
write_port(void *context, int port, const uint8_t *bytes, size_t count)
{
	port_input_t *const in = context;

	REQUIRE(port == 3 && count > 0 && bytes[count - 1] == '\n');
	REQUIRE(was_given(in, "smlmicro ") || was_given(in, "loader ") ||
	    was_given(in, "result "));
	in->wrote = true;
	return (true);
}

static void
close_port(void *context, int port)
{
	(void)context;
	REQUIRE(port == 3);
}

static uint32_t
draw(void *context)
{
	(void)context;
	return (SMLM_FUZZ_SERIAL_BOARD_NUMBER);
}

static int64_t
now_ms(void *context)
{
	const port_input_t *const in = context;

	return (in->now);
}

static void
sleep_ms(void *context, int ms)
{
	port_input_t *const in = context;

	in->now += ms;
}

static bool
interrupted(void *context)
{
	(void)context;
	return (false);
}

static bool
is_read(void *context)
{
	(void)context;
	return (true);
}

/* Words of a person's terminal hold no byte that it obeys. */
static void
check_words(FILE *f)
{
	int c;

	rewind(f);
	while ((c = getc(f)) != EOF)
		REQUIRE(c == '\n' || (c >= ' ' && c <= '~'));
	fclose(f);
}

static void
found(void *context, const smlm_slot_identity_t *identity, bool failed)
{
	FILE *const f = tmpfile();

	(void)context;
	REQUIRE(f != NULL);
	board_say_found(f, identity, failed);
	check_words(f);
}

static void
fares(void *context, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report)
{
	(void)context;
	(void)program;
	(void)was;
	(void)report;
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	static const uint8_t image[SMLM_FUZZ_SERIAL_BOARD_IMAGE];
	static const project_t project = { .file_untrusted = "a.toml" };
	const uint8_t flags = size == 0 ? 0 : data[0];
	const board_program_t program = { .image = image,
	    .size = sizeof(image), .project = (flags &
	    SMLM_FUZZ_SERIAL_BOARD_STAY) != 0 ? &project : NULL };
	board_outcome_t *const outcome = malloc(sizeof(*outcome));
	uint8_t *const bytes = malloc(size + 1);
	uint8_t *const said = malloc(size + 1);
	port_input_t in = { .bytes = bytes, .size = size == 0 ? 0 : size - 1,
	    .said = said };
	const board_host_t host = { .context = &in, .directory = "/nonexistent",
	    .list = list_devices, .ports = list_ports, .open_port = open_port,
	    .read_port = read_port, .write_port = write_port,
	    .close_port = close_port, .draw = draw, .now_ms = now_ms,
	    .sleep_ms = sleep_ms, .interrupted = interrupted,
	    .is_read = is_read, .found = found, .fares = fares };
	FILE *f;

	REQUIRE(outcome != NULL && bytes != NULL && said != NULL);
	if (size > 1)
		memcpy(bytes, data + 1, in.size);
	if ((flags & SMLM_FUZZ_SERIAL_BOARD_REPAIR) != 0)
		repair_lines(bytes, in.size);
	/* Nothing but its console's end ends the stay. */
	in.lost_after = (flags & (SMLM_FUZZ_SERIAL_BOARD_LOST |
	    SMLM_FUZZ_SERIAL_BOARD_STAY)) != 0;
	board_write_slot(&host, (flags & SMLM_FUZZ_SERIAL_BOARD_STOP) != 0 ?
	    NULL : &program, outcome);
	if (outcome->end == BOARD_RUNS || outcome->end == BOARD_CLEARED)
		REQUIRE(in.wrote && was_given(&in, "result "));
	f = tmpfile();
	REQUIRE(f != NULL);
	board_say(f, outcome, "0.1");
	check_words(f);
	free(said);
	free(bytes);
	free(outcome);
	return (0);
}
