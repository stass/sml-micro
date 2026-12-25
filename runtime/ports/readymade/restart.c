/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "restart.h"
#include "load.h"
#include "loader_line.h"
#include "run_line.h"

static_assert(SMLM_SLOT_MARK_KIND_SIZE == sizeof(uint32_t));
static_assert(SMLM_SLOT_MARK_NUMBER_SIZE == sizeof(uint32_t));
static_assert(SMLM_SLOT_MARK_CHECK_SIZE == sizeof(uint32_t));

/* ---- the mark ----------------------------------------------------------- */

static uint32_t
mark_check(const uint8_t *mark)
{
	return (smlm_run_crc_end(smlm_run_crc_add(smlm_run_crc_begin(), mark,
	    SMLM_SLOT_MARK_CHECK_OFFSET)));
}

/* The kind of the mark that stands there, and its number, or 0 for none. */
static smlm_slot_mark_kind_t
read_mark(const uint8_t *mark, uint32_t *number)
{
	const uint32_t kind = smlm_load_le(mark + SMLM_SLOT_MARK_KIND_OFFSET,
	    sizeof(kind));
	smlm_slot_mark_kind_info_t info;

	*number = smlm_load_le(mark + SMLM_SLOT_MARK_NUMBER_OFFSET,
	    sizeof(*number));
	if (smlm_load_le(mark + SMLM_SLOT_MARK_CHECK_OFFSET,
	    sizeof(uint32_t)) != mark_check(mark) ||
	    !smlm_slot_mark_kind_lookup(kind, &info) ||
	    *number == SMLM_SLOT_NO_NUMBER)
		return ((smlm_slot_mark_kind_t)0);
	return ((smlm_slot_mark_kind_t)kind);
}

void
smlm_restart_with_mark(const smlm_restart_t *restart,
    smlm_slot_mark_kind_t kind, uint32_t number)
{
	smlm_slot_mark_fields_t mark = { .kind = (uint32_t)kind,
	    .number = number };

	smlm_slot_put_mark(restart->mark, &mark);
	mark.check = mark_check(restart->mark);
	smlm_slot_put_mark(restart->mark, &mark);
	restart->reset(restart->context);
}

/* ---- the start ---------------------------------------------------------- */

/*
 * The one reason that a start goes by.  A loss of power and a hand at the reset
 * pin come first, since either ends what was under way; software counts only
 * alone.  A record without a reason is a loss of power.
 */
static smlm_slot_reset_reason_t
reason_of(smlm_reset_record_t record)
{
	if (record.power)
		return (SMLM_SLOT_RESET_REASON_POWER);
	if (record.pin)
		return (SMLM_SLOT_RESET_REASON_HAND);
	if (record.watchdog)
		return (SMLM_SLOT_RESET_REASON_WATCHDOG);
	if (record.other)
		return (SMLM_SLOT_RESET_REASON_OTHER);
	return (record.software ? SMLM_SLOT_RESET_REASON_SOFTWARE :
	    SMLM_SLOT_RESET_REASON_POWER);
}

static smlm_start_choice_t
choose(smlm_slot_reset_reason_t reason, smlm_slot_mark_kind_t mark,
    uint32_t number)
{
#ifndef SMLM_RESTART_SEED_ANY_RESET
	/* Seeded fault: without this, any reset finds the mark. */
	if (reason != SMLM_SLOT_RESET_REASON_SOFTWARE)
		mark = (smlm_slot_mark_kind_t)0;
#endif
	switch (mark) {
	case SMLM_SLOT_MARK_KIND_LOAD:
		return ((smlm_start_choice_t){
		    .mode = SMLM_SLOT_START_MODE_LOAD, .number = number });
	case SMLM_SLOT_MARK_KIND_DONE:
		return ((smlm_start_choice_t){
		    .mode = SMLM_SLOT_START_MODE_NORMAL, .number = number });
	}
	return ((smlm_start_choice_t){
	    .mode = reason == SMLM_SLOT_RESET_REASON_WATCHDOG ?
	    SMLM_SLOT_START_MODE_LOAD : SMLM_SLOT_START_MODE_NORMAL,
	    .number = SMLM_SLOT_NO_NUMBER });
}

smlm_start_choice_t
smlm_restart_choose(const smlm_restart_t *restart, smlm_reset_record_t record)
{
	uint32_t number;
	const smlm_slot_mark_kind_t mark = read_mark(restart->mark, &number);

	__builtin_memset(restart->mark, 0, SMLM_SLOT_MARK_SIZE);
	return (choose(reason_of(record), mark, number));
}

/* ---- the request -------------------------------------------------------- */

void
smlm_request_reader_begin(smlm_request_reader_t *reader,
    const smlm_restart_t *restart, uint32_t number)
{
	*reader = (smlm_request_reader_t){ .restart = restart,
	    .number = number };
}

/*
 * The number of the request that the length bytes of the line are, if it is
 * another command's than this start's, or 0.
 */
static uint32_t
asks_for(smlm_request_reader_t *reader, size_t length)
{
	smlm_loader_line_t line;

	if (!smlm_loader_line_read(reader->line, length,
	    SMLM_SLOT_SIDE_TO_BOARD, &line) ||
	    line.kind != SMLM_SLOT_LOADER_LINE_REQUEST ||
	    line.number == reader->number)
		return (SMLM_SLOT_NO_NUMBER);
	return (line.number);
}

void
smlm_request_reader_take(smlm_request_reader_t *reader, const uint8_t *bytes,
    size_t count)
{
	for (size_t i = 0; i < count && !reader->left; i++) {
		uint32_t number;

		if (bytes[i] != '\n') {
			if (reader->length < sizeof(reader->line))
				reader->line[reader->length++] = bytes[i];
			continue;
		}
		number = asks_for(reader, reader->length);
		reader->length = 0;
		if (number != SMLM_SLOT_NO_NUMBER) {
			reader->left = true;
			smlm_restart_with_mark(reader->restart,
			    SMLM_SLOT_MARK_KIND_LOAD, number);
		}
	}
}
