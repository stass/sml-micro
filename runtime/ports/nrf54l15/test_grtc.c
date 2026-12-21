/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The GRTC's decisions (grtc.h) on the host: the combination of the
 * counter's two halves at a carry of the low half, with the overflow
 * indication set and clear, and the compare values of the alarm.  A model
 * of one of the counter's register sets stands in for the device: its
 * overflow indication says whether the low half carried since the last read
 * of the low half, by anyone.  Built also with each seed, where it fails.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#include "grtc.h"
#include "smlmicro.h"

/* The counter's range: 52 bits. */
#define	LIMIT	((uint64_t)1 << 52)

typedef struct model {
	uint64_t	count;
	uint64_t	low_read_at;
} model_t;

static uint32_t
read_low(model_t *m)
{
	m->low_read_at = m->count;
	return ((uint32_t)m->count);
}

static uint32_t
read_high(const model_t *m, bool *overflow)
{
	*overflow = (m->count >> 32) != (m->low_read_at >> 32);
	return ((uint32_t)(m->count >> 32));
}

static int failures;

static void
check(bool ok, const char *what)
{
	if (!ok) {
		printf("test_grtc: %s\n", what);
		failures++;
	}
}

/* A reading with no carry between its halves is the count. */
static void
test_no_carry(void)
{
	model_t m = { .count = 0x1fffffff0u };
	uint32_t low = read_low(&m);
	bool overflow;
	uint32_t high = read_high(&m, &overflow);
	uint64_t count = 0;

	check(!overflow, "no carry: overflow indicated");
	check(smlm_nrf54l15_count(low, high, overflow, false, &count) &&
	    count == 0x1fffffff0u, "no carry: count");
}

/*
 * A carry between the halves: the high half is one past the low half's,
 * the overflow says so, and the count is the low half's.
 */
static void
test_carry_between_halves(void)
{
	model_t m = { .count = 0x1ffffffffu };
	uint32_t low = read_low(&m);
	uint32_t high;
	bool overflow;
	uint64_t count = 0;

	m.count += 2;
	high = read_high(&m, &overflow);
	check(overflow, "carry: no overflow indicated");
	check(smlm_nrf54l15_count(low, high, overflow, false, &count),
	    "carry: no count");
	check(count == 0x1ffffffffu, "carry: count is 2^32 off");
}

/* A busy counter, and an overflow no count can give, are read again. */
static void
test_read_again(void)
{
	uint64_t count = 7;

	check(!smlm_nrf54l15_count(5, 1, false, true, &count) && count == 7,
	    "busy: a count");
	check(!smlm_nrf54l15_count(5, 0, true, false, &count) && count == 7,
	    "overflow at zero: a count");
}

/*
 * A second reading between the halves of another, at a carry: its read of
 * the low half takes the overflow indication the first reading needed, so
 * the first combines to a count 2^32 past every count the counter had.
 * The port's masking of each reading excludes this.
 */
static void
test_interleaved_reading(void)
{
	model_t m = { .count = 0x1ffffffffu };
	uint32_t first_low = read_low(&m);
	uint32_t second_low, second_high, first_high;
	bool second_overflow, first_overflow;
	uint64_t first = 0, second = 0;

	m.count += 2;
	second_low = read_low(&m);
	second_high = read_high(&m, &second_overflow);
	first_high = read_high(&m, &first_overflow);
	check(smlm_nrf54l15_count(second_low, second_high, second_overflow,
	    false, &second) && second == 0x200000001u,
	    "interleaved: the second reading");
	check(!first_overflow, "interleaved: overflow kept for the first");
	check(smlm_nrf54l15_count(first_low, first_high, first_overflow, false,
	    &first) && first - m.count == ((uint64_t)1 << 32) - 2,
	    "interleaved: the first reading not 2^32 ahead");
}

/* The alarm's compare values. */
static void
test_compare(void)
{
	smlm_nrf54l15_compare_t c;

	c = smlm_nrf54l15_compare(0x12345678abcdull, LIMIT);
	check(c.armed && c.low == 0x5678abcdu && c.high == 0x1234u,
	    "compare: halves");
	c = smlm_nrf54l15_compare(LIMIT - 1, LIMIT);
	check(c.armed && c.low == 0xffffffffu && c.high == 0xfffffu,
	    "compare: the last time");
	check(!smlm_nrf54l15_compare(LIMIT, LIMIT).armed,
	    "compare: 2^52 armed");
	check(!smlm_nrf54l15_compare(SMLM_NEVER, LIMIT).armed,
	    "compare: SMLM_NEVER armed");
	/* A distant time whose low 52 bits have passed. */
	check(!smlm_nrf54l15_compare(LIMIT + 1000, LIMIT).armed,
	    "compare: a distant time armed");
}

int
main(void)
{
	test_no_carry();
	test_carry_between_halves();
	test_read_again();
	test_interleaved_reading();
	test_compare();
	if (failures == 0)
		printf("test_grtc: ok\n");
	return (failures == 0 ? 0 : 1);
}
