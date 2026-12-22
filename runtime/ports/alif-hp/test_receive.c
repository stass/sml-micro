/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The receive of the runner's line (receive.h) on the host: the run frame's
 * line cases against the decision, with polls a byte time apart as a
 * runner at 115200 baud sends them.  A whole start line in time is
 * accepted, also across the counter's wrap and after a long wait for its
 * first byte, and so is one that takes exactly the bound; a line one tick
 * past the bound, a line that stops partway with its remainder sent after
 * the bound, a wrong CRC-32, a framing error, stale bytes ahead of the line
 * and a second line in the same boot are each refused with their word or
 * never read.  Built also with two seeds, each of which fails a case: a
 * receive with no time bound completes the split line, and one that skips
 * the line's check accepts the wrong CRC-32.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "alif_hp_port.h"
#include "fuzz_run_line.h"

enum { LINE_BYTES = SMLM_RUN_RUNNER_LINE_BYTES };

/* The firmware's own figures: a byte's time, and the receive's bound. */
#define	BYTE_TICKS	SMLM_ALIF_HP_BYTE_TICKS
#define	BOUND		SMLM_ALIF_HP_RECEIVE_TICKS
#define	EXECUTION	0x0123456789abcdefu

static int failures;

/* A runner: the counter now, and the receive it feeds. */
typedef struct {
	uint32_t			now;
	smlm_alif_hp_receive_t		receive;
	smlm_alif_hp_received_t		last;
	bool				ended;	/* a step said over */
} runner_t;

static runner_t
runner_at(uint32_t now)
{
	return ((runner_t){ .now = now,
	    .receive = smlm_alif_hp_receive_begin() });
}

static void
poll(runner_t *r, uint32_t advance, bool ready, uint8_t byte, bool fault)
{
	smlm_alif_hp_received_t got;

	r->now += advance;
	got = smlm_alif_hp_receive_step(&r->receive, (smlm_alif_hp_poll_t){
	    .now = r->now, .ready = ready, .byte = byte, .fault = fault },
	    BOUND);
	if (!r->ended)
		r->last = got;
	r->ended |= got.over;
}

/* Sends bytes [from, to) of line, a byte time apart. */
static void
send(runner_t *r, const uint8_t *line, size_t from, size_t to)
{
	for (size_t i = from; i < to; i++)
		poll(r, BYTE_TICKS, true, line[i], false);
}

static void
start_line(uint8_t line[static LINE_BYTES])
{
	if (!smlm_fuzz_run_line_encode(SMLM_RUN_LINE_KIND_START, EXECUTION,
	    line)) {
		printf("test_receive: no start line was encoded\n");
		failures++;
	}
}

static void
expect_accepted(const char *name, const runner_t *r)
{
	if (!r->ended || !r->last.over || !r->last.taken.accepted ||
	    r->last.taken.kind != SMLM_RUN_LINE_KIND_START ||
	    r->last.taken.value != EXECUTION) {
		printf("test_receive: %s: the start line was not accepted\n",
		    name);
		failures++;
	}
}

static void
expect_refused(const char *name, const runner_t *r, smlm_run_refusal_t why)
{
	if (!r->ended || r->last.taken.accepted || r->last.taken.why != why) {
		printf("test_receive: %s: not refused with %s\n", name,
		    why == SMLM_RUN_REFUSAL_FORM ? "form" : "checksum");
		failures++;
	}
}

static void
test_in_time(void)
{
	uint8_t line[LINE_BYTES];
	runner_t r = runner_at(1000);

	start_line(line);
	send(&r, line, 0, LINE_BYTES);
	expect_accepted("in time", &r);

	/* Across the wrap, with the first byte just below it. */
	r = runner_at(UINT32_MAX - 3 * BYTE_TICKS);
	send(&r, line, 0, LINE_BYTES);
	expect_accepted("across the wrap", &r);

	/* A wait of three periods before the first byte has no bound. */
	r = runner_at(0);
	for (int i = 0; i < 12; i++)
		poll(&r, 1u << 30, false, 0, false);
	send(&r, line, 0, LINE_BYTES);
	expect_accepted("after a long wait", &r);
}

static void
test_bound(void)
{
	uint8_t line[LINE_BYTES];
	runner_t r = runner_at(5);

	start_line(line);
	/* The last byte exactly the bound after the first. */
	send(&r, line, 0, LINE_BYTES - 1);
	poll(&r, BOUND - (LINE_BYTES - 2) * BYTE_TICKS, true,
	    line[LINE_BYTES - 1], false);
	expect_accepted("at the bound", &r);

	r = runner_at(5);
	send(&r, line, 0, LINE_BYTES - 1);
	poll(&r, BOUND - (LINE_BYTES - 2) * BYTE_TICKS + 1, true,
	    line[LINE_BYTES - 1], false);
	expect_refused("a tick past the bound", &r, SMLM_RUN_REFUSAL_FORM);
}

static void
test_split(void)
{
	uint8_t line[LINE_BYTES];
	runner_t r = runner_at(77);

	start_line(line);
	send(&r, line, 0, LINE_BYTES / 2);
	/* The receiver is idle past the bound; then the remainder comes. */
	poll(&r, BOUND, false, 0, false);
	send(&r, line, LINE_BYTES / 2, LINE_BYTES);
	expect_refused("split line", &r, SMLM_RUN_REFUSAL_FORM);
}

static void
test_checksum(void)
{
	uint8_t line[LINE_BYTES];
	runner_t r = runner_at(0);
	size_t digit = LINE_BYTES - 2;	/* the checksum's last digit */

	start_line(line);
	line[digit] = line[digit] == '0' ? '1' : '0';
	send(&r, line, 0, LINE_BYTES);
	expect_refused("wrong checksum", &r, SMLM_RUN_REFUSAL_CHECKSUM);
}

static void
test_framing(void)
{
	uint8_t line[LINE_BYTES];
	runner_t r = runner_at(0);

	start_line(line);
	send(&r, line, 0, 10);
	poll(&r, BYTE_TICKS, true, line[10], true);
	send(&r, line, 11, LINE_BYTES);
	expect_refused("framing error", &r, SMLM_RUN_REFUSAL_FORM);
}

static void
test_stale(void)
{
	uint8_t line[LINE_BYTES];
	runner_t r = runner_at(0);

	start_line(line);
	poll(&r, BYTE_TICKS, true, 'x', false);
	send(&r, line, 0, LINE_BYTES);
	expect_refused("stale byte", &r, SMLM_RUN_REFUSAL_FORM);
}

static void
test_second_line(void)
{
	uint8_t line[LINE_BYTES];
	runner_t r = runner_at(0);

	start_line(line);
	send(&r, line, 0, LINE_BYTES);
	expect_accepted("first line", &r);
	r.ended = false;
	send(&r, line, 0, LINE_BYTES);
	expect_refused("second line", &r, SMLM_RUN_REFUSAL_FORM);
	if (r.receive.count != LINE_BYTES) {
		printf("test_receive: second line: bytes were taken\n");
		failures++;
	}
}

int
main(void)
{
	test_in_time();
	test_bound();
	test_split();
	test_checksum();
	test_framing();
	test_stale();
	test_second_line();
	return (failures == 0 ? 0 : 1);
}
