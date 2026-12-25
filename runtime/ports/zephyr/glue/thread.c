/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine thread and the arenas, from Zephyr's kernel.
 *
 * The thread is the lowest of the firmware above the kernel's idle thread, so
 * every thread of Zephyr's that is ready runs before it.
 */

#include <zephyr/kernel.h>
#include <zephyr/kernel/thread_stack.h>
#include <zephyr/sys/reboot.h>

#include "smlm_zephyr.h"

/* Undefined at boot: the engine clears what it hands out. */
static uint8_t smlm_zephyr_arena_bytes[CONFIG_SMLMICRO_ARENA_BYTES]
    __noinit __aligned(8);

/*
 * The modes the engine computes in, in the thread's own floating-point
 * status: to nearest, subnormals kept, NaNs propagated, IEEE half precision.
 */
#define	SMLM_ZEPHYR_FPSCR_MODES	(0x1fu << 22)

static void
engine_thread(void *a, void *b, void *c)
{
#ifdef CONFIG_MPU_STACK_GUARD
	/*
	 * For the bound of this stack (thread_stack.rb): how many of its lowest
	 * bytes the kernel guards, for a thread that uses the FPU.
	 */
	GEN_ABSOLUTE_SYM(smlm_zephyr_stack_guard, MPU_GUARD_ALIGN_AND_SIZE_FLOAT);
#endif
	ARG_UNUSED(a);
	ARG_UNUSED(b);
	ARG_UNUSED(c);
	__builtin_arm_set_fpscr(__builtin_arm_get_fpscr() &
	    ~SMLM_ZEPHYR_FPSCR_MODES);
	smlm_zephyr_main();
}

K_THREAD_DEFINE(smlmicro, CONFIG_SMLMICRO_STACK_BYTES, engine_thread,
    NULL, NULL, NULL, K_LOWEST_APPLICATION_THREAD_PRIO, K_FP_REGS, 0);

smlm_zephyr_range_t
smlm_zephyr_arena(void)
{
	return ((smlm_zephyr_range_t){ .base = smlm_zephyr_arena_bytes,
	    .bytes = sizeof(smlm_zephyr_arena_bytes) });
}

void
smlm_zephyr_reset_now(void)
{
	sys_reboot(SYS_REBOOT_COLD);
	CODE_UNREACHABLE;
}

void
smlm_zephyr_wait_for_good(void)
{
	for (;;)
		k_sleep(K_FOREVER);
}

#ifdef CONFIG_THREAD_MONITOR
struct seen {
	void	(*see)(const char *name, int32_t priority, void *context);
	void	*context;
};

static void
see_thread(const struct k_thread *thread, void *data)
{
	const struct seen *seen = data;
	k_tid_t id = (k_tid_t)thread;
	const char *name = k_thread_name_get(id);

	seen->see(name == NULL ? "" : name, k_thread_priority_get(id),
	    seen->context);
}

void
smlm_zephyr_threads(void (*see)(const char *name, int32_t priority,
    void *context), void *context)
{
	struct seen seen = { .see = see, .context = context };

	/* With interrupts open, since see may write to the console. */
	k_thread_foreach_unlocked(see_thread, &seen);
}
#endif
