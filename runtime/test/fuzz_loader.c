/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "fuzz_loader.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "loader_board.h"
#include "loader_line.h"
#include "run_line.h"

/* The most bytes of an input that are read. */
#define INPUT_BYTES	8192

/*
 * Makes the check of the line of count bytes right, where it has a tag and room
 * for a check behind it.
 */
static void
repair(uint8_t *line, size_t count)
{
	const uint8_t *space = memchr(line, ' ', count);
	const size_t tag = space == NULL ? count : (size_t)(space - line);
	smlm_run_crc_t crc = smlm_run_crc_begin();
	char digits[9];

	if (count < tag + 9)
		return;
	crc = smlm_run_crc_add(crc, line, tag);
	crc = smlm_run_crc_add(crc, line + tag + 9, count - tag - 9);
	(void)snprintf(digits, sizeof(digits), "%08x", smlm_run_crc_end(crc));
	memcpy(line + tag + 1, digits, 8);
}

static void
repair_lines(uint8_t *bytes, size_t size)
{
	for (size_t start = 0, i = 0; i < size; i++)
		if (bytes[i] == '\n') {
			repair(bytes + start, i - start);
			start = i + 1;
		}
}

/*
 * After the reset of a loader of this number, the mark is that of its command,
 * carried out, or that of another one, asked for.
 */
static void
check_mark(loader_board_t *board, uint32_t number)
{
	const smlm_start_choice_t choice = smlm_restart_choose(
	    &board->port.restart, (smlm_reset_record_t){ .software = true });

	if (choice.number == SMLM_SLOT_NO_NUMBER ||
	    (choice.mode == SMLM_SLOT_START_MODE_NORMAL) !=
	    (choice.number == number))
		abort();
}

/* Every line that a loader says is one of its lines, and carries its number. */
static void
check_said(const loader_board_t *board, uint32_t number)
{
	uint8_t line[SMLM_SLOT_ANSWER_LINE_BYTES];
	smlm_loader_line_t said;
	size_t length = 0;

	for (size_t i = 0; i < board->out_count; i++) {
		if (board->out[i] != '\n') {
			if (length == sizeof(line))
				abort();
			line[length++] = board->out[i];
			continue;
		}
		if (length != 0 && (!smlm_loader_line_read(line, length,
		    SMLM_SLOT_SIDE_TO_HOST, &said) || said.number != number))
			abort();
		length = 0;
	}
}

static void
fuzz_loader(uint8_t flags, const uint8_t *bytes, size_t size)
{
	const uint32_t number = (flags & SMLM_FUZZ_LOADER_UNASKED) != 0 ?
	    SMLM_SLOT_NO_NUMBER : SMLM_FUZZ_LOADER_NUMBER;
	loader_board_t board;
	smlm_loader_t loader;
	const uint8_t *end;
	size_t count;

	board_begin(&board, (flags & SMLM_FUZZ_LOADER_ERASE_FIRST) != 0);
	board.fail_at = flags >> SMLM_FUZZ_LOADER_FAIL_SHIFT;
	if (!smlm_loader_begin(&loader, &board.port, (smlm_start_choice_t){
	    .mode = SMLM_SLOT_START_MODE_LOAD, .number = number }))
		abort();
	while (size != 0 && board.resets == 0) {
		end = memchr(bytes, '\n', size);
		count = end == NULL ? size : (size_t)(end - bytes) + 1;
		board.out_count = 0;
		board_give(&board, &loader, bytes, count);
		check_said(&board, number);
		bytes += count;
		size -= count;
	}
	if (board.broken != NULL || board.resets > 1 ||
	    (number == SMLM_SLOT_NO_NUMBER && board.operations != 0))
		abort();
	if (board.headers != 0 && board.resets == 0 && board.fail_at == 0)
		abort();
	if (board.resets != 0)
		check_mark(&board, number);
	board_end(&board);
}

/* The normal mode leaves on a request alone, whose bytes end where it left. */
static void
fuzz_request(const uint8_t *bytes, size_t size)
{
	uint8_t text[SMLM_SLOT_REQUEST_LINE_BYTES];
	smlm_loader_line_t request = {
	    .kind = SMLM_SLOT_LOADER_LINE_REQUEST };
	smlm_request_reader_t reader;
	smlm_start_choice_t choice;
	loader_board_t board;
	size_t length;

	board_begin(&board, false);
	smlm_request_reader_begin(&reader, &board.port.restart,
	    SMLM_FUZZ_LOADER_NUMBER);
	for (size_t i = 0; i < size && board.resets == 0; i++) {
		smlm_request_reader_take(&reader, bytes + i, 1);
		if (board.resets == 0)
			continue;
		choice = smlm_restart_choose(&board.port.restart,
		    (smlm_reset_record_t){ .software = true });
		request.number = choice.number;
		length = smlm_loader_line_write(&request, text, sizeof(text));
		if (choice.mode != SMLM_SLOT_START_MODE_LOAD ||
		    choice.number == SMLM_FUZZ_LOADER_NUMBER || length == 0 ||
		    length > i + 1 ||
		    memcmp(bytes + i + 1 - length, text, length) != 0)
			abort();
	}
	if (board.operations != 0)
		abort();
	board_end(&board);
}

/* A line that is read has one spelling: written again, it is the same bytes. */
static void
fuzz_line(const uint8_t *bytes, size_t size, smlm_slot_side_t side)
{
	uint8_t line[SMLM_SLOT_FRAME_LINE_BYTES], text[sizeof(line)];
	smlm_loader_line_t read;

	if (size >= sizeof(line))
		return;
	memcpy(line, bytes, size);
	if (!smlm_loader_line_read(line, size, side, &read))
		return;
	if (smlm_loader_line_write(&read, text, sizeof(text)) != size + 1 ||
	    memcmp(text, bytes, size) != 0)
		abort();
}

void
smlm_fuzz_loader(const uint8_t *data, size_t size)
{
	static uint8_t bytes[INPUT_BYTES];

	if (size == 0 || size > INPUT_BYTES)
		return;
	memcpy(bytes, data + 1, size - 1);
	/* The input's last line has its newline already or is not whole. */
	if ((data[0] & SMLM_FUZZ_LOADER_REPAIR) != 0)
		repair_lines(bytes, size - 1);
	switch (data[0] & 3) {
	case SMLM_FUZZ_LOADER_LOADER:
		fuzz_loader(data[0], bytes, size - 1);
		return;
	case SMLM_FUZZ_LOADER_REQUEST:
		fuzz_request(bytes, size - 1);
		return;
	default:
		if ((data[0] & SMLM_FUZZ_LOADER_REPAIR) != 0)
			repair(bytes, size - 1);
		fuzz_line(bytes, size - 1, (data[0] & 3) ==
		    SMLM_FUZZ_LOADER_LINE ? SMLM_SLOT_SIDE_TO_BOARD :
		    SMLM_SLOT_SIDE_TO_HOST);
	}
}

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_fuzz_loader(data, size);
	return (0);
}
