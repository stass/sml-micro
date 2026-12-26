/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the Zephyr port's two halves are to each other.  The glue includes
 * Zephyr's headers and is compiled by Zephyr's toolchain; the rest is
 * compiled with the runtime by the runtime's.  The two give an enumerated
 * type different sizes, so nothing here is one or holds one, and the glue
 * includes no header of the runtime.  No name of Zephyr's appears here.
 */

#ifndef SMLM_ZEPHYR_H
#define	SMLM_ZEPHYR_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* ---- what the glue gives, on the engine thread ---- */

/* The kernel's count of ticks since boot, and how many make a second. */
uint64_t	smlm_zephyr_now(void);
extern const uint32_t	smlm_zephyr_tick_hz;

/*
 * The one alarm: smlm_zephyr_alarm_fired is called once the clock reaches at,
 * from the kernel's clock interrupt, or within this call for a time that has
 * passed.  A new time replaces the one before, and UINT64_MAX, as any time
 * past the clock's range, never comes.  alarm_set tells whether one is still
 * to come: not one whose time the clock has reached, though its call may wait
 * behind masked interrupts.
 */
void	smlm_zephyr_alarm(uint64_t at);
bool	smlm_zephyr_alarm_set(void);

/*
 * The doorbell and the idle.  Whoever gives the engine thread work makes the
 * work visible and then rings, from any handler or thread and without
 * waiting.  The engine thread clears the doorbell before each run, and idles
 * after it: the idle returns once the doorbell has been rung since it was
 * last cleared or the idle last took it, or the clock has reached wake, at
 * once when either is so already.  Meanwhile the thread waits in the kernel
 * and every other runs.
 */
void	smlm_zephyr_doorbell_ring(void);
void	smlm_zephyr_doorbell_clear(void);
void	smlm_zephyr_idle_until(uint64_t wake);

/*
 * The PWM channels, by their places in the firmware's devicetree.  set asks
 * for a wave in steps of the unit's clock: one whose pulse is the period holds
 * the pad high, or low if the wave is inverted, and one whose pulse is 0 stops
 * the unit, with the pad low, or high if the wave is inverted.  Each takes effect
 * at the end of the running period, but a new period, which is written at once.
 * The first wave after a stop waits in a loop until the unit has stopped; a stop
 * never waits, and may be asked for in any state and with interrupts masked.
 * later has smlm_zephyr_pwm_due called at a tick, in a thread above the engine's;
 * a new time replaces the one before, and UINT64_MAX never comes.
 */
void	smlm_zephyr_pwm_set(uint32_t output, uint32_t period, uint32_t pulse,
	    bool inverted);
void	smlm_zephyr_pwm_later(uint32_t output, uint64_t at);

/*
 * The plain pins, 32 numbers to a port of the firmware's devicetree.  release
 * leaves a pin not driven and with no pull, whatever it was; drive makes it an
 * output whose level is there before; claim makes it an input with one pull or
 * none, for which nothing is asked.  high answers the pin's own level, driven or
 * not.  ask has smlm_zephyr_pin_changed called once, for a claimed pin, when it is
 * high, or low, at once if it is so already; a new asking replaces the one before,
 * and forget takes it back.  On a port without interrupts both do nothing.
 */
void	smlm_zephyr_pin_release(uint32_t pin);
void	smlm_zephyr_pin_drive(uint32_t pin, bool high);
void	smlm_zephyr_pin_claim(uint32_t pin, bool up, bool down);
bool	smlm_zephyr_pin_high(uint32_t pin);
void	smlm_zephyr_pin_ask(uint32_t pin, bool high);
void	smlm_zephyr_pin_forget(uint32_t pin);

/*
 * The analog inputs, by their places in the firmware's devicetree: one conversion,
 * from 0 to the greatest count of the width that the devicetree states.  The call
 * holds the processor for the time that one takes.  A conversion that has not ended
 * then, or failed, is 0, and until it has ended every other is 0 at once.
 */
uint32_t	smlm_zephyr_analog_count(uint32_t input);

/* The range that Zephyr's link reserves for the arenas, of undefined bytes. */
typedef struct smlm_zephyr_range {
	uint8_t	*base;
	size_t	 bytes;
} smlm_zephyr_range_t;

smlm_zephyr_range_t	smlm_zephyr_arena(void);

/*
 * The console: put sends a byte, for the fault record as well as for the
 * engine thread; discard drops what has arrived; get waits for as many bytes as
 * asked, without a bound of its own; drain returns once the last byte sent has
 * left the line.
 */
void	smlm_zephyr_put(char byte);
void	smlm_zephyr_discard(void);
void	smlm_zephyr_get(uint8_t *bytes, size_t length);
void	smlm_zephyr_drain(void);

/*
 * The boot as the board tells it: the chip's own word of reset reasons, which
 * the read clears for the next boot, and whether a watchdog runs.
 */
typedef struct smlm_zephyr_boot {
	uint32_t	reset_reasons;
	bool		watchdog_running;
} smlm_zephyr_boot_t;

smlm_zephyr_boot_t	smlm_zephyr_board_boot(void);

/*
 * The board's preparation of a reset by software, false when it was refused
 * and the reset may not be made; and that reset.
 */
bool	smlm_zephyr_board_reset_ready(void);
[[noreturn]] void	smlm_zephyr_reset_now(void);

/* The engine thread waits for good; the rest of the firmware goes on. */
[[noreturn]] void	smlm_zephyr_wait_for_good(void);

/*
 * The threads of the firmware, each given once to see with its name and its
 * priority, a greater number being a lower priority.  The engine thread's name
 * is SMLM_ZEPHYR_THREAD.
 */
#define	SMLM_ZEPHYR_THREAD	"smlmicro"

void	smlm_zephyr_threads(void (*see)(const char *name, int32_t priority,
	    void *context), void *context);

/* ---- what the glue calls ---- */

/* The firmware's code, on the engine thread, whose stack's limit is set. */
[[noreturn]] void	smlm_zephyr_main(void);

/* The alarm's time has come: from the kernel's clock interrupt, or alarm. */
void	smlm_zephyr_alarm_fired(void);

/* The time of smlm_zephyr_pwm_later, in a thread of the kernel's. */
void	smlm_zephyr_pwm_due(uint32_t output);

/* A pin has the level asked for, which is asked for no more: from a handler. */
void	smlm_zephyr_pin_changed(uint32_t pin);

/*
 * What the kernel handed its hook for a fatal error: its reason, and each
 * part only where it is present.  frame: the program counter, the link
 * register and the status that the core stacked, absent when the stacking
 * itself failed.  status: the fault status registers as they were before the
 * kernel cleared them.
 */
typedef struct smlm_zephyr_fault {
	uint32_t	reason;
	bool		frame;
	uint32_t	pc;
	uint32_t	lr;
	uint32_t	xpsr;
	bool		status;
	uint32_t	cfsr;
	uint32_t	hfsr;
	uint32_t	mmfar;
	uint32_t	bfar;
} smlm_zephyr_fault_t;

/*
 * Writes the record of a fatal error and ends the run, when one is open,
 * with the result faulted.  Interrupts are masked, and the glue halts when it
 * returns.
 */
void	smlm_zephyr_fault_record(const smlm_zephyr_fault_t *fault);

#endif /* SMLM_ZEPHYR_H */
