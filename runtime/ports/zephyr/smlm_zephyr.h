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
