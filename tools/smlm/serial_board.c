/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A board on a serial port (serial_board.h). */

#include <string.h>

#include "board_lines.h"
#include "loader_line.h"
#include "serial_board.h"

/* Waits, in milliseconds, and how often a command is begun. */
enum {
	/*
	 * One interval between two reports, and the longest of them, with room
	 * to spare.
	 */
	LISTEN_MS = 3 * SMLM_SLOT_REPORT_INTERVAL_MS,
	/* Of that, on one port before the next has its turn. */
	TURN_MS = 20,
	/* The list of ports, while one of them is being attached. */
	SETTLE_MS = 5000,
	POLL_MS = 100,
	/* A reset into the loader and its first line. */
	OPENING_MS = 3000,
	/* A frame's way, the memory's work and the answer's way. */
	ANSWER_MS = 1000,
	/* The board's restart, its look at the program, and a report. */
	RESULT_MS = 4000,
	/* All of one try: the loader's own life ends it sooner. */
	TRY_MS = SMLM_SLOT_LOAD_DEADLINE_MS + RESULT_MS,
	TRIES = 5,
	/* The board's watchdog, and a start after it. */
	WATCHDOG_MS = 8000 + 1000,
};

/* ---- the port ------------------------------------------------------------ */

bool
serial_board_open(board_t *b)
{
	board_port_t ignored;

	if (b->port == -1)
		b->port = b->host->open_port(b->host->context, &b->where,
		    &ignored);
	return (b->port != -1);
}

void
serial_board_close(board_t *b)
{
	if (b->port != -1)
		b->host->close_port(b->host->context, b->port);
	b->port = -1;
}

/*
 * A bridge that was unplugged and plugged in has come back as another
 * attachment.  The only one of its kind is taken for it, since it is only
 * listened to and its report names the program that the board holds.
 */
bool
serial_board_attached(board_t *b)
{
	const serial_port_t *same = NULL;
	serial_ports_t ports;
	size_t alike = 0;

	if (b->port != -1)
		return (true);
	/* The port is gone, so its board's processes end anew from here on. */
	b->out->was.process_count = 0;
	if (!b->host->ports(b->host->context, &ports))
		return (false);
	for (size_t i = 0; i < ports.count && i < SERIAL_PORTS_KEPT; i++) {
		if (ports.items[i].bridge != b->where.bridge)
			continue;
		same = &ports.items[i];
		alike++;
		if (same->attachment == b->where.attachment)
			return (true);
	}
	if (alike != 1)
		return (false);
	b->where = *same;
	return (true);
}

/* ---- finding the board --------------------------------------------------- */

/* A port that is listened to: open as port, or -1; opened says why it is not. */
typedef struct listener {
	int			port;
	board_port_t		opened;
	bool			heard;
	bool			failed;
	smlm_slot_identity_t	identity;
	board_lines_t		lines;
} listener_t;

/* Listens to the port for one turn. */
static void
listen(const board_t *b, listener_t *l)
{
	board_said_t said;
	uint8_t bytes[256];
	const int count = b->host->read_port(b->host->context, l->port, bytes,
	    sizeof(bytes), TURN_MS);

	if (count == BOARD_CONSOLE_LOST) {
		b->host->close_port(b->host->context, l->port);
		l->port = -1;
		return;
	}
	for (int i = 0; i < count && !l->heard; i++)
		if (board_lines_take(&l->lines, bytes[i], &said) &&
		    said.names_board) {
			l->heard = true;
			l->failed = said.by_watchdog;
			l->identity = said.identity;
		}
}

/* Listens to all of them until each was heard or the time ends. */
static bool
listen_to_all(board_t *b, listener_t *all, size_t count)
{
	const int64_t ends = board_now(b) + LISTEN_MS;
	bool more = true;

	while (more && board_now(b) < ends) {
		if (b->host->interrupted(b->host->context))
			return (board_fail(b, BOARD_INTERRUPTED));
		more = false;
		for (size_t i = 0; i < count; i++)
			if (all[i].port != -1 && !all[i].heard) {
				listen(b, &all[i]);
				more = true;
			}
	}
	return (true);
}

static bool
list_ports(board_t *b, serial_ports_t *out)
{
	const int64_t ends = board_now(b) + SETTLE_MS;

	while (!b->host->ports(b->host->context, out)) {
		if (board_now(b) >= ends)
			return (board_fail(b, BOARD_UNLISTED));
		b->host->sleep_ms(b->host->context, POLL_MS);
		if (b->host->interrupted(b->host->context))
			return (board_fail(b, BOARD_INTERRUPTED));
	}
	return (true);
}

/* Takes the board on the port, which stays open. */
static void
take(board_t *b, const serial_port_t *where, listener_t *l)
{
	board_outcome_t *const o = b->out;

	b->serial = o->serial = true;
	b->where = *where;
	b->port = l->port;
	l->port = -1;
	o->identity = l->identity;
	o->capacity = where->bridge->capacity;
	o->loader_waits = l->failed;
}

/*
 * Counts the ports on which a board was heard, of which *found is one, and lists
 * the others in the outcome.
 */
static size_t
count_heard(board_outcome_t *o, const serial_ports_t *ports,
    const listener_t *all, size_t *found)
{
	size_t heard = 0;

	for (size_t i = 0; i < ports->count; i++) {
		if (all[i].heard) {
			heard++;
			*found = i;
			continue;
		}
		o->ports[o->port_count] = all[i].opened;
		memcpy(o->ports[o->port_count].path_untrusted,
		    ports->items[i].path_untrusted, SERIAL_PORT_PATH);
		o->ports[o->port_count].baud = ports->items[i].bridge->baud;
		o->port_count++;
	}
	return (heard);
}

bool
serial_board_find(board_t *b, size_t others)
{
	board_outcome_t *const o = b->out;
	listener_t all[SERIAL_PORTS_KEPT];
	serial_ports_t ports;
	size_t heard, found = 0;
	bool listened;

	if (!list_ports(b, &ports))
		return (false);
	o->devices = others + ports.count;
	/* Of more ports than are kept, some would go unheard. */
	if (ports.count > SERIAL_PORTS_KEPT)
		return (board_fail(b, BOARD_NOT_ONE));
	for (size_t i = 0; i < ports.count; i++) {
		all[i] = (listener_t){ .heard = false };
		all[i].port = b->host->open_port(b->host->context,
		    &ports.items[i], &all[i].opened);
		board_lines_begin(&all[i].lines);
#ifdef SMLM_SERIAL_SEED_UNHEARD
		/* Seeded fault: a port is a board without a word from it. */
		all[i].heard = true;
		all[i].identity.format = SMLM_SLOT_FORMAT;
#endif
	}
	listened = listen_to_all(b, all, ports.count);
	heard = count_heard(o, &ports, all, &found);
	o->devices = others + heard;
	if (listened && heard == 1 && others == 0)
		take(b, &ports.items[found], &all[found]);
	for (size_t i = 0; i < ports.count; i++)
		if (all[i].port != -1)
			b->host->close_port(b->host->context, all[i].port);
	if (!listened)
		return (false);
	return (b->serial || (heard == 0 && others > 0) ||
	    board_fail(b, BOARD_NOT_ONE));
}

/* ---- the load ------------------------------------------------------------ */

/*
 * A command's talk with the board.  started: an end was sent, in this try or an
 * earlier one, so the program may have been started, and the watchdog of a board
 * that hangs on it has come by watched.  until is the end of the try.  said is
 * the line that was taken last.  bytes holds what the port gave, of which at
 * were taken.  Through all of it out->end is what is known should nothing more
 * come.
 */
typedef struct talk {
	board_t			*b;
	uint32_t		 number;
	bool			 started;
	int64_t			 watched;
	int64_t			 until;
	board_said_t		 said;
	board_lines_t		 lines;
	smlm_slot_reader_t	 reports;
	uint8_t			 bytes[256];
	size_t			 at;
	size_t			 count;
} talk_t;

/* What a step led to: the next step, another try, or the command's end. */
typedef enum step {
	STEP_ON,
	STEP_AGAIN,
	STEP_OVER,
} step_t;

/* The command is over, out->end being how. */
static step_t
over(talk_t *t, board_end_t end)
{
	t->b->out->end = end;
	return (STEP_OVER);
}

/* Reads what has come by then: again when nothing has. */
static step_t
read_more(talk_t *t, int64_t until)
{
	const board_host_t *const host = t->b->host;
	const int64_t left = until - board_now(t->b);
	int count;

	if (host->interrupted(host->context))
		return (over(t, BOARD_INTERRUPTED));
	if (left <= 0)
		return (STEP_AGAIN);
	count = host->read_port(host->context, t->b->port, t->bytes,
	    sizeof(t->bytes), left < POLL_MS ? (int)left : POLL_MS);
	if (count == BOARD_CONSOLE_LOST)
		return (over(t, BOARD_PORT_LOST));
	t->at = 0;
	t->count = (size_t)count;
	return (STEP_ON);
}

/*
 * What a whole report says of the command: on when it says nothing of it, or
 * that its program has yet to start.
 */
static step_t
take_report(talk_t *t)
{
	const smlm_slot_report_t *const report = &t->reports.report;
	board_t *const b = t->b;

#ifndef SMLM_SERIAL_SEED_ANY_REPORT
	/* Seeded fault: without this, a report of any start tells the result. */
	if (report->number != t->number)
		return (STEP_ON);
#endif
	b->out->report = *report;
	b->out->end = board_judge(b, report);
	return (b->out->end == BOARD_NOT_STARTED ? STEP_ON : STEP_OVER);
}

/*
 * Waits for the loader's line of that kind, with that offset, or with kind 0
 * for a report of the result alone.  A report of the result ends the command
 * whatever is waited for.  A refusal, unless of a frame that an earlier try sent,
 * leads to another try, as the end of the time does.
 */
static step_t
wait_for(talk_t *t, smlm_slot_loader_line_t kind, uint32_t offset, int ms)
{
	const int64_t ends = board_now(t->b) + ms;
	const int64_t until = ends < t->until ? ends : t->until;
	board_said_t *const said = &t->said;
	step_t step = STEP_ON;
	uint8_t byte;

	while (step == STEP_ON) {
		if (t->at == t->count) {
			step = read_more(t, until);
			continue;
		}
		byte = t->bytes[t->at++];
		if (smlm_slot_reader_take(&t->reports, byte) ==
		    SMLM_SLOT_READING_WHOLE) {
			step = take_report(t);
			if (step == STEP_OVER)
				return (step);
		}
		if (!board_lines_take(&t->lines, byte, said))
			continue;
#ifndef SMLM_SERIAL_SEED_FAILURE_UNHEARD
		/* Seeded fault: without this, the same program is loaded again. */
		if (said->by_watchdog && said->number == SMLM_SLOT_NO_NUMBER &&
		    t->started)
			return (over(t, BOARD_BACK_IN_LOADER));
#endif
#ifndef SMLM_SERIAL_SEED_ANY_NUMBER
		/* Seeded fault: without this, any loader's line is taken. */
		if (said->number != t->number)
			continue;
#endif
		if (said->kind == SMLM_SLOT_LOADER_LINE_REFUSES &&
		    kind != SMLM_SLOT_LOADER_LINE_OPENING) {
			t->b->out->end = BOARD_WRITE_FAILED;
			t->b->out->memory_failed =
			    said->rule == SMLM_SLOT_REFUSAL_MEMORY;
			return (STEP_AGAIN);
		}
		if (kind != 0 && said->kind == kind && said->offset == offset)
			return (STEP_ON);
	}
	return (step);
}

/*
 * Sends the line with the command's number.  A newline goes before a request:
 * it ends whatever part of a line the board still holds.
 */
static step_t
send(talk_t *t, smlm_loader_line_t line)
{
	const board_host_t *const host = t->b->host;
	board_outcome_t *const o = t->b->out;
	uint8_t bytes[1 + SMLM_SLOT_FRAME_LINE_BYTES];
	const bool request = line.kind == SMLM_SLOT_LOADER_LINE_REQUEST;
	size_t count = 0;

	line.number = t->number;
#ifndef SMLM_SERIAL_SEED_NO_NEWLINE
	if (request)
		bytes[count++] = '\n';
#endif
	count += smlm_loader_line_write(&line, bytes + count,
	    SMLM_SLOT_FRAME_LINE_BYTES);
	if (host->interrupted(host->context))
		return (over(t, BOARD_INTERRUPTED));
	/* From here on the slot may change, even if not every byte goes. */
	if (!request) {
		o->changed = true;
		o->memory_failed = false;
		/* These two end a load mode that takes them: a report is due. */
		o->end = line.kind == SMLM_SLOT_LOADER_LINE_END ||
		    line.kind == SMLM_SLOT_LOADER_LINE_CLEAR ? BOARD_SILENT :
		    BOARD_WRITE_FAILED;
	}
	o->in_loader = !o->changed;
	return (host->write_port(host->context, t->b->port, bytes, count) ?
	    STEP_ON : over(t, BOARD_PORT_LOST));
}

/* Sends the line and waits for the answer that fits it. */
static step_t
ask(talk_t *t, smlm_loader_line_t line, smlm_slot_loader_line_t kind,
    uint32_t offset, int ms)
{
	const step_t step = send(t, line);

	return (step == STEP_ON ? wait_for(t, kind, offset, ms) : step);
}

/* Sends the image from begin to end, and waits for the result. */
static step_t
send_program(talk_t *t)
{
	const board_t *const b = t->b;
	const uint32_t size = (uint32_t)b->size;
	smlm_loader_line_t line = { .kind = SMLM_SLOT_LOADER_LINE_BEGIN,
	    .length = size };
	uint32_t sent = 0;
	step_t step;

	memcpy(line.digest, b->digest, sizeof(line.digest));
	step = ask(t, line, SMLM_SLOT_LOADER_LINE_EXPECTS, 0, ANSWER_MS);
	while (step == STEP_ON && sent < size) {
		const uint32_t left = size - sent;
		const uint32_t count = left < SMLM_SLOT_DATA_BYTES ? left :
		    SMLM_SLOT_DATA_BYTES;

		line = (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_DATA,
		    .offset = sent, .bytes = { b->image + sent, count } };
		sent += count;
		step = ask(t, line, SMLM_SLOT_LOADER_LINE_EXPECTS, sent,
		    ANSWER_MS);
	}
	if (step != STEP_ON)
		return (step);
	t->started = true;
	t->watched = board_now(b) + WATCHDOG_MS;
	return (ask(t, (smlm_loader_line_t){ .kind = SMLM_SLOT_LOADER_LINE_END },
	    (smlm_slot_loader_line_t)0, 0, RESULT_MS));
}

/*
 * One try, from the request on.  The opening line says once more who the board
 * is, under a check, before anything is changed.
 */
static step_t
try_once(talk_t *t)
{
	board_outcome_t *const o = t->b->out;
	step_t step;

	t->until = board_now(t->b) + TRY_MS;
	step = ask(t, (smlm_loader_line_t){ .kind =
	    SMLM_SLOT_LOADER_LINE_REQUEST }, SMLM_SLOT_LOADER_LINE_OPENING, 0,
	    OPENING_MS);
	if (step != STEP_ON)
		return (step);
	o->identity = t->said.identity;
	if (o->identity.format != SMLM_SLOT_FORMAT)
		return (over(t, BOARD_OTHER_FORMAT));
	if (t->b->image != NULL)
		return (send_program(t));
	return (ask(t, (smlm_loader_line_t){ .kind =
	    SMLM_SLOT_LOADER_LINE_CLEAR }, (smlm_slot_loader_line_t)0, 0,
	    RESULT_MS));
}

bool
serial_board_write(board_t *b)
{
	board_outcome_t *const o = b->out;
	talk_t talk = { .b = b };
	step_t step = STEP_AGAIN;

	if (o->identity.format != SMLM_SLOT_FORMAT)
		return (board_fail(b, BOARD_OTHER_FORMAT));
	if (b->image != NULL && b->size > o->capacity)
		return (board_fail(b, BOARD_TOO_LARGE));
	talk.number = b->host->draw(b->host->context);
	if (talk.number == SMLM_SLOT_NO_NUMBER)
		return (board_fail(b, BOARD_NO_NUMBER));
	b->host->found(b->host->context, &o->identity, o->loader_waits);
	board_lines_begin(&talk.lines);
	smlm_slot_reader_begin(&talk.reports);
	o->end = BOARD_NO_ANSWER;
	for (int i = 0; i < TRIES && step == STEP_AGAIN; i++)
		step = try_once(&talk);
	if (step == STEP_AGAIN && talk.started) {
		talk.until = talk.watched;
		(void)wait_for(&talk, (smlm_slot_loader_line_t)0, 0,
		    WATCHDOG_MS);
	}
	return (o->end == BOARD_RUNS || o->end == BOARD_CLEARED);
}
