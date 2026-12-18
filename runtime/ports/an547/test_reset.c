/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Quiescence at reset on the AN547 (design section 14, "Quiescence") under
 * QEMU.  The firmware's first life leaves interrupt sources running, as a
 * warm reset may: the device, system timer 2, firing with its line enabled
 * and pending, and the alarm's timer enabled.  It masks interrupts and
 * enters reset again the way a reset that reloads nothing does, with the
 * stack pointer from the vector table and devices untouched.  The second
 * life checks that reset quieted every source before it unmasked: the
 * device's handler never ran, every timer and line is off, and an engine
 * can be initialized.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "an547.h"
#include "smlmicro.h"
#include "test_an547.h"

enum {
	/* The first life's mark, in memory reset neither copies nor clears. */
	REENTERED = 0x5e7e7e57u,
};

extern uint32_t smlm_an547_stack_top[];
void	smlm_an547_reset(void);

/* What survives the re-entry: the mark, and the handler's entries since. */
[[gnu::section(".noinit")]] static uint32_t phase;
[[gnu::section(".noinit")]] static _Atomic uint32_t entries;

void
smlm_an547_device_irq(void)
{
	smlm_an547_timer(2)->ctl = 0;
	__builtin_arm_dsb(0xf);
	atomic_store_explicit(&entries,
	    atomic_load_explicit(&entries, memory_order_relaxed) + 1,
	    memory_order_relaxed);
}

/*
 * The first life: the device fires with its line enabled, pending under the
 * mask, and the alarm's timer runs, armed far ahead; then reset again.
 */
[[noreturn]] static void
leave_sources_running(void)
{
	smlm_an547_timer_t *device = smlm_an547_timer(2);
	smlm_an547_timer_t *alarm = smlm_an547_timer(0);

	phase = REENTERED;
	atomic_store_explicit(&entries, 0, memory_order_relaxed);
	__asm__ volatile ("cpsid i" : : : "memory");
	device->cval_lo = 0;
	device->cval_hi = 0;
	device->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
	alarm->cval_lo = 0xffffffffu;
	alarm->cval_hi = 0xffffffffu;
	alarm->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
	*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_DEVICE;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	__asm__ volatile ("msr msp, %0\n\tbx %1" : :
	    "r"(smlm_an547_stack_top), "r"(smlm_an547_reset) : "memory");
	__builtin_unreachable();
}

/* The second life: nothing ran, nothing is enabled, an engine starts. */
static bool
test_reset_quiets_sources(void)
{
	const char *name = "reset_quiets_sources";
	smlm_engine_t *engine;

	__builtin_arm_isb(0xf);
	if (atomic_load_explicit(&entries, memory_order_relaxed) != 0)
		return test_fail(name, "device's handler ran",
		    atomic_load_explicit(&entries, memory_order_relaxed));
	for (uint32_t n = 0; n < 3; n++)
		if (smlm_an547_timer(n)->ctl != 0)
			return test_fail(name, "timer left enabled", n);
	if (*smlm_an547_nvic_iser != 0)
		return test_fail(name, "lines enabled", *smlm_an547_nvic_iser);
	if (*smlm_an547_nvic_ispr != 0)
		return test_fail(name, "lines pending", *smlm_an547_nvic_ispr);
	engine = test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return false;
	smlm_an547_quiesce();
	return true;
}

int
smlm_an547_main(void)
{
	bool ok;

	if (phase != REENTERED)
		leave_sources_running();
	phase = 0;
	ok = test_report("reset_quiets_sources", test_reset_quiets_sources());
	return ok ? SMLM_AN547_EXIT_PASS : SMLM_AN547_EXIT_FAIL;
}
