/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A pass takes one line at most.  rule_against() judges a frame from the
 * transfer alone and changes nothing; only a frame that no rule refuses reaches
 * the memory.  Three functions write there: erase_header(), write_data() and
 * write_header(), and none takes an address from a frame.
 */

#include "loader.h"
#include "loader_line.h"
#include "smlmicro.h"

/* The time after which a line that found no room is offered again, at most. */
#define	ROOM_MS		20

/* ---- the memory --------------------------------------------------------- */

/* The least multiple of unit that is not below value; neither is near 2^32. */
static uint32_t
round_up(uint32_t value, uint32_t unit)
{
	return ((value + unit - 1) / unit * unit);
}

/*
 * Whether the loader can write in the memory's units: the image in units, a
 * unit, a full frame and the header in blocks, with room for the block that the
 * last bytes are filled to.
 */
static bool
units_hold(const smlm_loader_port_t *port)
{
	const uint32_t unit = port->unit_bytes, block = port->block_bytes;

	return (block != 0 && block <= SMLM_SLOT_DATA_BYTES &&
	    SMLM_SLOT_DATA_BYTES % block == 0 && unit >= block &&
	    unit % block == 0 && unit >= SMLM_SLOT_DATA_BYTES &&
	    unit <= UINT32_MAX / 4 && port->capacity % unit == 0 &&
	    port->capacity <= UINT32_MAX / 4 &&
	    round_up(SMLM_SLOT_HEADER_SIZE, block) <= SMLM_SLOT_DATA_BYTES);
}

/* Erases the header's unit, and reads back that it is. */
static bool
erase_header(const smlm_loader_port_t *port)
{
	uint8_t bytes[64];

	if (!port->erase(port->context, 0))
		return (false);
	for (uint32_t at = 0; at < port->unit_bytes; at += sizeof(bytes)) {
		const uint32_t left = port->unit_bytes - at;
		const uint32_t count = left < sizeof(bytes) ? left :
		    (uint32_t)sizeof(bytes);

		if (!port->read(port->context, at, bytes, count))
			return (false);
#ifndef SMLM_LOADER_SEED_NO_READ_BACK
		/* Seeded fault: without this, an erase is believed. */
		for (uint32_t i = 0; i < count; i++)
			if (bytes[i] != SMLM_SLOT_ERASED_BYTE)
				return (false);
#endif
	}
	return (true);
}

/*
 * Fills the count bytes at bytes, which has room for them, up to whole blocks
 * with erased ones, and gives the filled count.
 */
static uint32_t
fill_block(const smlm_loader_port_t *port, uint8_t *bytes, uint32_t count)
{
#ifndef SMLM_LOADER_SEED_NO_FILL
	/* Seeded fault: without this, the last block goes out short. */
	const uint32_t filled = round_up(count, port->block_bytes);

	__builtin_memset(bytes + count, SMLM_SLOT_ERASED_BYTE, filled - count);
	return (filled);
#else
	(void)port;
	(void)bytes;
	return (count);
#endif
}

/*
 * Writes count bytes, which are filled in place, at the transfer's end; on a
 * memory that needs it, erases first the unit that starts among them, of which
 * there is one at most.
 */
static bool
write_data(const smlm_loader_port_t *port, uint32_t have, uint8_t *bytes,
    uint32_t count)
{
	const uint32_t filled = fill_block(port, bytes, count);
	const uint32_t unit = round_up(have, port->unit_bytes);

	if (port->erase_first && unit < have + filled &&
	    !port->erase(port->context, port->unit_bytes + unit))
		return (false);
	return (port->write(port->context, port->unit_bytes + have, bytes,
	    filled));
}

/* Writes the header of the image that has come, in room of a full frame. */
static bool
write_header(const smlm_loader_port_t *port,
    const smlm_loader_transfer_t *transfer, uint8_t *room)
{
	smlm_slot_header_fields_t header = { .magic = SMLM_SLOT_MAGIC,
	    .format = SMLM_SLOT_FORMAT, .length = transfer->length };

	__builtin_memcpy(header.digest, transfer->digest, sizeof(header.digest));
	smlm_slot_put_header(room, &header);
	return (port->write(port->context, 0, room,
	    fill_block(port, room, SMLM_SLOT_HEADER_SIZE)));
}

/* ---- the frames --------------------------------------------------------- */

/* The rule by which the frame of this loader's command is refused, or 0. */
static smlm_slot_refusal_t
rule_against(const smlm_loader_port_t *port, const smlm_loader_transfer_t *t,
    const smlm_loader_line_t *frame)
{
	const uint32_t left = t->length - t->have;

	if (frame->kind == SMLM_SLOT_LOADER_LINE_BEGIN) {
#ifndef SMLM_LOADER_SEED_NO_CAPACITY
		/* Seeded fault: without this, an image runs past the slot. */
		if (frame->length > port->capacity)
			return (SMLM_SLOT_REFUSAL_TOO_LONG);
#endif
	} else if (frame->kind == SMLM_SLOT_LOADER_LINE_DATA) {
		if (!t->open)
			return (SMLM_SLOT_REFUSAL_NO_BEGIN);
		if (frame->offset != t->have || left == 0)
			return (SMLM_SLOT_REFUSAL_OFFSET);
		if (frame->bytes.count > left)
			return (SMLM_SLOT_REFUSAL_PAST_LENGTH);
		if (frame->bytes.count < left &&
		    frame->bytes.count % port->block_bytes != 0)
			return (SMLM_SLOT_REFUSAL_PART_BLOCK);
	} else if (frame->kind == SMLM_SLOT_LOADER_LINE_END) {
		if (!t->open)
			return (SMLM_SLOT_REFUSAL_NO_BEGIN);
#ifndef SMLM_LOADER_SEED_END_UNCOUNTED
		/* Seeded fault: without this, a header stands over a part. */
		if (left != 0)
			return (SMLM_SLOT_REFUSAL_INCOMPLETE);
#endif
	}
	return ((smlm_slot_refusal_t)0);
}

static void
leave(smlm_loader_t *l, smlm_slot_mark_kind_t kind, uint32_t number)
{
	l->left = true;
	smlm_restart_with_mark(&l->port->restart, kind, number);
}

/* A later answer takes the place of one that has not begun to go out. */
static void
refuse(smlm_loader_t *l, smlm_slot_refusal_t rule)
{
	l->due = (smlm_loader_answer_t){ .kind = SMLM_SLOT_LOADER_LINE_REFUSES,
	    .rule = rule };
}

static void
expect_next(smlm_loader_t *l)
{
	l->due = (smlm_loader_answer_t){ .kind = SMLM_SLOT_LOADER_LINE_EXPECTS,
	    .offset = l->transfer.have };
}

/* An erase or a write failed: the transfer is over. */
static void
memory_failed(smlm_loader_t *l)
{
#ifndef SMLM_LOADER_SEED_FAILURE_KEPT
	/* Seeded fault: without this, a transfer goes on over a failure. */
	l->transfer.open = false;
#endif
	refuse(l, SMLM_SLOT_REFUSAL_MEMORY);
}

/* Begin: the header goes, and the transfer opens over a slot of none. */
static bool
open_transfer(smlm_loader_t *l, const smlm_loader_line_t *frame)
{
	smlm_loader_transfer_t *t = &l->transfer;

	*t = (smlm_loader_transfer_t){ .length = frame->length };
	__builtin_memcpy(t->digest, frame->digest, sizeof(t->digest));
	t->open = erase_header(l->port);
	return (t->open);
}

/*
 * Carries out a frame that no rule refuses.  The bytes of a data frame are the
 * start of the line's room, which the header takes too.
 */
static void
serve(smlm_loader_t *l, const smlm_loader_line_t *frame)
{
	const smlm_loader_port_t *port = l->port;
	smlm_loader_transfer_t *t = &l->transfer;
	const uint32_t count = (uint32_t)frame->bytes.count;
	bool goes_on = true, works;

	if (frame->kind == SMLM_SLOT_LOADER_LINE_BEGIN) {
		works = open_transfer(l, frame);
	} else if (frame->kind == SMLM_SLOT_LOADER_LINE_DATA) {
		works = write_data(port, t->have, l->line, count);
		if (works)
			t->have += count;
	} else {
		goes_on = false;
		works = frame->kind == SMLM_SLOT_LOADER_LINE_END ?
		    write_header(port, t, l->line) : erase_header(port);
	}
	if (!works)
		memory_failed(l);
	else if (goes_on)
		expect_next(l);
	else
		leave(l, SMLM_SLOT_MARK_KIND_DONE, l->number);
}

/* Takes the line of length bytes that a newline ended. */
static void
take_line(smlm_loader_t *l, size_t length)
{
	smlm_loader_line_t line;
	smlm_slot_refusal_t rule;

	if (!smlm_loader_line_read(l->line, length, SMLM_SLOT_SIDE_TO_BOARD,
	    &line) || line.number == SMLM_SLOT_NO_NUMBER)
		return;
	if (line.kind == SMLM_SLOT_LOADER_LINE_REQUEST) {
		if (line.number != l->number)
			leave(l, SMLM_SLOT_MARK_KIND_LOAD, line.number);
		else
			l->due = (smlm_loader_answer_t){
			    .kind = SMLM_SLOT_LOADER_LINE_OPENING };
		return;
	}
	if (line.number != l->number)
		return;
	rule = rule_against(l->port, &l->transfer, &line);
	if (rule != 0)
		refuse(l, rule);
	else
		serve(l, &line);
}

/* Takes bytes up to a line's end; whether more may have come already. */
static bool
listen(smlm_loader_t *l)
{
	const smlm_loader_port_t *port = l->port;
	uint8_t byte;

	for (int i = 0; i < SMLM_LOADER_PASS_BYTES; i++) {
		if (!port->receive(port->context, &byte))
			return (false);
		if (byte == '\n') {
			const size_t length = l->length;

			l->length = 0;
			take_line(l, length);
			return (true);
		}
		if (l->length < sizeof(l->line))
			l->line[l->length++] = byte;
	}
	return (true);
}

/* ---- the loader's lines ------------------------------------------------- */

/*
 * Puts the answer that is due in the room of the line that goes out.  A newline
 * goes before the opening line, to end what an earlier start left of a line.
 */
static bool
make_line(smlm_loader_t *l)
{
	smlm_loader_line_t line = { .kind = l->due.kind, .number = l->number,
	    .offset = l->due.offset, .rule = l->due.rule };
	size_t before = 0, written;

	if (line.kind == SMLM_SLOT_LOADER_LINE_OPENING) {
		if (!smlm_loader_line_name_board(&line, l->port->identity))
			return (false);
		line.brought_by = l->number == SMLM_SLOT_NO_NUMBER ?
		    SMLM_SLOT_BROUGHT_BY_WATCHDOG :
		    SMLM_SLOT_BROUGHT_BY_REQUEST;
		l->out[before++] = '\n';
	}
	written = smlm_loader_line_write(&line, l->out + before,
	    sizeof(l->out) - before);
	l->saying = line.kind;
	l->said = 0;
	l->said_length = written == 0 ? 0 : before + written;
	l->due = (smlm_loader_answer_t){ 0 };
	return (written != 0);
}

/* Says what is due, as far as the console has room. */
static void
say(smlm_loader_t *l, uint64_t now)
{
	const smlm_loader_port_t *port = l->port;

	if (l->said == l->said_length && l->due.kind == 0 &&
	    now >= l->opening_at)
		l->due.kind = SMLM_SLOT_LOADER_LINE_OPENING;
	while (l->said < l->said_length ||
	    (l->due.kind != 0 && make_line(l))) {
		const size_t left = l->said_length - l->said;
		const size_t taken = port->send(port->context,
		    l->out + l->said, left);

		l->said += taken < left ? taken : left;
		if (l->said < l->said_length)
			return;
		if (l->saying == SMLM_SLOT_LOADER_LINE_OPENING)
			l->opening_at = now + SMLM_SLOT_REPORT_INTERVAL_MS;
	}
}

/* ---- the mode ----------------------------------------------------------- */

bool
smlm_loader_begin(smlm_loader_t *l, const smlm_loader_port_t *port,
    smlm_start_choice_t choice)
{
	const uint64_t now = port->now(port->context);

	*l = (smlm_loader_t){ .port = port, .number = choice.number,
	    .opening_at = now,
	    .deadline = choice.number == SMLM_SLOT_NO_NUMBER ? SMLM_NEVER :
	    now + SMLM_SLOT_LOAD_DEADLINE_MS };
	l->due.kind = SMLM_SLOT_LOADER_LINE_OPENING;
	return (choice.mode == SMLM_SLOT_START_MODE_LOAD && units_hold(port) &&
	    make_line(l));
}

uint64_t
smlm_loader_pass(smlm_loader_t *l)
{
	const smlm_loader_port_t *port = l->port;
	uint64_t now = port->now(port->context);
	bool more;

	if (l->left)
		return (SMLM_NEVER);
	if (now >= l->deadline) {
		l->left = true;
		port->restart.reset(port->restart.context);
		return (SMLM_NEVER);
	}
	more = listen(l);
	if (l->left)
		return (SMLM_NEVER);
	now = port->now(port->context);
	say(l, now);
	if (more)
		return (now);
	if (l->said < l->said_length)
		return (now + ROOM_MS);
	return (l->opening_at < l->deadline ? l->opening_at : l->deadline);
}

bool
smlm_loader_result_line(const char *identity, uint32_t number,
    char out[SMLM_SLOT_ANSWER_LINE_BYTES])
{
	smlm_loader_line_t line = { .kind = SMLM_SLOT_LOADER_LINE_RESULT,
	    .number = number };
	size_t length;

	if (!smlm_loader_line_name_board(&line, identity))
		return (false);
	length = smlm_loader_line_write(&line, (uint8_t *)out,
	    SMLM_SLOT_ANSWER_LINE_BYTES - 1);
	out[length] = '\0';
	return (length != 0);
}
