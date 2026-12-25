/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * An output pin that a program blinks (port_test.h): the process of an image
 * written by hand (blink_images.h) sets the pin at each tick of its timer and
 * then faults, and the pin is read back throughout.  The engine has the board's
 * own table, and the pin is bound by its printed name's entry.  Not driven
 * before the first set, it must change at each tick, one period apart, and come
 * to its end policy when its holder has ended, under each policy, from the level
 * that the policy changes and, for the one that keeps a level, from both.
 * Before them, a pin that other code left in any state must be configured to be
 * driven by nothing, and then follow the driver.  After them, the program written
 * in SM whose project file names the pin, and the refusals of a pin in use and of
 * one that the board lacks; and that program with each end policy stated in its
 * project file, by each way that a holder ends: it returns, it faults, and the
 * host gives up its engine.
 *
 * Seeds: SMLM_BLINK_SEED_HELD binds the pin under a policy that leaves it as it
 * is, and SMLM_BLINK_SEED_UNNAMED gives it a driver of this file's, whose
 * functions the targets of the stack bound do not name.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "blink_images.h"
#include "engine.h"
#include "pins.h"
#include "port_test.h"
#include "refusal_text.h"
#include "smlm_isa.h"

enum {
	GRANT = 1000,
	/* Room for the app, its load's working memory included. */
	APP_BYTES = 1 << 14,
	/* How far a period may part from its length: a part in so many. */
	PERIOD_PARTS = 50,
	/* More changes than any image makes. */
	CHANGES = 8,
	/* How often the board's table is checked for its time. */
	CHECKS = 64,
	/*
	 * The changes seen of the program written in SM: of its five sets, the
	 * last and the release at its end are one run.
	 */
	ASKED_CHANGES = 4,
	/* More than a line of a refusal has. */
	LINE = 1024,
	/* What the console is given of one at a time, less than its own bound. */
	PIECE = 128,
};

typedef struct {
	const char			*name;
	const smlm_blink_image_t	*image;
	uint32_t			 end;
	bool				 ends_driven;
	bool				 ends_high;
} case_t;

/*
 * A program written in SM whose project file states an end policy: what its image
 * is found by; the changes of the pin that are seen, after which the engine is
 * given up where the program has not ended; and how the pin is left.
 */
typedef struct {
	const char	*name;
	const char	*end;
	const char	*entry;
	uint32_t	 result;
	uint32_t	 changes;
	bool		 driven;
	bool		 high;
} asked_end_t;

/* The result of a process whose engine is given up before it ends. */
#define	GIVEN_UP	UINT32_MAX

/* What the pin did: its level, low while it is not driven, and its changes. */
typedef struct {
	bool		high;
	uint32_t	changes;
	uint64_t	at[CHANGES];
} seen_t;

#ifdef SMLM_BLINK_SEED_UNNAMED
static uint64_t
unnamed_call(void *state, uint32_t first, uint32_t second, uint32_t third)
{
	(void)state;
	(void)second;
	(void)third;
	return (first);
}

static smlm_device_call_t *const unnamed_calls[SMLM_KINDS_OPERATIONS_Pin_output] = {
	unnamed_call };
#endif

/* The entry of the pin that blinks, by its place, and the pin. */
static uint32_t blinking;

static uint32_t
pin(void)
{
	return (smlm_board.units[smlm_board.devices[blinking].unit].pins[0]);
}

static bool
same(const char *a, const char *b)
{
	while (*a == *b && *a != '\0')
		a++, b++;
	return (*a == *b);
}

static bool
find_pin(void)
{
	while (blinking < smlm_board.device_count &&
	    !same(smlm_board.devices[blinking].name, smlm_port_test_pin_name))
		blinking++;
	return (blinking < smlm_board.device_count ||
	    smlm_port_test_fail("board", "no entry", 0));
}

/* An engine with the board's table. */
static smlm_engine_t *
engine_of(void)
{
	smlm_config_t config = { .apps = 1, .normal_bytes = APP_BYTES,
	    .kinds = smlm_kinds_table, .kind_count = SMLM_KINDS_COUNT,
	    .board = &smlm_board };

#ifdef SMLM_BLINK_SEED_UNNAMED
	static smlm_device_t unnamed;
	static smlm_board_t board;

	unnamed = smlm_board.devices[blinking];
	unnamed.calls = unnamed_calls;
	board = smlm_board;
	board.devices = &unnamed;
	board.device_count = 1;
	config.board = &board;
#endif
	return (smlm_port_test_engine(&config));
}

/* Looks at the pin, and keeps when it changed. */
static bool
look(const case_t *c, seen_t *seen)
{
	const bool high = smlm_port_test_pin_driven(pin()) &&
	    smlm_port_test_pin_high(pin());

	if (high == seen->high)
		return (true);
	if (seen->changes == CHANGES)
		return (smlm_port_test_fail(c->name, "changes", CHANGES));
	seen->high = high;
	seen->at[seen->changes++] = smlm_port_test_now();
	return (true);
}

/*
 * Starts what engine has loaded, and looks at the pin until nothing is left or it
 * has changed until times.
 */
static bool
runs(const case_t *c, smlm_engine_t *engine, seen_t *seen, uint32_t until)
{
	const smlm_err err = smlm_start(engine);
	smlm_result_t run;

	if (err != SMLM_OK)
		return (smlm_port_test_fail(c->name, "start", err));
	if (smlm_port_test_pin_driven(pin()))
		return (smlm_port_test_fail(c->name, "driven at the start", 0));
	do {
		run = smlm_run(engine, GRANT, SMLM_NEVER);
		if (!look(c, seen))
			return (false);
		if (seen->changes == until)
			return (true);
	} while (run.reason == SMLM_RUN_GRANT ||
	    (run.reason == SMLM_RUN_IDLE && run.wake != SMLM_NEVER));
	return (run.reason == SMLM_RUN_IDLE ||
	    smlm_port_test_fail(c->name, "run stopped", run.reason));
}

static bool
blink(const case_t *c, smlm_engine_t *engine, seen_t *seen)
{
	const smlm_binding_t binding = { .field = BLINK_FIELD,
	    .end = c->end, .device = blinking };
	const smlm_policy_t policy = { .bindings = &binding,
	    .binding_count = 1 };
	const smlm_image_t image = { .bytes = c->image->image,
	    .size = c->image->bytes };
	const smlm_err err = smlm_load(engine, &image, &policy, NULL);

	return (err == SMLM_OK ? runs(c, engine, seen, UINT32_MAX) :
	    smlm_port_test_fail(c->name, "load", err));
}

/* Whether the process ended by the fault that its image makes. */
static bool
faulted(const case_t *c, const smlm_engine_t *engine)
{
	const uint32_t *stack;
	smlm_call_t end;

	if (!smlm_engine_ended(engine, 0, 0, &end, &stack))
		return (smlm_port_test_fail(c->name, "not ended", 0));
	return ((end.result == SMLM_ISA_RESULT_FAULTED &&
	    end.fault == SMLM_ISA_FAULT_BOUNDS) ||
	    smlm_port_test_fail(c->name, "ended by", (uint32_t)end.result));
}

/* Whether the changes came one period apart, where the clock is the board's. */
static bool
in_time(const case_t *c, const seen_t *seen)
{
	const uint32_t period = BLINK_PERIOD_US / 1000 * smlm_port_test_ms;
	uint32_t took;

	for (uint32_t i = 1; smlm_port_test_board_clock && i < seen->changes;
	    i++) {
		took = (uint32_t)(seen->at[i] - seen->at[i - 1]);
		if (took < period - period / PERIOD_PARTS ||
		    took > period + period / PERIOD_PARTS)
			return (smlm_port_test_fail(c->name, "period", took));
	}
	return (true);
}

/*
 * The pin, once spoiled, is configured and is then driven by nothing; and it is
 * driven to the level of its end policy when it is reset.
 */
static bool
configures_spoiled(bool written)
{
	const smlm_device_t *device = &smlm_board.devices[blinking];

	smlm_port_test_pin_spoil(pin(), written);
	smlm_pin_configure(device->state, NULL, NULL, written ?
	    SMLM_KINDS_END_Pin_output_low : SMLM_KINDS_END_Pin_output_high);
	if (smlm_port_test_pin_driven(pin()))
		return (false);
	smlm_pin_reset(device->state);
	return (smlm_port_test_pin_driven(pin()) &&
	    smlm_port_test_pin_high(pin()) != written);
}

static bool
test_spoiled_pin(void)
{
	return (smlm_port_test_report("spoiled_pin",
	    configures_spoiled(false) && configures_spoiled(true)));
}

/* The time that the checks of the board's table take, in ticks for them all. */
static void
time_checks(void)
{
	const smlm_config_t with = { .apps = 1, .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .board = &smlm_board };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	const uint64_t from = smlm_port_test_now();

	for (uint32_t i = 0; i < CHECKS; i++)
		(void)smlm_size_arenas(&arena, 1, &with);
	smlm_port_test_value("board", "entries", smlm_board.device_count);
	smlm_port_test_value("board", "ticks of 64 checks",
	    (uint32_t)(smlm_port_test_now() - from));
	smlm_port_test_value("board", "ticks of a millisecond",
	    smlm_port_test_ms);
}

static bool
test_pin(const case_t *c)
{
	/* The image's first set is of the high level, its last of this. */
	const bool last = c->image->sets % 2 != 0;
	const uint32_t expected = c->image->sets +
	    (last != c->ends_high ? 1 : 0);
	smlm_engine_t *engine = engine_of();
	seen_t seen = { .high = false };

	if (engine == NULL)
		return (false);
	if (!blink(c, engine, &seen) || !faulted(c, engine))
		return (false);
	smlm_port_test_value(c->name, "changes of the pin", seen.changes);
	smlm_port_test_value(c->name, "pin after the fault", seen.high);
	if (seen.changes != expected)
		return (smlm_port_test_fail(c->name, "changes, not",
		    expected));
	if (seen.high != c->ends_high)
		return (smlm_port_test_fail(c->name, "the end policy's level",
		    c->ends_high));
	if (smlm_port_test_pin_driven(pin()) != c->ends_driven)
		return (smlm_port_test_fail(c->name, "driven, not",
		    c->ends_driven));
	smlm_port_test_quiesce();
	return (smlm_port_test_report(c->name, in_time(c, &seen)));
}

/*
 * A line on the console, as several where it is longer than a piece: a refusal
 * can list every pin of a board.
 */
static void
say_pieces(const char *line)
{
	char piece[PIECE + 1];
	size_t length;

	while (*line != '\0') {
		for (length = 0; length < PIECE && line[length] != '\0'; length++)
			piece[length] = line[length];
		piece[length] = '\0';
		smlm_port_test_say(piece);
		line += length;
	}
}

/*
 * The refusal, on the console, of an app that policy lets ask for any pin: by
 * rule, with the holder of what it asked for.
 */
static bool
refused(smlm_engine_t *engine, const smlm_image_t *image,
    const smlm_policy_t *policy, uint32_t rule, uint32_t holder)
{
	static const char *const nouns[SMLM_KINDS_COUNT] = {
		[SMLM_KINDS_KIND_Pin_output] = "output pin" };
	static char line[LINE];
	const smlm_refusal_words_t words = { .kinds = smlm_kinds_table,
	    .board = &smlm_board, .nouns = nouns, .app = "lamp",
	    .holder = "blink" };
	smlm_health_report_t report;

	if (smlm_load(engine, image, policy, NULL) != SMLM_ERR_CATALOG)
		return (smlm_port_test_fail("asked", "not refused", rule));
	smlm_health(engine, &report);
	smlm_refusal_put(&report.refusal, &words, line, sizeof(line));
	say_pieces(line);
	return ((report.refusal.rule == rule &&
	    report.refusal.holder == holder) ||
	    smlm_port_test_fail("asked", "rule", report.refusal.rule));
}

/* The image that asks for the pin of a name and an end policy, or no bytes. */
static smlm_image_t
asking_for(const char *name, const char *end, const char *entry)
{
	for (size_t i = 0; i < smlm_blink_asked_count; i++)
		if (same(smlm_blink_asked[i].pin, name) &&
		    same(smlm_blink_asked[i].end, end) &&
		    same(smlm_blink_asked[i].entry, entry))
			return ((smlm_image_t){ .bytes = smlm_blink_asked[i].image,
			    .size = smlm_blink_asked[i].bytes });
	return ((smlm_image_t){ .size = 0 });
}

/*
 * A program written in SM whose image asks for the pin by its printed name,
 * under a policy that lets it: its load, timed, drives nothing; a second one is
 * refused, and one that asks for a pin that no board has; and the pin changes at
 * each set, and is released.
 */
static bool
test_asked(const smlm_image_t *image)
{
	const case_t c = { .name = "asked" };
	const smlm_policy_t policy = { .entry_count = SMLM_EVERY_ENTRY };
	const smlm_image_t unknown = asking_for(BLINK_NO_PIN, BLINK_NO_END,
	    BLINK_FIRST_ENTRY);
	const smlm_config_t config = { .apps = 2, .normal_bytes = 2 * APP_BYTES,
	    .kinds = smlm_kinds_table, .kind_count = SMLM_KINDS_COUNT,
	    .board = &smlm_board };
	smlm_engine_t *engine = smlm_port_test_engine(&config);
	seen_t seen = { .high = false };
	uint64_t from;
	uint32_t took;
	smlm_err err;

	if (engine == NULL)
		return (false);
	from = smlm_port_test_now();
	err = smlm_load(engine, image, &policy, NULL);
	took = (uint32_t)(smlm_port_test_now() - from);
	if (err != SMLM_OK)
		return (smlm_port_test_fail(c.name, "load", err));
	smlm_port_test_value(c.name, "bytes of the image",
	    (uint32_t)image->size);
	smlm_port_test_value(c.name, "ticks of the load", took);
	if (!refused(engine, image, &policy, SMLM_RULE_REQUESTED_PLACES_TAKEN,
	    SMLM_HOLDER_APP) ||
	    !refused(engine, &unknown, &policy, SMLM_RULE_REQUEST_FINDS_NO_ENTRY,
	    SMLM_HOLDER_NONE) ||
	    !runs(&c, engine, &seen, UINT32_MAX))
		return (false);
	smlm_port_test_value(c.name, "changes of the pin", seen.changes);
	if (smlm_port_test_pin_driven(pin()))
		return (smlm_port_test_fail(c.name, "driven at the end", 0));
	smlm_port_test_quiesce();
	return (smlm_port_test_report(c.name,
	    seen.changes == ASKED_CHANGES));
}

/* The pin comes to the end policy that the project file states. */
static bool
test_asked_end(const asked_end_t *a)
{
	const case_t c = { .name = a->name };
	const smlm_policy_t policy = { .entry_count = SMLM_EVERY_ENTRY };
	const smlm_image_t image = asking_for(smlm_port_test_pin_name, a->end,
	    a->entry);
	const uint32_t *stack;
	smlm_engine_t *engine = engine_of();
	smlm_call_t end = { .fault = 0 };
	seen_t seen = { .high = false };
	smlm_err err;
	bool high;

	if (engine == NULL)
		return (false);
	err = smlm_load(engine, &image, &policy, NULL);
	if (err != SMLM_OK)
		return (smlm_port_test_fail(a->name, "load", err));
	if (!runs(&c, engine, &seen, a->result == GIVEN_UP ? a->changes :
	    UINT32_MAX))
		return (false);
	if (smlm_engine_ended(engine, 0, 0, &end, &stack) !=
	    (a->result != GIVEN_UP) ||
	    (a->result != GIVEN_UP && (uint32_t)end.result != a->result))
		return (smlm_port_test_fail(a->name, "ended by",
		    (uint32_t)end.result));
	if (a->result == GIVEN_UP)
		smlm_reset_devices(engine);
	if (seen.changes != a->changes)
		return (smlm_port_test_fail(a->name, "changes of the pin",
		    seen.changes));
	high = smlm_port_test_pin_high(pin());
	smlm_port_test_value(a->name, "driven",
	    smlm_port_test_pin_driven(pin()));
	smlm_port_test_value(a->name, "high", high);
	smlm_port_test_quiesce();
	return (smlm_port_test_report(a->name,
	    smlm_port_test_pin_driven(pin()) == a->driven &&
	    (!a->driven || high == a->high)));
}

/*
 * The images that ask for this board's pin, or none of any.  Each policy finds
 * the pin at the level that it changes, or keeps the one that is not a released
 * pin's.  The change that a policy makes in the run of the last set is not seen.
 */
static bool
test_asked_images(void)
{
	static const asked_end_t ends[] = {
		{ "release_returned", "release", "main",
		    SMLM_ISA_RESULT_RETURNED, 4, false, false },
		{ "low_returned", "low", "main",
		    SMLM_ISA_RESULT_RETURNED, 4, true, false },
		{ "high_returned", "high", "returnsOff",
		    SMLM_ISA_RESULT_RETURNED, 3, true, true },
		{ "hold_returned", "hold", "main",
		    SMLM_ISA_RESULT_RETURNED, 5, true, true },
		{ "release_faulted", "release", "faultsOn",
		    SMLM_ISA_RESULT_FAULTED, 4, false, false },
		{ "low_faulted", "low", "faultsOn",
		    SMLM_ISA_RESULT_FAULTED, 4, true, false },
		{ "high_faulted", "high", "faultsOff",
		    SMLM_ISA_RESULT_FAULTED, 3, true, true },
		{ "hold_faulted", "hold", "faultsOff",
		    SMLM_ISA_RESULT_FAULTED, 4, true, false },
		{ "release_given_up", "release", "main", GIVEN_UP, 1, false,
		    false },
		{ "low_given_up", "low", "main", GIVEN_UP, 1, true, false },
		{ "high_given_up", "high", "returnsOff", GIVEN_UP, 2, true,
		    true },
		{ "hold_given_up", "hold", "main", GIVEN_UP, 1, true, true },
	};
	const smlm_image_t image = asking_for(smlm_port_test_pin_name,
	    BLINK_NO_END, BLINK_FIRST_ENTRY);

	if (smlm_blink_asked_count == 0)
		return (true);
	if (image.size == 0)
		return (smlm_port_test_fail("asked", "no image for the pin", 0));
	if (!test_asked(&image))
		return (false);
	for (size_t i = 0; i < sizeof(ends) / sizeof(ends[0]); i++)
		if (!test_asked_end(&ends[i]))
			return (false);
	return (true);
}

/* No device interrupts here. */
void
smlm_port_test_device_irq(void)
{
}

bool
smlm_port_test_run(void)
{
	static const case_t cases[] = {
		{ "board_led", &smlm_blink_ends_high,
#ifndef SMLM_BLINK_SEED_HELD
		    SMLM_KINDS_END_Pin_output_release,
#else
		    SMLM_KINDS_END_Pin_output_hold,
#endif
		    false, false },
		{ "ends_high", &smlm_blink_ends_low,
		    SMLM_KINDS_END_Pin_output_high, true, true },
		{ "holds_high", &smlm_blink_ends_high,
		    SMLM_KINDS_END_Pin_output_hold, true, true },
		{ "holds_low", &smlm_blink_ends_low,
		    SMLM_KINDS_END_Pin_output_hold, true, false },
		{ "ends_low", &smlm_blink_ends_high,
		    SMLM_KINDS_END_Pin_output_low, true, false },
	};

	if (!find_pin() || !test_spoiled_pin())
		return (false);
	time_checks();
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
		if (!test_pin(&cases[i]))
			return (false);
	if (!test_asked_images())
		return (false);
	/* Left as a reset of the board leaves it. */
	smlm_pin_release(pin());
	return (true);
}
