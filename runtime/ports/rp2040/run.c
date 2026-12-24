/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The frame of a run on the console: the ready line, the runner's one start
 * line, and the result block that carries the start line's identifier.  A
 * restart comes back to the ready line, so a workload runs only after a
 * start line, once per start line.
 */

#include "run_line.h"

#include "rp2040.h"

/* The block being written: from the begin line to the end line. */
static struct {
	uint64_t execution;
	smlm_run_crc_t crc;
} block;

[[noreturn]] static void
wait_for_deadline(void)
{
	for (;;)
		smlm_rp2040_feed();
}

/*
 * Sends a line that was made, or resets: a run goes on with every line it
 * should have, or it has no result.
 */
static void
send(bool made, const smlm_run_text_t *text)
{
	if (!made)
		smlm_rp2040_force_reset();
	smlm_rp2040_console_write(text->bytes, text->length);
}

/* Sends a line of the block, which its checksum covers. */
static void
send_in_block(bool made, const smlm_run_text_t *text)
{
	block.crc = smlm_run_crc_add(block.crc, (const uint8_t *)text->bytes,
	    text->length);
	send(made, text);
}

[[noreturn]] static void
refuse(smlm_run_refusal_t why)
{
	smlm_run_text_t text;

	send(smlm_run_make_refused(&text, why), &text);
	wait_for_deadline();
}

/*
 * Waits for the runner's line.  The ready line is written at each opening of
 * the console, and bytes that arrived before it are dropped: a program that
 * opened the console earlier and wrote nothing costs the runner nothing.
 * Whatever is written after the ready line is taken as the runner's line.
 */
static void
take_line(uint32_t build, uint32_t reason,
    uint8_t line[static SMLM_RUN_RUNNER_LINE_BYTES])
{
	bool ready = false;

	do {
		smlm_rp2040_feed();
		if (!smlm_rp2040_console_opened()) {
			ready = false;
		} else if (!ready) {
			smlm_run_text_t text;

			smlm_rp2040_console_discard();
			/*
			 * No watchdog outlives a reset here, since startup
			 * stops and rearms it; the runner loads no token.
			 */
			send(smlm_run_make_ready(&text, build, reason, false,
			    SMLM_RUN_TOKEN_PLACEHOLDER), &text);
			ready = true;
		}
	} while (!ready || !smlm_rp2040_console_read(line));
}

void
smlm_rp2040_run_begin(uint32_t build)
{
	const uint32_t reason = smlm_rp2040_witness.reason;
	uint8_t line[SMLM_RUN_RUNNER_LINE_BYTES];
	smlm_run_taken_t taken;
	smlm_run_text_t text;

	take_line(build, reason, line);
	taken = smlm_run_take(line);
	if (!taken.accepted)
		refuse(taken.why);
	if (taken.kind != SMLM_RUN_LINE_KIND_START)
		refuse(SMLM_RUN_REFUSAL_FORM);
	block.execution = taken.value;
	block.crc = smlm_run_crc_begin();
	send_in_block(smlm_run_make_begin(&text, build, block.execution,
	    reason), &text);
}

void
smlm_rp2040_run_out(const char *message)
{
	smlm_run_text_t text;

	send_in_block(smlm_run_make_out(&text, message), &text);
}

void
smlm_rp2040_run_trace(const uint8_t *record, size_t count)
{
	smlm_run_text_t text;

	send_in_block(smlm_run_make_trace(&text, record, count), &text);
}

void
smlm_rp2040_run_end(smlm_run_result_t result, uint32_t status)
{
	smlm_run_text_t text;

	send(smlm_run_make_end(&text, block.execution, result, status,
	    block.crc), &text);
}
