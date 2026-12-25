/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The desk of the tests of a load over a serial port (serial_desk.h). */

#define	_XOPEN_SOURCE	700

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "serial_desk.h"
#include "sha256.h"
#include "slot_header.h"
#include "smlmicro.h"

enum {
	/* Ten bits of a byte at the console's rate, in nanoseconds. */
	BYTE_NS = 1000000000 / (SMLM_SLOT_NRF54L15_CONSOLE_BAUD / 10),
	/* A start, from the reset to the first line. */
	START_US = 50000,
	WATCHDOG_US = 8000000,
	INTERVAL_US = SMLM_SLOT_REPORT_INTERVAL_MS * 1000,
	NUMBER = 0x5A17C0DE,
};

desk_t	desk;

static const serial_bridge_t	bridge = { .port = 1,
	.baud = SMLM_SLOT_NRF54L15_CONSOLE_BAUD, .capacity = BOARD_CAPACITY };

uint32_t
desk_random(void)
{
	desk.random ^= desk.random << 13;
	desk.random ^= desk.random >> 17;
	desk.random ^= desk.random << 5;
	return (desk.random);
}

/* ---- the wires ------------------------------------------------------------- */

static void	reset_board(smlm_reset_record_t record);

static void
happen(void)
{
	desk.happened = true;
	switch (desk.event) {
	case DESK_NOTHING:
		break;
	case DESK_RESET:
		reset_board((smlm_reset_record_t){ .pin = true });
		break;
	case DESK_POWER:
		reset_board((smlm_reset_record_t){ .power = true });
		break;
	case DESK_UNPLUG:
		desk.unplugged = true;
		break;
	case DESK_HANG:
		desk.mode = DESK_HUNG;
		desk.due = desk.now + WATCHDOG_US;
		break;
	}
}

static void
carry(desk_wire_t *wire, uint8_t byte)
{
	const size_t number = wire->carried++;
	size_t at;

	wire->busy_until = (wire->busy_until > desk.now * 1000 ?
	    wire->busy_until : desk.now * 1000) + BYTE_NS;
	if (number >= wire->lose_at && number - wire->lose_at < wire->lose_count)
		return;
	if (desk.loss != 0 && desk_random() % 1000000 < desk.loss) {
		if (desk_random() % 2 == 0)
			return;
		byte ^= (uint8_t)(1u << desk_random() % 8);
	}
	if (wire->count == DESK_WIRE)
		return;
	at = (wire->first + wire->count++) % DESK_WIRE;
	wire->bytes[at] = byte;
	wire->at[at] = wire->busy_until / 1000;
}

static bool
arrived(const desk_wire_t *wire)
{
	return (wire->count > 0 && wire->at[wire->first] <= desk.now);
}

/* The next byte that has arrived; the event takes its turn with it. */
static uint8_t
take_byte(desk_wire_t *wire)
{
	const uint8_t byte = wire->bytes[wire->first];

	wire->first = (wire->first + 1) % DESK_WIRE;
	wire->count--;
	if (desk.event != DESK_NOTHING && !desk.happened &&
	    desk.event_at-- == 0)
		happen();
	return (byte);
}

static void
say(const char *text)
{
	for (; *text != '\0'; text++)
		carry(&desk.to_host, (uint8_t)*text);
}

/* ---- the board --------------------------------------------------------------- */

static void
reset_board(smlm_reset_record_t record)
{
	desk.board.resets = 0;
	desk.record = record;
	desk.mode = DESK_OFF;
	desk.due = desk.now + START_US;
}

/* What the loader or the reader of a request has asked for and said. */
static void
settle(void)
{
	for (size_t i = 0; i < desk.board.out_count; i++)
		carry(&desk.to_host, desk.board.out[i]);
	desk.board.out_count = 0;
	if (desk.board.resets != 0)
		reset_board((smlm_reset_record_t){ .software = true });
}

static void
pass(const uint8_t *bytes, size_t count)
{
	uint64_t next;

	desk.board.now = (uint64_t)desk.now / 1000;
	desk.board.in = bytes;
	desk.board.in_count = count;
	do
		next = smlm_loader_pass(&desk.loader);
	while (next == desk.board.now && desk.board.resets == 0);
	desk.due = next == SMLM_NEVER ? INT64_MAX : (int64_t)next * 1000;
	settle();
}

/* The program that the slot's header states, if it is whole. */
static bool
whole_program(smlm_slot_program_t *out)
{
	uint8_t digest[SMLM_SHA256_BYTES];

	if (smlm_slot_read_header(desk.board.slot, BOARD_UNIT, BOARD_CAPACITY,
	    out) != SMLM_SLOT_SLOT_STATE_PRESENT)
		return (false);
	smlm_sha256(desk.board.slot + BOARD_UNIT, out->length, digest);
	return (memcmp(digest, out->digest, sizeof(digest)) == 0);
}

static void
start_board(void)
{
	const smlm_start_choice_t choice = smlm_restart_choose(
	    &desk.board.port.restart, desk.record);
	smlm_slot_program_t program;

	desk.number = choice.number;
	if (choice.mode == SMLM_SLOT_START_MODE_LOAD) {
		desk.mode = DESK_LOAD;
		desk.loads++;
		desk.board.now = (uint64_t)desk.now / 1000;
		if (!smlm_loader_begin(&desk.loader, &desk.board.port, choice))
			abort();
		pass(NULL, 0);
	} else if (desk.fails && whole_program(&program)) {
		desk.mode = DESK_HUNG;
		desk.due = desk.now + WATCHDOG_US;
	} else {
		desk.mode = DESK_NORMAL;
		smlm_request_reader_begin(&desk.reader,
		    &desk.board.port.restart, choice.number);
		desk.due = desk.now;
	}
}

static const char *
identity(void)
{
	return (desk.identity != NULL ? desk.identity : BOARD_IDENTITY);
}

static void
say_report(void)
{
	char line[SMLM_SLOT_ANSWER_LINE_BYTES], digits[3];
	smlm_slot_program_t program;

	say("\n");
	if (desk.number != SMLM_SLOT_NO_NUMBER) {
		if (!smlm_loader_result_line(identity(), desk.number, line))
			abort();
		say(line);
	} else {
		say(identity());
	}
	switch (smlm_slot_read_header(desk.board.slot, BOARD_UNIT,
	    BOARD_CAPACITY, &program)) {
	case SMLM_SLOT_SLOT_STATE_NONE:
		say("none\n");
		break;
	case SMLM_SLOT_SLOT_STATE_FOREIGN:
		say("foreign\n");
		break;
	case SMLM_SLOT_SLOT_STATE_PRESENT:
		say("present ");
		for (int i = 0; i < SMLM_SHA256_BYTES; i++) {
			snprintf(digits, sizeof(digits), "%02x",
			    program.digest[i]);
			say(digits);
		}
		say(whole_program(&program) ? "\napp running\n" :
		    "\ndamaged\n");
		break;
	}
	say("end\n");
	if (desk.prints != NULL && whole_program(&program))
		say(desk.prints);
}

/* The next of the board's own works is due. */
static void
work(void)
{
	switch (desk.mode) {
	case DESK_OFF:
		start_board();
		break;
	case DESK_NORMAL:
		say_report();
		desk.due = desk.to_host.busy_until / 1000 + INTERVAL_US;
		break;
	case DESK_LOAD:
		pass(NULL, 0);
		break;
	case DESK_HUNG:
		reset_board((smlm_reset_record_t){ .watchdog = true });
		break;
	}
}

static void
hear(uint8_t byte)
{
	if (desk.mode != DESK_LOAD && desk.line_begins && byte != '\n' &&
	    byte != 'l')
		desk.astray++;
	desk.line_begins = byte == '\n';
	if (desk.mode == DESK_LOAD) {
		pass(&byte, 1);
	} else if (desk.mode == DESK_NORMAL && !desk.deaf) {
		smlm_request_reader_take(&desk.reader, &byte, 1);
		settle();
	}
}

/* Lets the desk go on until then, or until a byte is there for the computer. */
static void
go_on(int64_t until)
{
	while (!arrived(&desk.to_host) || desk.unplugged) {
		int64_t next = until;

		if (desk.due < next)
			next = desk.due;
		if (desk.to_board.count > 0 &&
		    desk.to_board.at[desk.to_board.first] < next)
			next = desk.to_board.at[desk.to_board.first];
		if (desk.to_host.count > 0 && !desk.unplugged &&
		    desk.to_host.at[desk.to_host.first] < next)
			next = desk.to_host.at[desk.to_host.first];
		if (next > desk.now)
			desk.now = next;
		if (arrived(&desk.to_board))
			hear(take_byte(&desk.to_board));
		else if (desk.due <= desk.now)
			work();
		else if (desk.now >= until)
			return;
	}
}

/* ---- the computer --------------------------------------------------------------- */

static bool
list_devices(void *context, usb_devices_t *out)
{
	(void)context;
	*out = (usb_devices_t){ .count = 0 };
	for (size_t i = 0; i < desk.rp2040s; i++)
		usb_devices_add(out, (usb_device_t){ .attachment = 50 + i,
		    .product = USB_PRODUCT_RUNNING });
	return (true);
}

/* No RP2040 of the desk can be loaded: picotool is asked for and missing. */
static tool_end_t
run_tool(void *context, char *const argv[], unsigned seconds,
    tool_output_t *out)
{
	(void)context;
	(void)argv;
	(void)seconds;
	out->length = 0;
	desk.tools++;
	return (TOOL_MISSING);
}

static bool
list_ports(void *context, serial_ports_t *out)
{
	(void)context;
	*out = (serial_ports_t){ .count = 0 };
	if (desk.unplugged && (desk.back_at == 0 || desk.now < desk.back_at))
		return (true);
	desk.unplugged = false;
	out->count = desk.port_count;
	for (size_t i = 0; i < desk.port_count; i++) {
		out->items[i].attachment = 70 + i + (desk.happened ? 10 : 0);
		out->items[i].bridge = &bridge;
		snprintf(out->items[i].path_untrusted, SERIAL_PORT_PATH,
		    "/dev/cu.port%zu", i);
	}
	return (true);
}

static int
open_port(void *context, const serial_port_t *port, board_port_t *out)
{
	const size_t number = (size_t)(port->attachment % 10);

	(void)context;
	*out = (board_port_t){ .error = 0 };
	if (desk.ports[number] == DESK_HELD) {
		out->error = EBUSY;
		return (-1);
	}
	if (desk.ports[number] == DESK_FORBIDDEN) {
		out->error = EACCES;
		snprintf(out->group_untrusted, sizeof(out->group_untrusted),
		    "dialout");
		return (-1);
	}
	if (desk.ports[number] == DESK_RATELESS) {
		out->error = EINVAL;
		return (-1);
	}
	desk.open[number] = true;
	return ((int)number);
}

static int
read_port(void *context, int port, uint8_t *bytes, size_t room, int wait_ms)
{
	const int64_t until = desk.now + (int64_t)wait_ms * 1000;
	const char *text = desk.ports[port] == DESK_TEXT ?
	    "uart:~$ smlmicro\nresult 1\n" : desk.ports[port] == DESK_ANOTHER ?
	    "\n" BOARD_IDENTITY : "";
	size_t count = 0;

	(void)context;
	if (!desk.open[port])
		abort();
	if (desk.ports[port] != DESK_BOARD) {
		desk.now = until;
		memcpy(bytes, text, strlen(text));
		return ((int)strlen(text));
	}
	if (!desk.unplugged)
		go_on(until);
	if (desk.unplugged)
		return (BOARD_CONSOLE_LOST);
	while (count < room && arrived(&desk.to_host) && !desk.unplugged) {
		bytes[count] = take_byte(&desk.to_host);
		if (desk.echo == DESK_ECHO_BOARD)
			carry(&desk.to_board, bytes[count]);
		count++;
	}
	return ((int)count);
}

static bool
write_port(void *context, int port, const uint8_t *bytes, size_t count)
{
	(void)context;
	if (!desk.open[port])
		abort();
	desk.wrote[port] += (int)count;
	if (desk.interrupt_at != 0 && desk.now >= desk.interrupt_at)
		desk.sent_late = true;
	if (desk.unplugged)
		return (false);
	for (size_t i = 0; i < count && desk.ports[port] == DESK_BOARD; i++) {
		carry(&desk.to_board, bytes[i]);
		if (desk.echo == DESK_ECHO_SMLM)
			carry(&desk.to_host, bytes[i]);
	}
	return (true);
}

static void
close_port(void *context, int port)
{
	(void)context;
	if (!desk.open[port])
		abort();
	desk.open[port] = false;
}

static uint32_t
draw(void *context)
{
	(void)context;
	return (NUMBER + desk.drawn++);
}

static int64_t
now_ms(void *context)
{
	(void)context;
	return (desk.now / 1000);
}

static void
sleep_ms(void *context, int ms)
{
	(void)context;
	desk.now += (int64_t)ms * 1000;
}

static bool
interrupted(void *context)
{
	(void)context;
	return (desk.interrupt_at != 0 && desk.now >= desk.interrupt_at);
}

static bool
is_read(void *context)
{
	(void)context;
	return (true);
}

/* Adds to what the desk's person was told what the words say. */
static FILE *
words_open(void)
{
	return (tmpfile());
}

static void
words_close(FILE *f, char *out, size_t room)
{
	const size_t used = strlen(out);
	size_t count;

	rewind(f);
	count = fread(out + used, 1, room - used - 1, f);
	out[used + count] = '\0';
	fclose(f);
}

static void
found(void *context, const smlm_slot_identity_t *identity, bool failed)
{
	FILE *const f = words_open();

	(void)context;
	if (f == NULL)
		return;
	board_say_found(f, identity, failed);
	words_close(f, desk.said, sizeof(desk.said));
}

static void
fares(void *context, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report)
{
	FILE *const f = words_open();

	(void)context;
	if (f == NULL)
		return;
	board_say_fares(f, program, was, report);
	words_close(f, desk.said, sizeof(desk.said));
}

const board_host_t	desk_host = {
	.directory = "/nonexistent",
	.list = list_devices,
	.tool = run_tool,
	.ports = list_ports,
	.open_port = open_port,
	.read_port = read_port,
	.write_port = write_port,
	.close_port = close_port,
	.draw = draw,
	.now_ms = now_ms,
	.sleep_ms = sleep_ms,
	.interrupted = interrupted,
	.is_read = is_read,
	.found = found,
	.fares = fares,
};

/* ---- the desk's own steps --------------------------------------------------------- */

void
desk_lay(const uint8_t *earlier, size_t size)
{
	smlm_slot_header_fields_t header = { .magic = SMLM_SLOT_MAGIC,
	    .format = SMLM_SLOT_FORMAT, .length = (uint32_t)size };

	desk = (desk_t){ .now = 1000000, .random = 1, .port_count = 1,
	    .to_board = { .lose_at = SIZE_MAX },
	    .to_host = { .lose_at = SIZE_MAX } };
	board_begin(&desk.board, false);
	if (size > 0) {
		smlm_sha256(earlier, size, header.digest);
		smlm_slot_put_header(desk.board.slot, &header);
		memcpy(desk.board.slot + BOARD_UNIT, earlier, size);
	}
	reset_board((smlm_reset_record_t){ .power = true });
}

void
desk_clear(void)
{
	board_end(&desk.board);
}

board_end_t
desk_command(const uint8_t *image, size_t size, const project_t *project,
    char *out, size_t room)
{
	const board_program_t program = { .image = image, .size = size,
	    .project = project };
	FILE *f;

	desk.said[0] = '\0';
	board_write_slot(&desk_host, image != NULL ? &program : NULL,
	    &desk.outcome);
	for (size_t i = 0; i < DESK_PORTS; i++)
		if (desk.open[i])
			abort();
	if (out != NULL && (f = words_open()) != NULL) {
		out[0] = '\0';
		board_say(f, &desk.outcome, "0.2");
		words_close(f, out, room);
	}
	return (desk.outcome.end);
}

bool
desk_holds(const uint8_t *image, size_t size)
{
	smlm_slot_program_t program;

	if (size == 0)
		return (smlm_slot_read_header(desk.board.slot, BOARD_UNIT,
		    BOARD_CAPACITY, &program) == SMLM_SLOT_SLOT_STATE_NONE);
	return (whole_program(&program) && program.length == size &&
	    memcmp(desk.board.slot + BOARD_UNIT, image, size) == 0);
}
