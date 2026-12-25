/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "loader_board.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "slot_header.h"

static void
breaks(loader_board_t *board, const char *rule)
{
	if (board->broken == NULL) {
		board->broken = rule;
		printf("broken: %s\n", rule);
	}
}

/* Counts an operation; false for the one that is to fail and say so. */
static bool
operates(loader_board_t *board)
{
	if (board->resets != 0)
		breaks(board, "an operation after the reset");
	board->operations++;
	if (board->fails > BOARD_NOTHING || board->fail_at == 0 ||
	    board->operations < board->fail_at ||
	    (board->operations > board->fail_at && !board->keeps_failing))
		return (true);
	board->failed = true;
	return (false);
}

/* How many bytes of an operation's take hold. */
static uint32_t
work_done(const loader_board_t *board, bool works, uint32_t count)
{
	if (works)
		return (count);
	return (board->fails == BOARD_HALF ? count / 2 : 0);
}

static bool
erased(const uint8_t *bytes, size_t count)
{
	for (size_t i = 0; i < count; i++)
		if (bytes[i] != SMLM_SLOT_ERASED_BYTE)
			return (false);
	return (true);
}

static bool
board_erase(void *context, uint32_t offset)
{
	loader_board_t *board = context;
	const bool works = operates(board);

	if (offset % BOARD_UNIT != 0 || offset >= BOARD_SLOT) {
		breaks(board, "an erase of no unit of the slot");
		return (false);
	}
	if (offset == 0 && board->operations == board->fail_at &&
	    board->fails == BOARD_UNSAID) {
		if (erased(board->slot, BOARD_UNIT))
			board->covered = 0;
		else
			board->failed = true;
		return (true);
	}
	memset(board->slot + offset, SMLM_SLOT_ERASED_BYTE,
	    work_done(board, works, BOARD_UNIT));
	if (offset == 0)
		board->covered = 0;
	return (works);
}

static void
check_header(loader_board_t *board, const uint8_t *bytes, uint32_t count)
{
	static uint8_t unit[BOARD_UNIT];
	smlm_slot_program_t program;

	memset(unit, SMLM_SLOT_ERASED_BYTE, sizeof(unit));
	memcpy(unit, bytes, count);
	board->headers++;
	if (smlm_slot_read_header(unit, sizeof(unit), BOARD_CAPACITY,
	    &program) != SMLM_SLOT_SLOT_STATE_PRESENT)
		breaks(board, "a header that is none");
	else if (board->covered < program.length ||
	    board->covered - program.length >= BOARD_BLOCK)
		breaks(board, "a header over a part of an image");
}

static bool
board_write(void *context, uint32_t offset, const uint8_t *bytes,
    uint32_t count)
{
	loader_board_t *board = context;
	const bool works = operates(board);

	if (count == 0 || offset % BOARD_BLOCK != 0 ||
	    count % BOARD_BLOCK != 0) {
		breaks(board, "a write that is not of whole blocks");
		return (false);
	}
	if (offset > BOARD_SLOT || count > BOARD_SLOT - offset) {
		breaks(board, "a write past the slot");
		return (false);
	}
	if (board->port.erase_first && !erased(board->slot + offset, count))
		breaks(board, "a write over bytes that are not erased");
	if (offset < BOARD_UNIT) {
		if (offset != 0 || count > BOARD_UNIT)
			breaks(board, "a write in the header's unit");
		else
			check_header(board, bytes, count);
	} else {
		if (!erased(board->slot, BOARD_UNIT))
			breaks(board, "an image's write under a header");
		if (offset - BOARD_UNIT != board->covered)
			breaks(board, "an image's write out of order");
		if (works)
			board->covered += count;
	}
	memcpy(board->slot + offset, bytes, work_done(board, works, count));
	return (works);
}

static bool
board_read(void *context, uint32_t offset, uint8_t *bytes, uint32_t count)
{
	loader_board_t *board = context;

	if (offset > BOARD_UNIT || count > BOARD_UNIT - offset) {
		breaks(board, "a read outside the header's unit");
		return (false);
	}
	if (board->fails == BOARD_READ && board->operations == board->fail_at) {
		board->failed = true;
		return (false);
	}
	memcpy(bytes, board->slot + offset, count);
	return (true);
}

static bool
board_receive(void *context, uint8_t *byte)
{
	loader_board_t *board = context;

	if (board->in_count == 0)
		return (false);
	*byte = *board->in++;
	board->in_count--;
	return (true);
}

static size_t
board_send(void *context, const uint8_t *bytes, size_t count)
{
	loader_board_t *board = context;
	const size_t left = sizeof(board->out) - board->out_count;

	if (count > board->room)
		count = board->room;
	if (count > left)
		count = left;
	memcpy(board->out + board->out_count, bytes, count);
	board->out_count += count;
	return (count);
}

static uint64_t
board_now(void *context)
{
	const loader_board_t *board = context;

	return (board->now);
}

static void
board_reset(void *context)
{
	loader_board_t *board = context;

	board->resets++;
}

void
board_begin(loader_board_t *board, bool erase_first)
{
	*board = (loader_board_t){ .slot = malloc(BOARD_SLOT),
	    .room = SIZE_MAX };
	if (board->slot == NULL)
		abort();
	memset(board->slot, SMLM_SLOT_ERASED_BYTE, BOARD_SLOT);
	board->port = (smlm_loader_port_t){
		.restart = { .mark = board->mark, .reset = board_reset,
		    .context = board },
		.identity = BOARD_IDENTITY, .unit_bytes = BOARD_UNIT,
		.block_bytes = BOARD_BLOCK, .capacity = BOARD_CAPACITY,
		.erase_first = erase_first, .erase = board_erase,
		.write = board_write, .read = board_read,
		.receive = board_receive, .send = board_send,
		.now = board_now, .context = board,
	};
}

void
board_end(loader_board_t *board)
{
	free(board->slot);
	board->slot = NULL;
}

void
board_give(loader_board_t *board, smlm_loader_t *loader, const uint8_t *bytes,
    size_t count)
{
	board->in = bytes;
	board->in_count = count;
	while (smlm_loader_pass(loader) == board->now)
		continue;
}
