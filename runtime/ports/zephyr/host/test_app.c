/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF52840 Dongle's table, and the firmware that holds one program over it, on
 * a host: each name reaches its pad, true lights an LED and drives a contact high,
 * and the program's times are the kernel's ticks.  The clock here stands still but
 * for the idle, which moves it to the time that it is given.
 *
 *   test_app [BLINK NOTHING ARENA_BYTES]
 *
 * The images of the blink example and of a program that ends at once, both on LD1,
 * and the bytes of the arena that the firmware's configuration states.
 */

#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "app.h"
#include "app_image.h"
#include "board.h"
#include "input.h"
#include "pins.h"
#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"

enum { CHANGES = 9, IMAGE_BYTES = 65536, MOST_ARENA_BYTES = 262144 };

typedef enum pad { PAD_UNKNOWN, PAD_FREE, PAD_LOW, PAD_HIGH, PAD_INPUT } pad_t;

/* What became of the pads, and when: of the last pad that was driven. */
static pad_t pads[SMLM_ZEPHYR_PADS];
static struct {
	uint32_t	pad;
	bool		high;
	uint64_t	at;
} changes[CHANGES];
static uint32_t changed;

static uint64_t now, alarm_at = UINT64_MAX;
static jmp_buf ended;
static uint32_t flashes;

alignas(8) static uint8_t image[IMAGE_BYTES];
static size_t image_bytes;
alignas(8) static uint8_t arena[MOST_ARENA_BYTES];
static size_t arena_bytes;

const uint32_t smlm_zephyr_tick_hz = 32768;

#define	CHECK(condition)	check((condition), #condition, __LINE__)

static void
check(bool condition, const char *text, int line)
{
	if (condition)
		return;
	fprintf(stderr, "line %d: %s\n", line, text);
	exit(1);
}

/* ---- the glue ---- */

uint64_t
smlm_zephyr_now(void)
{
	return (now);
}

void
smlm_zephyr_alarm(uint64_t at)
{
	alarm_at = at;
}

bool
smlm_zephyr_alarm_set(void)
{
	return (alarm_at != UINT64_MAX);
}

void
smlm_zephyr_doorbell_ring(void)
{
}

void
smlm_zephyr_doorbell_clear(void)
{
}

void
smlm_zephyr_idle_until(uint64_t wake)
{
	CHECK(wake != UINT64_MAX);
	if (wake > now)
		now = wake;
}

smlm_zephyr_range_t
smlm_zephyr_arena(void)
{
	return ((smlm_zephyr_range_t){ .base = arena, .bytes = arena_bytes });
}

void
smlm_zephyr_pin_release(uint32_t pin)
{
	pads[pin] = PAD_FREE;
}

void
smlm_zephyr_pin_drive(uint32_t pin, bool high)
{
	pads[pin] = high ? PAD_HIGH : PAD_LOW;
	if (changed == CHANGES)
		longjmp(ended, 1);
	changes[changed].pad = pin;
	changes[changed].high = high;
	changes[changed++].at = now;
}

void
smlm_zephyr_pin_claim(uint32_t pin, bool up, bool down)
{
	CHECK(!(up && down));
	pads[pin] = PAD_INPUT;
}

bool
smlm_zephyr_pin_high(uint32_t pin)
{
	return (pads[pin] == PAD_HIGH);
}

void
smlm_zephyr_pin_ask(uint32_t pin, bool high)
{
	(void)pin;
	(void)high;
}

void
smlm_zephyr_pin_forget(uint32_t pin)
{
	(void)pin;
}

void
smlm_zephyr_app_failed(uint32_t count)
{
	flashes = count;
	longjmp(ended, 1);
}

smlm_image_t
smlm_zephyr_app_image(void)
{
	return ((smlm_image_t){ .bytes = image, .size = image_bytes });
}

/* ---- the table ---- */

/* The board's names that are no contact's, with their pads. */
static const struct {
	const char	*name;
	uint32_t	 pad;
	bool		 light;
} parts[] = {
	{ "LD1", 6, true },
	{ "LD2R", 8, true },
	{ "LD2G", 32 + 9, true },
	{ "LD2B", 12, true },
	{ "SW1", 32 + 6, false },
};

/* The pad that a name means, and whether it is a light. */
static uint32_t
pad_of(const char *name, bool *light)
{
	unsigned int port = 0, number = 0;

	for (size_t i = 0; i < sizeof(parts) / sizeof(parts[0]); i++)
		if (strcmp(name, parts[i].name) == 0) {
			*light = parts[i].light;
			return (parts[i].pad);
		}
	*light = false;
	CHECK(strlen(name) == 4 && sscanf(name, "%1u.%2u", &port, &number) == 2);
	return (port * 32 + number);
}

static void
test_output(const smlm_device_t *entry, uint32_t pad, bool light)
{
	const pad_t on = light ? PAD_LOW : PAD_HIGH;
	const pad_t off = light ? PAD_HIGH : PAD_LOW;

	changed = 0;
	entry->configure(entry->state, NULL, NULL,
	    SMLM_KINDS_END_Pin_output_low);
	CHECK(pads[pad] == PAD_FREE);
	(void)entry->calls[SMLM_KINDS_OPERATION_Pin_output_set](entry->state, 1,
	    0, 0);
	CHECK(pads[pad] == on);
	(void)entry->calls[SMLM_KINDS_OPERATION_Pin_output_set](entry->state, 0,
	    0, 0);
	CHECK(pads[pad] == off);
	entry->reset(entry->state);
	CHECK(pads[pad] == off);
	entry->configure(entry->state, NULL, NULL,
	    SMLM_KINDS_END_Pin_output_high);
	entry->reset(entry->state);
	CHECK(pads[pad] == on);
	entry->configure(entry->state, NULL, NULL,
	    SMLM_KINDS_END_Pin_output_release);
	entry->reset(entry->state);
	CHECK(pads[pad] == PAD_FREE);
}

static void
test_table(void)
{
	const smlm_kind_t *output =
	    &smlm_kinds_table[SMLM_KINDS_KIND_Pin_output];
	uint32_t outputs = 0, inputs = 0;

	for (uint32_t i = 0; i < smlm_board.device_count; i++) {
		const smlm_device_t *entry = &smlm_board.devices[i];
		bool light;
		const uint32_t pad = pad_of(entry->name, &light);

		CHECK(pad < SMLM_ZEPHYR_PADS);
		CHECK(smlm_board.units[entry->unit].pins[0] == pad);
		if (entry->kind == output) {
			test_output(entry, pad, light);
			outputs++;
		} else {
			CHECK(!light);
			inputs++;
		}
	}
	/* Four lights, 13 contacts of the edge and nine points of the back. */
	CHECK(outputs == 4 + 13 + 9 && inputs == 13 + 9 + 1);
	puts("the table");
}

/* ---- the firmware ---- */

static void
read_image(const char *path)
{
	FILE *file = fopen(path, "rb");

	CHECK(file != NULL);
	image_bytes = fread(image, 1, sizeof(image), file);
	CHECK(image_bytes != 0 && image_bytes < sizeof(image) && !ferror(file));
	(void)fclose(file);
}

/* Runs the firmware until it shows a failure or a pad has changed often. */
static void
run(void)
{
	smlm_zephyr_quiesce();
	changed = 0;
	flashes = 0;
	now = 5;
	if (setjmp(ended) == 0)
		smlm_zephyr_main();
}

static void
test_firmware(const char *blink, const char *nothing)
{
	read_image(blink);
	run();
	CHECK(flashes == 0 && changed == CHANGES);
	/* A quarter of a second is 8,192 ticks: never less, and two more at most. */
	for (uint32_t i = 0; i < CHANGES; i++) {
		CHECK(changes[i].pad == SMLM_ZEPHYR_LD1);
		CHECK(changes[i].high == (i % 2 != 0));
		CHECK(i == 0 || (changes[i].at >= changes[i - 1].at + 8192 &&
		    changes[i].at <= changes[i - 1].at + 8194));
	}
	puts("blink");
	image[image_bytes / 2] ^= 1;
	run();
	CHECK(flashes == SMLM_ZEPHYR_APP_REFUSED && changed == 0);
	puts("a refused program");
	read_image(nothing);
	run();
	CHECK(flashes == SMLM_ZEPHYR_APP_ENDED && changed == 1);
	CHECK(changes[0].pad == SMLM_ZEPHYR_LD1 && !changes[0].high);
	puts("a program that ends");
}

int
main(int argc, char *argv[])
{
	test_table();
	if (argc == 4) {
		arena_bytes = strtoul(argv[3], NULL, 10);
		CHECK(arena_bytes != 0 && arena_bytes <= sizeof(arena));
		test_firmware(argv[1], argv[2]);
	}
	return (0);
}
