/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The port's clock (glue/clock.c) over a fake of the kernel: what it asks of
 * the kernel for each time, and that no ring is lost wherever it falls.  How
 * the kernel itself behaves is the board's to show.
 */

#include <stdio.h>
#include <stdlib.h>

#include "fake_kernel.h"
#include "smlm_zephyr.h"

#define	NEVER	UINT64_MAX

static int64_t now;
static struct k_timer *started;
static unsigned int fired;

/* The ring that comes at a tick of a wait, or at a wait's entry. */
static int64_t ring_at = -1;
static bool ring_at_entry;

/* The waits made, and those that nothing would have ended. */
static unsigned int waits;
static unsigned int hung;

#define	CHECK(condition)	check((condition), #condition, __LINE__)

static void
check(bool condition, const char *text, int line)
{
	if (condition)
		return;
	fprintf(stderr, "line %d: %s\n", line, text);
	exit(1);
}

void
smlm_zephyr_alarm_fired(void)
{
	fired++;
}

int64_t
k_uptime_ticks(void)
{
	return (now);
}

void
k_sem_give(struct k_sem *sem)
{
	if (sem->count < sem->limit)
		sem->count++;
}

/* The timer's handler and the ring whose time has come. */
static void
interrupts(void)
{
	if (started != NULL && started->running && started->at <= now) {
		started->running = false;
		started->expired(started);
	}
	if (ring_at >= 0 && ring_at <= now) {
		ring_at = -1;
		smlm_zephyr_doorbell_ring();
	}
}

int
k_sem_take(struct k_sem *sem, k_timeout_t timeout)
{
	int64_t until = -2 - timeout.ticks;

	CHECK(timeout.ticks <= 0);
	if (timeout.ticks != 0 && ring_at_entry) {
		ring_at_entry = false;
		smlm_zephyr_doorbell_ring();
	}
	if (sem->count == 0 && timeout.ticks == 0)
		return (-1);
	if (sem->count == 0)
		waits++;
	while (sem->count == 0) {
		if (timeout.ticks != -1 && until <= now)
			return (-1);
		/* Nothing is left that could end the wait. */
		if (timeout.ticks == -1 && ring_at < 0) {
			hung++;
			return (-1);
		}
		now++;
		interrupts();
	}
	sem->count--;
	return (0);
}

void
k_timer_start(struct k_timer *timer, k_timeout_t at, k_timeout_t period)
{
	CHECK(at.ticks <= -2 && period.ticks == 0);
	started = timer;
	timer->running = true;
	timer->at = -2 - at.ticks;
}

void
k_timer_stop(struct k_timer *timer)
{
	timer->running = false;
}

int64_t
k_timer_remaining_ticks(const struct k_timer *timer)
{
	return (timer->running ? timer->at - now : 0);
}

/* Waits until a tick with the doorbell clear. */
static void
pass_until(int64_t tick)
{
	smlm_zephyr_doorbell_clear();
	smlm_zephyr_idle_until((uint64_t)tick);
	CHECK(now == tick);
}

/* Times that never come. */
static const uint64_t past_the_range[] = { NEVER, NEVER - 1,
    (uint64_t)INT64_MAX + 1, INT64_MAX, (uint64_t)1 << 62 };
enum { PAST = sizeof(past_the_range) / sizeof(past_the_range[0]) };

static void
test_alarm(void)
{
	now = 100;
	fired = 0;
	smlm_zephyr_alarm(110);
	CHECK(smlm_zephyr_alarm_set() && fired == 0);
	pass_until(109);
	CHECK(fired == 0);
	pass_until(110);
	CHECK(fired == 1 && !smlm_zephyr_alarm_set());

	/* Passed times, over one still to come, which they replace. */
	for (uint64_t at = 108; at <= 110; at++) {
		fired = 0;
		smlm_zephyr_alarm(120);
		smlm_zephyr_alarm(at);
		CHECK(fired == 1 && !smlm_zephyr_alarm_set());
	}

	/* A later time and an earlier one each replace the one before. */
	fired = 0;
	smlm_zephyr_alarm(120);
	smlm_zephyr_alarm(140);
	pass_until(130);
	CHECK(fired == 0);
	smlm_zephyr_alarm(132);
	pass_until(150);
	CHECK(fired == 1);

	for (int i = 0; i < PAST; i++) {
		fired = 0;
		smlm_zephyr_alarm((uint64_t)now + 5);
		smlm_zephyr_alarm(past_the_range[i]);
		CHECK(!smlm_zephyr_alarm_set());
		pass_until(now + 10);
		CHECK(fired == 0);
	}

	/* The last time of the range is one the kernel can hold. */
	smlm_zephyr_alarm(((uint64_t)1 << 62) - 1);
	CHECK(smlm_zephyr_alarm_set() && started->at == (1ll << 62) - 1);
	smlm_zephyr_alarm(NEVER);
}

static void
test_idle(void)
{
	waits = 0;
	smlm_zephyr_doorbell_clear();
	smlm_zephyr_idle_until(0);
	smlm_zephyr_idle_until((uint64_t)now);
	CHECK(waits == 0);

	/* Rings before the wait are one, and it takes them without a wait. */
	smlm_zephyr_doorbell_ring();
	smlm_zephyr_doorbell_ring();
	smlm_zephyr_idle_until(NEVER);
	CHECK(waits == 0 && hung == 0);

	/* A clear removes them, so the wait lasts for its time. */
	smlm_zephyr_doorbell_ring();
	pass_until(now + 10);
	CHECK(waits == 1);

	/* A ring behind the idle's reading of the clock; one in the wait. */
	ring_at_entry = true;
	smlm_zephyr_idle_until(NEVER);
	CHECK(waits == 1 && hung == 0);
	for (int i = 0; i < PAST; i++) {
		ring_at = now + 5;
		smlm_zephyr_idle_until(past_the_range[i]);
		CHECK(ring_at == -1 && hung == 0);
	}

	/* Without a ring such an idle is a wait for good. */
	for (int i = 0; i < PAST; i++) {
		hung = 0;
		smlm_zephyr_idle_until(past_the_range[i]);
		CHECK(hung == 1);
	}

	/* The earlier of the two ends it. */
	waits = 0;
	ring_at = now + 5;
	smlm_zephyr_idle_until((uint64_t)now + 3);
	CHECK(ring_at == now + 2);
	smlm_zephyr_idle_until((uint64_t)now + 1000);
	CHECK(ring_at == -1 && waits == 2);
}

int
main(void)
{
	test_alarm();
	test_idle();
	return (0);
}
