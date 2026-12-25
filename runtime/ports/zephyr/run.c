/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The run format on the Zephyr port's console: the frame of a run, its lines
 * and the record of a fatal error.
 *
 * The runner's line is untrusted: the run format's reader checks its form and
 * its CRC-32, and it gives the serial peer two choices, to reset the device
 * or to start the one test that the firmware links.  The open block is
 * ordinary memory of one boot, so nothing the line said reaches a later one.
 * The engine thread writes every line but the fault record's, and that one
 * comes when nothing else runs any more.  A fault that cuts off a line within
 * the one byte between its sending and its count leaves a checksum that is
 * wrong, and the run no result.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "run_line.h"

#include "smlm_zephyr.h"
#include "smlm_zephyr_run.h"

/*
 * The block that a start line opened, and whether a line is on its way, which
 * a fault can cut off.
 */
static struct {
	bool		open;
	bool		mid_line;
	uint64_t	execution;
	smlm_run_crc_t	crc;
} smlm_zephyr_run;

/*
 * Every byte sent while the block is open is the block's, and is counted once
 * it is sent, since a fault can cut a line off at any byte.
 */
static void
put(const char *bytes, size_t length)
{
	for (size_t i = 0; i < length; i++) {
		smlm_zephyr_put(bytes[i]);
		if (smlm_zephyr_run.open)
			smlm_zephyr_run.crc = smlm_run_crc_add(
			    smlm_zephyr_run.crc, (const uint8_t *)&bytes[i], 1);
	}
}

/* Sends a line the format's writer made; one it did not make is not sent. */
static void
send(bool made, const smlm_run_text_t *text)
{
	if (!made)
		return;
	smlm_zephyr_run.mid_line = true;
	put(text->bytes, text->length);
	smlm_zephyr_run.mid_line = false;
}

void
smlm_zephyr_run_say(const char *line)
{
	smlm_run_text_t text;

	send(smlm_run_make_out(&text, line), &text);
}

bool
smlm_zephyr_run_trace(const uint8_t *record, size_t count)
{
	smlm_run_text_t text;
	bool made = smlm_run_make_trace(&text, record, count);

	send(made, &text);
	return (made);
}

/* The end line, which its own block no longer covers. */
static void
end_block(smlm_run_result_t result, uint32_t status)
{
	smlm_run_text_t text;

	if (!smlm_zephyr_run.open)
		return;
	smlm_zephyr_run.open = false;
	send(smlm_run_make_end(&text, smlm_zephyr_run.execution, result,
	    status, smlm_zephyr_run.crc), &text);
}

[[noreturn]] static void
refuse(smlm_run_refusal_t why)
{
	smlm_run_text_t text;

	send(smlm_run_make_refused(&text, why), &text);
	smlm_zephyr_wait_for_good();
}

/* Acknowledges the reset only when the board is ready for one. */
[[noreturn]] static void
reset(uint64_t value)
{
	smlm_run_text_t text;

	if (!smlm_zephyr_board_reset_ready()) {
		smlm_zephyr_run_say("reset refused by the board");
		smlm_zephyr_wait_for_good();
	}
	send(smlm_run_make_ack(&text, value), &text);
	smlm_zephyr_drain();
	smlm_zephyr_reset_now();
}

void
smlm_zephyr_run_begin(uint32_t build)
{
	uint8_t line[SMLM_RUN_RUNNER_LINE_BYTES];
	smlm_zephyr_boot_t boot = smlm_zephyr_board_boot();
	smlm_run_taken_t taken;
	smlm_run_text_t text;

	smlm_zephyr_discard();
	/*
	 * The probe's reset can cut off a line of the boot before: the probe
	 * holds the core for it, and a radio that this makes late ends in the
	 * record of a fault.
	 */
	put("\n", 1);
	send(smlm_run_make_ready(&text, build, boot.reset_reasons,
	    boot.watchdog_running, SMLM_RUN_TOKEN_PLACEHOLDER), &text);
	smlm_zephyr_get(line, sizeof(line));
	taken = smlm_run_take(line);
	if (!taken.accepted)
		refuse(taken.why);
	if (taken.kind == SMLM_RUN_LINE_KIND_RESET)
		reset(taken.value);
	/* The reader takes no other kind; a table that grew one is refused. */
	if (taken.kind != SMLM_RUN_LINE_KIND_START)
		refuse(SMLM_RUN_REFUSAL_FORM);
	if (boot.watchdog_running)
		refuse(SMLM_RUN_REFUSAL_WATCHDOG);
	smlm_zephyr_run.execution = taken.value;
	smlm_zephyr_run.crc = smlm_run_crc_begin();
	smlm_zephyr_run.open = true;
	send(smlm_run_make_begin(&text, build, taken.value,
	    boot.reset_reasons), &text);
}

void
smlm_zephyr_run_end(smlm_run_result_t result, uint32_t status)
{
	end_block(result, status);
	smlm_zephyr_wait_for_good();
}

/* A name too long for the line is cut. */
void
smlm_zephyr_run_value(const char *name, uint32_t value)
{
	static const char digits[] = "0123456789abcdef";
	char text[48];
	size_t at = 0;

	for (const char *c = name; *c != '\0' && at < sizeof(text) - 10; c++)
		text[at++] = *c;
	text[at++] = ' ';
	for (int shift = 28; shift >= 0; shift -= 4)
		text[at++] = digits[(value >> shift) & 0xfu];
	text[at] = '\0';
	smlm_zephyr_run_say(text);
}

/*
 * The kernel hands its hook no exception number and no security fault status,
 * so the record says that they are missing.  An address register's bytes are
 * meaningful only while its valid bit, 7 of its fault's status byte, is set.
 */
void
smlm_zephyr_fault_record(const smlm_zephyr_fault_t *fault)
{
	/* A line that the fault cut off is ended, as part of its block. */
	if (smlm_zephyr_run.mid_line)
		put("\n", 1);
	smlm_zephyr_run_value("fault reason", fault->reason);
	smlm_zephyr_run_say("fault exception missing");
	smlm_zephyr_run_say("fault sfsr missing");
	if (fault->status) {
		smlm_zephyr_run_value("fault cfsr", fault->cfsr);
		smlm_zephyr_run_value("fault hfsr", fault->hfsr);
		if ((fault->cfsr & 1u << 7) != 0)
			smlm_zephyr_run_value("fault mmfar", fault->mmfar);
		if ((fault->cfsr & 1u << 15) != 0)
			smlm_zephyr_run_value("fault bfar", fault->bfar);
	} else {
		smlm_zephyr_run_say("fault status missing");
	}
	if (fault->frame) {
		smlm_zephyr_run_value("fault pc", fault->pc);
		smlm_zephyr_run_value("fault lr", fault->lr);
		smlm_zephyr_run_value("fault xpsr", fault->xpsr);
	} else {
		smlm_zephyr_run_say("fault frame missing");
	}
	end_block(SMLM_RUN_RESULT_FAULTED, 0);
	smlm_zephyr_drain();
}
