/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The run's frame of a test firmware: the ready line, the one line a boot
 * takes from its runner, and the result block.
 *
 * The ready line carries the HP subsystem's reset status word, as this
 * boot read and then cleared it, and the load token from the image's
 * field.  The console starts with an empty receiver before the ready line,
 * so no byte an earlier boot left is read as part of the line.  A newline
 * goes out first: the transmit pin is low from a cold boot until the console
 * drives it, which the board's USB bridge hands the runner as a zero byte,
 * and the newline keeps that byte off the ready line.  The runner's line
 * is untrusted: the receive (receive.h) takes it into a buffer of its own,
 * bounded in length and time, and the run format's reader checks its form
 * and CRC-32.  The serial peer has one choice, to start the one test this
 * firmware links under an identifier that names the run and nothing else;
 * every other line is refused with its word and the boot takes no other.
 * The trace enable is set only after the start line, which the runner
 * sends once every debugger process has exited, since a debugger's exit
 * turns it off.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "fault.h"
#include "uart4.h"

/* The HP subsystem's reset status word, cleared by writing its set bits. */
#define	RTSS_HP_RESET	(*(volatile uint32_t *)(uintptr_t)0x1a604004u)

static_assert(SMLM_ALIF_HP_RECEIVE_TICKS < (1u << 31),
    "the bound is under half a period");

/*
 * Named into .data because its value as built is zero: in .bss it would have
 * no place in the load image, and startup would clear it.
 */
[[gnu::section(".data.smlm_alif_hp_load_token")]]
uint64_t smlm_alif_hp_load_token = SMLM_RUN_TOKEN_PLACEHOLDER;

/*
 * How far the boot has come, for the fault record, which has no argument: the
 * console programmed, a line partway out, and the run whose block is open,
 * null while none is.  Startup clears it before it touches a device, ahead
 * of the zeroed data, so a fault in startup finds no earlier life's.
 */
[[gnu::section(".noinit")]] static struct {
	bool			console;
	bool			sending;
	smlm_alif_hp_run_t	*open;
} reached;

void
smlm_alif_hp_run_none(void)
{
	reached.console = false;
	reached.sending = false;
	reached.open = NULL;
}

void
smlm_alif_hp_run_resume(smlm_alif_hp_run_t *run)
{
	smlm_alif_hp_console_init();
	reached.console = true;
	reached.open = run;
}

[[noreturn]] static void
wait_for_good(void)
{
	for (;;)
		__WFI();
}

/* Sends a line the writer made; waits for good when it cannot. */
static void
send(bool made, const smlm_run_text_t *text)
{
	reached.sending = true;
	if (!made || !smlm_alif_hp_console_write(text->bytes, text->length))
		wait_for_good();
	reached.sending = false;
}

/* Sends a line of the open block, adding it to the block's CRC-32. */
static void
send_in_block(smlm_alif_hp_run_t *run, bool made, const smlm_run_text_t *text)
{
	send(made, text);
	run->block = smlm_run_crc_add(run->block, (const uint8_t *)text->bytes,
	    text->length);
}

/* Refuses the runner's line; the boot takes no other. */
[[noreturn]] static void
refuse(smlm_run_refusal_t why)
{
	smlm_run_text_t text;

	send(smlm_run_make_refused(&text, why), &text);
	wait_for_good();
}

/*
 * The counter bounds the console's waits and the runner's line, so nothing
 * is taken when it stands still.  This line fits the empty transmit FIFO
 * whole, so sending it takes no wait.
 */
[[noreturn]] static void
report_standing_counter(void)
{
	static const char line[] = "\nout the counter stands still\n";

	static_assert(sizeof line - 1 <= UART4_FIFO_BYTES);
	(void)smlm_alif_hp_console_write(line, sizeof line - 1);
	wait_for_good();
}

static uint32_t
reset_status_take(void)
{
	uint32_t reasons = RTSS_HP_RESET;

	RTSS_HP_RESET = reasons;
	__DSB();
	return (reasons);
}

void
smlm_alif_hp_run_begin(smlm_alif_hp_run_t *run, uint32_t build)
{
	uint32_t reasons = reset_status_take();
	smlm_alif_hp_receive_t receive = smlm_alif_hp_receive_begin();
	smlm_alif_hp_received_t received;
	smlm_run_text_t text;

	smlm_alif_hp_console_init();
	if (!smlm_alif_hp_counter_advances())
		report_standing_counter();
	reached.console = true;
	/* Ends what the bridge read from the pin before it was driven. */
	if (!smlm_alif_hp_console_write("\n", 1))
		wait_for_good();
	/* No test firmware starts the watchdog. */
	send(smlm_run_make_ready(&text, build, reasons, false,
	    smlm_alif_hp_load_token), &text);

	/* The runner's deadline, not the firmware, bounds the first byte. */
	do
		received = smlm_alif_hp_receive_step(&receive,
		    smlm_alif_hp_console_poll(), SMLM_ALIF_HP_RECEIVE_TICKS);
	while (!received.over);
	if (!received.taken.accepted)
		refuse(received.taken.why);
	if (received.taken.kind != SMLM_RUN_LINE_KIND_START)
		refuse(SMLM_RUN_REFUSAL_FORM);

	DCB->DEMCR |= DCB_DEMCR_TRCENA_Msk;
	*run = (smlm_alif_hp_run_t){ .execution = received.taken.value,
	    .block = smlm_run_crc_begin() };
	send_in_block(run, smlm_run_make_begin(&text, build, run->execution,
	    reasons), &text);
	reached.open = run;
}

void
smlm_alif_hp_run_out(smlm_alif_hp_run_t *run, const char *message)
{
	smlm_run_text_t text;

	send_in_block(run, smlm_run_make_out(&text, message), &text);
}

bool
smlm_alif_hp_run_trace(smlm_alif_hp_run_t *run, const uint8_t *record,
    size_t count)
{
	smlm_run_text_t text;

	if (!smlm_run_make_trace(&text, record, count))
		return (false);
	send_in_block(run, true, &text);
	return (true);
}

void
smlm_alif_hp_run_end(smlm_alif_hp_run_t *run, smlm_run_result_t result,
    uint32_t status)
{
	smlm_run_text_t text;

	reached.open = NULL;
	send(smlm_run_make_end(&text, run->execution, result, status,
	    run->block), &text);
	wait_for_good();
}

/*
 * A line the fault interrupted is not in the block's CRC-32, and nor is the
 * newline that ends it here, so the block then gives no result.  A console
 * not yet programmed can carry no record.
 */
void
smlm_fault_begin(void)
{
	if (!reached.console)
		wait_for_good();
	if (reached.sending)
		(void)smlm_alif_hp_console_write("\n", 1);
}

/* Before the block is open the record is evidence, and gives no result. */
void
smlm_fault_say(const char *line)
{
	smlm_alif_hp_run_t none = { 0 };

	smlm_alif_hp_run_out(reached.open != NULL ? reached.open : &none, line);
}

void
smlm_fault_end(void)
{
	if (reached.open == NULL)
		wait_for_good();
	smlm_alif_hp_run_end(reached.open, SMLM_RUN_RESULT_FAULTED, 0);
}
