/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The ready-made firmware: it runs the program in the app slot of the board's
 * flash and says on the console how the program fares.  At its start it decides
 * from the slot's bytes, and nothing it does changes them; a board whose slot
 * holds no program that runs is as healthy as one that has it.
 *
 * It has no run deadline, so each pass of its loop feeds the watchdog, and the
 * mark that startup leaves goes on standing: a failure of the firmware itself
 * ends in the chip's loader.  A program that never yields comes back to the loop
 * at the end of its grant; and the host's request for the loader is answered in
 * the USB handler, whatever runs.  The console is written as it has room, and
 * nothing that it receives is read.
 *
 * SMLM_READY_BOARD is the board's name, and SMLM_READY_RELEASE the version.
 * Seeds: SMLM_READY_SEED_FAULT faults a second after its start; the link check
 * refuses SMLM_READY_SEED_READS, which takes what the console has received,
 * SMLM_READY_SEED_WAITS, whose writer waits for the console's reader, and
 * SMLM_READY_SEED_IDENTITY, whose identity line is none; the stack bound refuses
 * SMLM_READY_SEED_RECHECKS, which checks the slot again in each pass.  With
 * SMLM_READY_WATCH_PIN the firmware leaves in the witness how often the pin's
 * level has changed since the start, for a board with nothing wired to it, and as
 * its progress the bytes that an app can have.
 */

#include "pin_level.h"
#include "pins.h"
#include "report.h"
#include "rp2040.h"
#include "start.h"

enum {
	/* The fuel of a pass, some milliseconds of a program that spins. */
	GRANT = 2000,
	/* Between two reports of a change. */
	PAUSE_US = SMLM_RP2040_TICK_HZ / 2,
	SEED_FAULT_US = SMLM_RP2040_TICK_HZ,
};

const uint64_t smlm_rp2040_run_deadline_us = SMLM_RP2040_RUN_DEADLINE_US;

/* The identity line, for the console and for whoever reads the flash. */
[[gnu::section(".identity")]] static const char identity[] =
#ifndef SMLM_READY_SEED_IDENTITY
    SMLM_SLOT_IDENTITY_START
#endif
    " " SMLM_READY_RELEASE " " SMLM_READY_BOARD "\n";

#if !defined(SMLM_READY_SEED_SLOT_HEADER) && \
    !defined(SMLM_READY_SEED_REACHES_SLOT)
/* The first byte of an empty slot; the link fills the header's unit with it. */
[[gnu::section(".slot_header"), gnu::used,
    gnu::retain]] static const unsigned char no_program =
    SMLM_SLOT_ERASED_BYTE;
#endif

static smlm_ready_report_t report;

/* The engine for the program in the slot, with all the memory that is left. */
static smlm_engine_t *
engine_of(const smlm_config_t *config)
{
	smlm_engine_t *engine;

	/* The firmware's own fault: the board goes to its loader. */
	if (smlm_rp2040_init(&engine, config) != SMLM_OK)
		smlm_rp2040_force_reset();
	return (engine);
}

/* Writes what the console has room for, one report at most. */
static void
say(uint64_t now)
{
	const uint32_t opening = smlm_rp2040_console_opening();
	const char *bytes;
	size_t count, taken;

	do {
		bytes = smlm_ready_report_next(&report, now, opening, &count);
		if (bytes == NULL)
			return;
#ifndef SMLM_READY_SEED_WAITS
		taken = smlm_rp2040_console_offer(opening, bytes, count);
#else
		smlm_rp2040_console_write(bytes, count);
		taken = count;
#endif
		smlm_ready_report_took(&report, taken);
	} while (taken == count);
}

#ifdef SMLM_READY_WATCH_PIN
/* Counts the changes of the level that the pin is driven to. */
static void
watch(void)
{
	static bool high;
	const bool is = (smlm_rp2040_pin_levels() >> SMLM_READY_WATCH_PIN &
	    1u) != 0;

	if (is != high)
		smlm_rp2040_witness.value++;
	high = is;
}
#endif

/*
 * One pass: a grant of the program, if one runs, and what there is to say.  The
 * build takes what it reaches for running code and places the rest by that, so
 * it stays a function of its own.
 */
[[gnu::noinline]] static void
pass(smlm_engine_t *engine)
{
	uint64_t now, later, wake = SMLM_NEVER;

	smlm_rp2040_feed();
	smlm_rp2040_doorbell_clear();
	if (engine != NULL)
		wake = smlm_run(engine, GRANT, SMLM_NEVER).wake;
#ifdef SMLM_READY_WATCH_PIN
	watch();
#endif
#ifdef SMLM_READY_SEED_RECHECKS
	(void)smlm_ready_start(
	    (const uint8_t *)SMLM_SLOT_RP2040_HEADER_ADDRESS,
	    SMLM_SLOT_RP2040_ERASE_BYTES,
	    (const uint8_t *)SMLM_SLOT_RP2040_IMAGE_ADDRESS,
	    SMLM_SLOT_RP2040_CAPACITY);
#endif
	now = smlm_rp2040_now_us();
#ifdef SMLM_READY_SEED_FAULT
	/* Seeded fault: a load from an odd address, which HardFault takes. */
	if (now > SEED_FAULT_US)
		(void)*(volatile uint32_t *)((uintptr_t)&report + 1);
#endif
	say(now);
	later = smlm_ready_report_wake(&report, now);
	smlm_rp2040_idle_until(later < wake ? later : wake);
}

void
smlm_rp2040_main(void)
{
	const uint8_t *const header =
	    (const uint8_t *)SMLM_SLOT_RP2040_HEADER_ADDRESS;
	const uint8_t *const image =
	    (const uint8_t *)SMLM_SLOT_RP2040_IMAGE_ADDRESS;
	smlm_engine_t *engine = NULL;
	smlm_err err = SMLM_OK;
	smlm_ready_start_t start;
	smlm_config_t config;

	smlm_rp2040_witness.value = 0;
	smlm_rp2040_console_init();
#ifdef SMLM_READY_SEED_READS
	smlm_rp2040_console_discard();
#endif
	start = smlm_ready_start(header, SMLM_SLOT_RP2040_ERASE_BYTES, image,
	    SMLM_SLOT_RP2040_CAPACITY);
	smlm_rp2040_feed();
	if (!smlm_ready_config(smlm_rp2040_arena().bytes, smlm_kinds_table,
	    SMLM_KINDS_COUNT, &smlm_board, &config))
		smlm_rp2040_force_reset();
#ifdef SMLM_READY_WATCH_PIN
	smlm_rp2040_progress(config.normal_bytes);
#endif
	if (start.image.bytes != NULL) {
		engine = engine_of(&config);
		err = smlm_ready_load(engine, &start.image);
	}
	smlm_ready_report_begin(&report, identity, &config, PAUSE_US, &start,
	    engine, err);
	if (err != SMLM_OK)
		engine = NULL;
	for (;;)
		pass(engine);
}
