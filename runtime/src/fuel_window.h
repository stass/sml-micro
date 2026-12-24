/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuel of one call of the interpreter.  A call spends its quantum
 * through a window of at most SMLM_ISA_POLL fuel, and the rest of the
 * quantum waits in the reserve.  Every step, and so every chunk of an
 * instruction that works in chunks, is paid from the window
 * (smlm_fuel_window_pay()); the only other changes are the first window of
 * another turn (smlm_fuel_window_next_turn()), behind a poll of its lender, and a
 * draw (smlm_fuel_window_draw()), which fills the window from the reserve behind a
 * poll of the stop flag.  So at most SMLM_ISA_POLL fuel is spent between
 * two polls, the poll its caller made before the call being the first.
 *
 * The window and the reserve are types of their own whose members, window_only
 * and reserve_only, no other source names: arithmetic on either does not
 * compile.  A build check (runtime/test/chokepoint_check.rb, rules window
 * and window_open) refuses the names elsewhere, and smlm_fuel_window_fill(),
 * which fills a window behind no poll of its own; the window of a call is
 * opened at one place, where the call begins.
 *
 * The window is a value that a dispatch keeps in a register.  Nothing here or
 * in steps.h hands its address, or that of the hot state that holds it, to a
 * function that is not inlined while a dispatch runs, so it stays there; between
 * two turns it is in memory.
 */

#ifndef SMLM_FUEL_WINDOW_H
#define SMLM_FUEL_WINDOW_H

#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>

#include "interp.h"
#include "smlm_isa.h"
#include "stop_poll.h"
#include "units.h"

static_assert(SMLM_ISA_MAXSTEP <= SMLM_ISA_POLL,
    "a step that fits the call must fit a new window");

/* What the call may spend before its next poll. */
typedef struct smlm_fuel_window {
	uint32_t	window_only;
} smlm_fuel_window_t;

/*
 * What the window is filled from: the fuel of the quantum that is in
 * neither the window nor a step, the quantum, from which a poll is told
 * what the turn has spent, and what the call was lent.
 */
typedef struct smlm_fuel_reserve {
	uint32_t			 reserve_only;
	uint32_t			 quantum;
	smlm_stop_reader_t	stop;
} smlm_fuel_reserve_t;

/* What a draw found (smlm_fuel_window_draw()). */
typedef enum smlm_draw {
	SMLM_DRAW_FILLED = 1,	/* the flag is clear; the window is new */
	SMLM_DRAW_STOPPED,	/* the flag is set */
	SMLM_DRAW_TOO_DEAR,	/* the call cannot pay; no poll was made */
} smlm_draw_t;

/*
 * A window of the smaller of SMLM_ISA_POLL and left, the fuel the call has
 * left, with the rest in the reserve.
 */
[[gnu::always_inline]] static inline smlm_fuel_window_t
smlm_fuel_window_fill(smlm_fuel_reserve_t *reserve, uint32_t left)
{
	smlm_fuel_window_t window;

#ifdef SMLM_FUEL_WINDOW_SEED_WIDE
	const uint32_t widest = 2 * SMLM_ISA_POLL;
#else
	const uint32_t widest = SMLM_ISA_POLL;
#endif

	window.window_only = left < widest ? left : widest;
	reserve->reserve_only = left - window.window_only;
	return (window);
}

/* The first window of a call of quantum, lent stop, and its reserve. */
[[gnu::always_inline]] static inline smlm_fuel_window_t
smlm_fuel_window_open(smlm_fuel_reserve_t *reserve, smlm_fuel_t quantum,
    const smlm_stop_reader_t *stop)
{
	reserve->quantum = quantum.raw;
	reserve->stop = *stop;
	return (smlm_fuel_window_fill(reserve, quantum.raw));
}

/*
 * Takes price from the window and returns true, or returns false and takes
 * nothing if the window does not hold it.  The subtraction is its own test: it
 * wraps exactly when the price is the larger, so a payment is a subtraction
 * and a branch on its borrow, with no comparison before them.  A window that
 * does not hold a step is the rare case, laid out away from the step.  The
 * seeded fault SMLM_FUEL_WINDOW_SEED_FAILED_PAID leaves what the failed
 * subtraction gave in the window, for a draw to find.
 */
[[gnu::always_inline]] static inline bool
smlm_fuel_window_pay(smlm_fuel_window_t *window, uint32_t price)
{
	uint32_t left;

	if (ckd_sub(&left, window->window_only, price)) [[clang::unlikely]] {
#ifdef SMLM_FUEL_WINDOW_SEED_FAILED_PAID
		window->window_only = left;
#endif
		return (false);
	}
	window->window_only = left;
	return (true);
}

/*
 * What the call has left.  The window and the reserve are parts of one
 * quantum, so the sum does not wrap.
 */
[[gnu::always_inline]] static inline smlm_fuel_t
smlm_fuel_window_left(smlm_fuel_window_t window,
    const smlm_fuel_reserve_t *reserve)
{
	return (smlm_fuel(window.window_only + reserve->reserve_only));
}

/*
 * True if a draw is a load of the flag and a refill, and calls nothing: no
 * observer is told of the poll, and the call has a full window left, which
 * holds any step.
 */
[[gnu::always_inline]] static inline bool
smlm_fuel_window_draw_is_plain(smlm_fuel_window_t window,
    const smlm_fuel_reserve_t *reserve)
{
	return (smlm_stop_unobserved(&reserve->stop) &&
	    smlm_fuel_window_left(window, reserve).raw >= SMLM_ISA_POLL);
}

/*
 * A draw, for the pending step, whose price the window does not hold.  A
 * price above what the turn has left is too dear, and no poll is made for
 * it.  Otherwise the draw polls, telling the observer what the turn has
 * spent, and if the flag is clear begins a new window, which holds the
 * price, since no step costs more than a full one.  A draw pays nothing:
 * the step is paid from the new window, as at the beginning of a call.
 *
 * Seeded faults (test/CMakeLists.txt): SMLM_FUEL_WINDOW_SEED_WIDE fills a
 * window with twice SMLM_ISA_POLL, _NO_POLL fills the
 * window without a poll, _POLL_TOO_DEAR polls for a price the call cannot
 * pay, _DROP_REST drops what the old window held, _DRAW_PAYS takes the price
 * from the new window and _STOP_PAID takes it before it answers stopped.
 */
[[gnu::always_inline]] static inline smlm_draw_t
smlm_fuel_window_draw(smlm_fuel_window_t *window, smlm_fuel_reserve_t *reserve,
    uint32_t price)
{
	uint32_t left = smlm_fuel_window_left(*window, reserve).raw;

#ifdef SMLM_FUEL_WINDOW_SEED_POLL_TOO_DEAR
	if (price > left)
		(void)smlm_stop_poll(&reserve->stop,
		    smlm_fuel(reserve->quantum - left));
#endif
	if (price > left)
		return (SMLM_DRAW_TOO_DEAR);
#ifndef SMLM_FUEL_WINDOW_SEED_NO_POLL
	if (smlm_stop_poll(&reserve->stop,
	    smlm_fuel(reserve->quantum - left))) {
#ifdef SMLM_FUEL_WINDOW_SEED_STOP_PAID
		*window = smlm_fuel_window_fill(reserve, left - price);
#endif
		return (SMLM_DRAW_STOPPED);
	}
#endif
#ifdef SMLM_FUEL_WINDOW_SEED_DROP_REST
	left = reserve->reserve_only;
#endif
	*window = smlm_fuel_window_fill(reserve, left);
#ifdef SMLM_FUEL_WINDOW_SEED_DRAW_PAYS
	(void)smlm_fuel_window_pay(window, price);
#endif
	return (SMLM_DRAW_FILLED);
}

/*
 * The first window of the call's next turn, for a pending step of price that
 * the call cannot pay, if the call was lent turns and gets one: true, and the
 * new quantum takes the place of what was left of the old, which holds any
 * step.  The poll before that window is its lender's.
 */
static inline bool
smlm_fuel_window_next_turn(smlm_fuel_window_t *window,
    smlm_fuel_reserve_t *reserve, uint32_t price)
{
	const uint32_t left = smlm_fuel_window_left(*window, reserve).raw;
	const smlm_turns_t *turns = reserve->stop.turns;
	smlm_fuel_t quantum;

	if (turns == NULL)
		return (false);
	quantum = turns->next(turns->ctx, smlm_fuel(reserve->quantum - left),
	    smlm_fuel(price));
	if (quantum.raw == 0)
		return (false);
	reserve->quantum = quantum.raw;
	*window = smlm_fuel_window_fill(reserve, quantum.raw);
	return (true);
}

#endif /* !SMLM_FUEL_WINDOW_H */
