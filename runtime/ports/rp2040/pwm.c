/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040's PWM outputs (pwm.h): a pad's counter is its slice, whose other
 * pad no output has meanwhile.
 *
 * The datasheet gives the slice (4.5.2).  It takes the level and the last count
 * of a period from their registers at the instant it wraps, and its divider when
 * that is written.  So a level alone is changed by one write.  Everything else
 * is loaded only while the slice gives a level of 0: the call writes that level
 * and asks for the interrupt of the next wrap, and the handler, with the pad low
 * for a whole period, loads the rest and moves the counter to its last value, so
 * that the new wave begins at the next count.
 *
 * A call and the handler share what is kept of a slice and its bit of the
 * interrupt enable, which each writes with the block's atomic writes.  The bit
 * is on while a load is due, and what is kept is the call's while it is off.
 */

#include <stdatomic.h>

#include "hardware/platform_defs.h"
#include "hardware/regs/intctrl.h"
#include "hardware/structs/io_bank0.h"
#include "hardware/structs/nvic.h"
#include "hardware/structs/pwm.h"

#include "board.h"
#include "pwm_wave.h"
#include "rp2040.h"

static_assert(SYS_CLK_HZ == 1000000000u / SMLM_RP2040_CYCLE_NS,
    "a cycle of the processor");

/*
 * The wave a slice makes, or is to load, of 0 counts when it has neither; whether
 * the load is due; and the pad, which the handler gives to the slice.
 */
typedef struct slice {
	smlm_rp2040_wave_t	wave;
	bool			due;
	uint8_t			pad;
} slice_t;
static slice_t slices[SMLM_RP2040_SLICES];

/* A period of one count makes no wrap: the board's, no word of the datasheet. */
static const smlm_rp2040_wave_t idle = { .counts = 2, .divider = 1 };

static void
give_pad(uint32_t pad, uint32_t function)
{
	io_bank0_hw->io[pad].ctrl = function << IO_BANK0_GPIO0_CTRL_FUNCSEL_LSB;
}

/* The level of the pad's output in the register of the slice's two. */
static uint32_t
level_bits(uint32_t pad, uint32_t level)
{
	return (level << (pad % 2 == 0 ? PWM_CH0_CC_A_LSB : PWM_CH0_CC_B_LSB));
}

/*
 * The wave from the next count on.  The slice's level is 0, or no pad has it.  A
 * slice that is stopped goes by a new last count at once, and by a new level only
 * from the next wrap on: the board shows both, and the datasheet says neither.
 */
static void
load(uint32_t number, uint32_t pad, const smlm_rp2040_wave_t *wave)
{
	pwm_slice_hw_t *const slice = &pwm_hw->slice[number];

	slice->csr = 0;
	slice->div = (uint32_t)wave->divider << PWM_CH0_DIV_INT_LSB;
	slice->top = wave->counts - 1u;
	slice->cc = level_bits(pad, wave->level);
	slice->ctr = wave->counts - 1u;
	slice->csr = PWM_CH0_CSR_EN_BITS;
}

/* The wrap of each slice that has a load due. */
void
smlm_rp2040_pwm_irq(void)
{
	const uint32_t due = pwm_hw->ints;

	for (uint32_t i = 0; i < SMLM_RP2040_SLICES; i++) {
		if ((due >> i & 1u) == 0)
			continue;
		give_pad(slices[i].pad, IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_PWM_A_0);
		load(i, slices[i].pad, &slices[i].wave);
		slices[i].due = false;
		hw_clear_bits(&pwm_hw->inte, 1u << i);
	}
}

/* No load is due, and the handler does not look at the slice. */
static void
withdraw(uint32_t number)
{
	hw_clear_bits(&pwm_hw->inte, 1u << number);
	atomic_signal_fence(memory_order_seq_cst);
}

/* The slice is at rest, the pad having been taken from it. */
static void
stop(uint32_t pad)
{
	const uint32_t number = SMLM_RP2040_SLICE_OF(pad);

	load(number, pad, &idle);
	slices[number] = (slice_t){ .pad = (uint8_t)pad };
	nvic_hw->iser = 1u << PWM_IRQ_WRAP;
}

void
smlm_pwm_release(uint32_t pad)
{
	withdraw(SMLM_RP2040_SLICE_OF(pad));
	smlm_pin_release(pad);
	stop(pad);
}

/* The processor's pin has the level before the pad is given to it. */
void
smlm_pwm_level(uint32_t pad, bool high)
{
	withdraw(SMLM_RP2040_SLICE_OF(pad));
	smlm_pin_drive(pad, high);
	give_pad(pad, IO_BANK0_GPIO0_CTRL_FUNCSEL_VALUE_SIO_0);
	stop(pad);
}

bool
smlm_pwm_wave(uint32_t pad, uint32_t period, uint32_t high)
{
	const uint32_t number = SMLM_RP2040_SLICE_OF(pad), bit = 1u << number;
	smlm_rp2040_wave_t *const wave = &slices[number].wave;
	smlm_rp2040_wave_t next;

	if (!smlm_rp2040_wave_of(period, high, &next))
		return (false);
	/* A pad held at a level has no period: the running one goes on. */
	if (wave->counts != 0 && (high == 0 || high == period)) {
		next = *wave;
		next.level = high == 0 ? 0 : next.counts;
	}
	if ((pwm_hw->inte & bit) == 0 && next.counts == wave->counts &&
	    next.divider == wave->divider) {
		*wave = next;
		pwm_hw->slice[number].cc = level_bits(pad, next.level);
		return (true);
	}
	withdraw(number);
#ifdef SMLM_RP2040_SEED_WAVE_AT_ONCE
	if (wave->counts != 0 && !slices[number].due) {
		*wave = next;
		pwm_hw->slice[number].div = (uint32_t)next.divider <<
		    PWM_CH0_DIV_INT_LSB;
		pwm_hw->slice[number].top = next.counts - 1u;
		pwm_hw->slice[number].cc = level_bits(pad, next.level);
		return (true);
	}
#endif
	*wave = next;
	if (!slices[number].due) {
		slices[number].due = true;
		pwm_hw->slice[number].cc = 0;
		/* A wrap before this need not have taken the level of 0. */
		pwm_hw->intr = bit;
	}
	atomic_signal_fence(memory_order_seq_cst);
	hw_set_bits(&pwm_hw->inte, bit);
	return (true);
}
