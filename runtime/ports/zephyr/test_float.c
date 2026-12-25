/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's floating point under Zephyr, while a handler interrupts the
 * engine thread and another thread takes the core from it again and again,
 * each of which writes all of the FPU's registers and its modes.
 *
 * First the engine thread's own registers and status, held through a stretch
 * that computes nothing: this shows that the FPU's state survives.  Then the
 * float vectors, pass after pass, whose real steps the final link gave the
 * library of Zephyr's toolchain, until enough of the interruptions fell inside
 * those routines, which compute in the core's registers: this shows that they
 * are right, and stay so when interrupted.  Their bounds are the first and
 * the last of them, which the linker keeps together, one library's members.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "float_steps.h"
#include "port_test.h"
#include "test_source.h"

enum {
	REGISTERS = 32,
	HELD_LOOPS = 2000000,
	INTERRUPTED = 300,
	MOST_PASSES = 20000,
	/* Routines further apart have something else between them. */
	SPAN_BYTES = 4096,
};

/*
 * The library's routines that the archive's real steps call, but for the
 * multiplication, in whose place a seed has one that lies elsewhere.
 */
#define	SMLM_FLOAT_ROUTINES(X)						\
	X(__aeabi_d2f) X(__aeabi_d2iz) X(__aeabi_dadd) X(__aeabi_dcmpeq)	\
	X(__aeabi_dcmpge) X(__aeabi_dcmpgt) X(__aeabi_dcmple)		\
	X(__aeabi_dcmplt) X(__aeabi_ddiv) X(__aeabi_dsub) X(__aeabi_f2d)	\
	X(__aeabi_i2d)

#define	DECLARE(name)	extern const char name[];
SMLM_FLOAT_ROUTINES(DECLARE)

static void
routines(uintptr_t *first, uintptr_t *last)
{
#define	ADDRESS(name)	name,
	static const char *const all[] = { SMLM_FLOAT_ROUTINES(ADDRESS) };

	*first = UINTPTR_MAX;
	*last = 0;
	for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
		uintptr_t at = (uintptr_t)all[i] & ~(uintptr_t)1;

		if (at < *first)
			*first = at;
		if (at > *last)
			*last = at;
	}
}

static void
say_interruptions(const char *name, const smlm_zephyr_disturbed_t *seen)
{
	smlm_port_test_value(name, "interrupted", seen->handlers);
	smlm_port_test_value(name, "switched from", seen->threads);
}

static bool
test_registers_hold(void)
{
	const char *name = "registers_hold";
	uint32_t before[REGISTERS], after[REGISTERS], modes, status;
	uint32_t loops = HELD_LOOPS;
	smlm_zephyr_disturbed_t seen;
	bool ok = true;

	for (uint32_t i = 0; i < REGISTERS; i++)
		before[i] = 0x3f800001u + i * 0x00010101u;
	smlm_zephyr_disturb(0, 0);
	__asm__ volatile (
	    "vmrs %[modes], fpscr\n\t"
	    "vldmia %[before], {s0-s31}\n"
	    "1:\n\t"
	    "subs %[loops], %[loops], #1\n\t"
	    "bne 1b\n\t"
	    "vstmia %[after], {s0-s31}\n\t"
	    "vmrs %[status], fpscr"
	    : [loops] "+r"(loops), [modes] "=&r"(modes), [status] "=&r"(status)
	    : [before] "r"(before), [after] "r"(after)
	    : "s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9",
	      "s10", "s11", "s12", "s13", "s14", "s15", "s16", "s17", "s18",
	      "s19", "s20", "s21", "s22", "s23", "s24", "s25", "s26", "s27",
	      "s28", "s29", "s30", "s31", "cc", "memory");
	seen = smlm_zephyr_disturb_off();
	say_interruptions(name, &seen);
	for (uint32_t i = 0; i < REGISTERS; i++)
		if (after[i] != before[i])
			ok = smlm_port_test_fail(name, "changed, register", i);
	if (status != modes)
		ok = smlm_port_test_fail(name, "status", status);
	if (seen.handlers < 100 || seen.threads < 50)
		ok = smlm_port_test_fail(name, "too few came", seen.handlers);
	return (ok);
}

static bool
test_vectors_hold(void)
{
	const char *name = "vectors_hold";
	smlm_zephyr_disturbed_t seen = { 0 };
	uintptr_t first, last;
	uint32_t passes = 0;
	bool ok = true;

	routines(&first, &last);
	smlm_port_test_value(name, "routines from", (uint32_t)first);
	smlm_port_test_value(name, "routines to", (uint32_t)last);
	if (last - first > SPAN_BYTES)
		return (smlm_port_test_fail(name, "routines apart",
		    (uint32_t)(last - first)));
	smlm_zephyr_disturb(first, last);
	while (ok && seen.inside < INTERRUPTED && passes < MOST_PASSES) {
		ok = smlm_float_steps_pass();
		passes++;
		seen = smlm_zephyr_disturbed();
	}
	seen = smlm_zephyr_disturb_off();
	smlm_port_test_value(name, "vectors in a pass",
	    smlm_float_steps_vectors);
	smlm_port_test_value(name, "passes", passes);
	say_interruptions(name, &seen);
	smlm_port_test_value(name, "inside a routine", seen.inside);
	if (ok && seen.inside < INTERRUPTED)
		return (smlm_port_test_fail(name, "too few came", seen.inside));
	return (ok);
}

bool
smlm_port_test_run(void)
{
	return (smlm_port_test_report("registers_hold",
	    test_registers_hold()) &&
	    smlm_port_test_report("vectors_hold", test_vectors_hold()));
}

/* No device interrupts. */
void
smlm_port_test_device_irq(void)
{
	(void)smlm_port_test_device_fired();
}
