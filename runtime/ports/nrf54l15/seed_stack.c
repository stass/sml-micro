/* SPDX-License-Identifier: BSD-2-Clause */

/*
 * The stack bound's seeds: firmwares the bound refuses, one rule each,
 * selected by SMLM_NRF54L15_SEED_STACK_<rule>.  Each is built only by its
 * test, which expects the refusal; none runs.
 *
 *   recursion            a call that keeps its frame in a cycle;
 *   missing_stack_record a function compiled with no frame size
 *                        (seed_stack_unrecorded.c);
 *   undeclared_indirect  a call through a pointer in a function the target
 *                        file names no targets for;
 *   undeclared_target    a function whose address a movw and movt pair
 *                        builds, never called, that the target file does
 *                        not name;
 *   stack_below_bound    a frame larger than the configured main stack.
 */

#include <stdint.h>

#include "nrf54l15.h"
#include "smlm_run.h"

uint32_t	smlm_nrf54l15_seed_unrecorded(uint32_t);

#if defined(SMLM_NRF54L15_SEED_STACK_recursion)
/* The call is followed by more work, so it is no tail call. */
[[gnu::noinline]] static uint32_t
seed_depth(uint32_t n)
{
	uint32_t below;

	if (n == 0)
		return (0);
	below = seed_depth(n - 1);
	__asm__ volatile ("" : "+r"(below));
	return (below + n);
}
#elif defined(SMLM_NRF54L15_SEED_STACK_undeclared_indirect)
static uint32_t
seed_twice(uint32_t n)
{
	return (2 * n);
}

static uint32_t (*volatile seed_pointer)(uint32_t) = seed_twice;

[[gnu::noinline]] static uint32_t
seed_depth(uint32_t n)
{
	return (seed_pointer(n) + 1);
}
#elif defined(SMLM_NRF54L15_SEED_STACK_undeclared_target)
static uint32_t
seed_twice(uint32_t n)
{
	return (2 * n);
}

static uint32_t (*volatile seed_pointer)(uint32_t);

/*
 * The address is stored under a condition, so a predicated movw and movt
 * pair builds it and no data word holds it; it is read back as a number,
 * so nothing calls through it.
 */
[[gnu::noinline]] static uint32_t
seed_depth(uint32_t n)
{
	if (n != 0)
		seed_pointer = seed_twice;
	return ((uint32_t)(uintptr_t)seed_pointer + n);
}
#elif defined(SMLM_NRF54L15_SEED_STACK_stack_below_bound)
enum { SMLM_NRF54L15_SEED_FRAME_BYTES = 16 * 1024 };

[[gnu::noinline]] static uint32_t
seed_depth(uint32_t n)
{
	volatile uint8_t frame[SMLM_NRF54L15_SEED_FRAME_BYTES];

	frame[n % sizeof(frame)] = (uint8_t)n;
	return (frame[(n + 1) % sizeof(frame)]);
}
#elif defined(SMLM_NRF54L15_SEED_STACK_missing_stack_record)
[[gnu::noinline]] static uint32_t
seed_depth(uint32_t n)
{
	return (smlm_nrf54l15_seed_unrecorded(n));
}
#endif

void
smlm_nrf54l15_fault_lines(void)
{
}

void
smlm_nrf54l15_main(void)
{
	static volatile uint32_t seed_input = 3;

	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, seed_depth(seed_input));
}
