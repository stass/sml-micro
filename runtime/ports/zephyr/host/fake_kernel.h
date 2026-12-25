/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * As much of a kernel as the port's clock calls, for its test on a host: a
 * count of ticks that moves only while a thread waits, one semaphore and one
 * timer.  The names and what they do are the kernel's own, so that the clock
 * is compiled unchanged; nothing here is Zephyr's code.
 *
 * A timer's handler and the test's publisher run where an interrupt would:
 * when the count reaches their time in a wait, or, for the publisher, at the
 * entry of the next wait.
 */

#ifndef SMLM_FAKE_KERNEL_H
#define	SMLM_FAKE_KERNEL_H

#include <stdbool.h>
#include <stdint.h>

#define	CONFIG_SYS_CLOCK_TICKS_PER_SEC	31250
#define	ARG_UNUSED(x)			((void)(x))

/* A wait: none, for good, or until a tick, which is held as -2 - tick. */
typedef struct {
	int64_t	ticks;
} k_timeout_t;

#define	K_NO_WAIT		((k_timeout_t){ 0 })
#define	K_FOREVER		((k_timeout_t){ -1 })
#define	K_TIMEOUT_ABS_TICKS(t)	\
	((k_timeout_t){ -2 - ((int64_t)(t) < 0 ? 0 : (int64_t)(t)) })

struct k_sem {
	unsigned int	count;
	unsigned int	limit;
};

struct k_timer {
	void	(*expired)(struct k_timer *timer);
	bool	running;
	int64_t	at;
};

#define	K_SEM_DEFINE(name, initial, most)	\
	struct k_sem name = { .count = (initial), .limit = (most) }
#define	K_TIMER_DEFINE(name, handler, stopped)	\
	struct k_timer name = { .expired = (handler) }

int64_t	k_uptime_ticks(void);
void	k_sem_give(struct k_sem *sem);
int	k_sem_take(struct k_sem *sem, k_timeout_t timeout);
void	k_timer_start(struct k_timer *timer, k_timeout_t at,
	    k_timeout_t period);
void	k_timer_stop(struct k_timer *timer);
int64_t	k_timer_remaining_ticks(const struct k_timer *timer);

#define	ARRAY_SIZE(a)	(sizeof(a) / sizeof((a)[0]))

/* What the kernel runs before the engine thread; the test runs it. */
#define	SYS_INIT(function, level, priority)	\
	int (*const smlm_fake_init)(void) = (function)
extern int	(*const smlm_fake_init)(void);

[[noreturn]] void	k_panic(void);

struct device {
	uint32_t	number;
};

/* The devicetree's one node; a property's elements are its driver's fake's. */
#define	DT_PATH(node)		node
#define	DT_FOREACH_PROP_ELEM(node, property, each)	\
	SMLM_FAKE_EACH_##property(node, each)

#endif /* SMLM_FAKE_KERNEL_H */
