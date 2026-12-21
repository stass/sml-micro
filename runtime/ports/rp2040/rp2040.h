/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040 port's interface to its firmware: startup (startup.c) and what
 * a test firmware calls.  The port holds the board's one recovery rule for
 * test firmware: a reset by the watchdog that this firmware armed enters the
 * boot ROM's USB loader (BOOTSEL), where picotool drives the board.
 *
 * A firmware defines smlm_rp2040_main.  Startup runs it after the clocks,
 * the guard below the stack and the timer are set up; while it runs it must
 * call smlm_rp2040_feed at least once per watchdog period.  When it returns,
 * the port goes on feeding until the run deadline, then stops, and the
 * watchdog's reset brings the board to BOOTSEL.
 */

#ifndef SMLM_RP2040_H
#define SMLM_RP2040_H

#include <stdint.h>

/*
 * The run deadline in microseconds of the timer, which counts from zero at
 * startup: past it the feed does nothing.  Each firmware defines it, fixed
 * when it is built.
 */
extern const uint32_t smlm_rp2040_run_deadline_us;

/*
 * The witness: a record in the last 4 KB bank but one of SRAM, which no
 * reset clears and the boot ROM's USB loader leaves alone (it uses the bank
 * above it and the USB controller's memory).  The host clears it through
 * picotool before a run and reads it back from BOOTSEL after: it is the
 * observation a test firmware leaves where it has no console.  Startup
 * writes the bootsel fields when the watchdog rule sends the board to
 * BOOTSEL, and at each start that reaches phase 3 the start count, the
 * reason register and the watchdog's count as phase 3 began, out of the
 * longest timeout that phase 1 loaded (the counter falls by two per tick,
 * erratum RP2040-E1); the firmware writes the rest.
 */
typedef struct {
	uint32_t magic;		/* SMLM_RP2040_WITNESS_MAGIC once written */
	uint32_t boots;		/* starts of the firmware since the clear */
	uint32_t reason;	/* the watchdog's reason register at the last start */
	uint32_t progress;	/* the firmware's last progress mark */
	uint32_t progress_us;	/* the timer when it was written */
	uint32_t bootsel_magic;	/* SMLM_RP2040_WITNESS_BOOTSEL when sent there */
	uint32_t bootsel_reason; /* the reason register that the rule read */
	uint32_t value;		/* a firmware's own result, such as a probe's */
	uint32_t early_left;	/* the watchdog's count when phase 3 began */
	uint32_t detail;	/* a second word of the firmware's result */
} smlm_rp2040_witness_t;

#define SMLM_RP2040_WITNESS_MAGIC	0x534d5701u	/* "SMW", 1 */
#define SMLM_RP2040_WITNESS_BOOTSEL	0x534d5742u	/* "SMWB" */

/* The witness, which startup defines and the linker script places. */
extern volatile smlm_rp2040_witness_t smlm_rp2040_witness;

/* The firmware's code, run by startup in thread mode. */
void	smlm_rp2040_main(void);

/*
 * PendSV's handler: a stray exception, which forces the watchdog's reset,
 * unless the firmware defines it to run code in a handler.
 */
void	smlm_rp2040_pendsv(void);

/* The timer's microseconds since reset, read race-free from its raw halves. */
uint64_t	smlm_rp2040_now_us(void);

/* Reloads the watchdog unless the run deadline has passed. */
void	smlm_rp2040_feed(void);

/* Records a progress mark in the witness, with the timer's reading. */
void	smlm_rp2040_progress(uint32_t mark);

#endif
