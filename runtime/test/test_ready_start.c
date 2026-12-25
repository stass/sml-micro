/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the ready-made firmware decides at its start: every state of the slot, an
 * image that differs from its header's digest in any one byte, and the engine
 * that has what the board leaves of an arena.  The image lies in a block of its
 * own, so that a read past it is found.
 */

#include <stdlib.h>
#include <string.h>

#include "sha256.h"
#include "smlm_kinds.h"
#include "start.h"
#include "unit.h"

enum {
	UNIT_BYTES = SMLM_SLOT_RP2040_ERASE_BYTES,
	CAPACITY = SMLM_SLOT_RP2040_CAPACITY,
	IMAGE_BYTES = 77,
	ARENA_BYTES = 1 << 16,
};

/* A slot with an image of size bytes and the header that names it. */
typedef struct {
	uint8_t	unit[UNIT_BYTES];
	uint8_t	*image;
	size_t	 size;
} slot_t;

static void
write_slot(slot_t *slot, uint32_t length)
{
	smlm_slot_header_fields_t fields = { .magic = SMLM_SLOT_MAGIC,
	    .format = SMLM_SLOT_FORMAT, .length = length };

	slot->size = length;
	slot->image = smlm_unit_alloc(length);
	for (uint32_t i = 0; i < length; i++)
		slot->image[i] = (uint8_t)(i * 7);
	smlm_sha256(slot->image, length, fields.digest);
	memset(slot->unit, SMLM_SLOT_ERASED_BYTE, UNIT_BYTES);
	smlm_slot_put_header(slot->unit, &fields);
}

static smlm_ready_start_t
start_of(const slot_t *slot)
{
	return (smlm_ready_start(slot->unit, UNIT_BYTES, slot->image, CAPACITY));
}

/* A whole program, of any length up to the capacity, is the one to load. */
static void
test_present(smlm_unit_t *unit)
{
	static const uint32_t lengths[] = { 1, 55, 56, 64, IMAGE_BYTES,
	    CAPACITY };
	smlm_ready_start_t start;
	slot_t slot;

	for (size_t i = 0; i < sizeof(lengths) / sizeof(lengths[0]); i++) {
		write_slot(&slot, lengths[i]);
		start = start_of(&slot);
		SMLM_CHECK_EQ(unit, start.slot, SMLM_SLOT_SLOT_STATE_PRESENT);
		SMLM_CHECK(unit, start.image.bytes == slot.image);
		SMLM_CHECK(unit, start.image.size == lengths[i]);
		SMLM_CHECK(unit, memcmp(start.digest,
		    slot.unit + SMLM_SLOT_HEADER_DIGEST_OFFSET,
		    sizeof(start.digest)) == 0);
		free(slot.image);
	}
}

/* Without a header, or with another's, no byte after the unit is looked at. */
static void
test_no_program(smlm_unit_t *unit)
{
	smlm_ready_start_t start;
	uint8_t header[UNIT_BYTES];

	memset(header, SMLM_SLOT_ERASED_BYTE, UNIT_BYTES);
	start = smlm_ready_start(header, UNIT_BYTES, NULL, CAPACITY);
	SMLM_CHECK_EQ(unit, start.slot, SMLM_SLOT_SLOT_STATE_NONE);
	SMLM_CHECK(unit, start.image.bytes == NULL);
	memset(header, 'x', UNIT_BYTES);
	start = smlm_ready_start(header, UNIT_BYTES, NULL, CAPACITY);
	SMLM_CHECK_EQ(unit, start.slot, SMLM_SLOT_SLOT_STATE_FOREIGN);
	SMLM_CHECK(unit, start.image.bytes == NULL);
}

/* A length past the slot is no header, whatever the length says. */
static void
test_too_long(smlm_unit_t *unit)
{
	static const uint32_t lengths[] = { CAPACITY + 1, 0x7FFFFFFF,
	    UINT32_MAX };
	smlm_ready_start_t start;
	slot_t slot;

	write_slot(&slot, IMAGE_BYTES);
	for (size_t i = 0; i < sizeof(lengths) / sizeof(lengths[0]); i++) {
		for (size_t b = 0; b < sizeof(uint32_t); b++)
			slot.unit[SMLM_SLOT_HEADER_LENGTH_OFFSET + b] =
			    (uint8_t)(lengths[i] >> 8 * b);
		start = smlm_ready_start(slot.unit, UNIT_BYTES, NULL, CAPACITY);
		SMLM_CHECK_EQ(unit, start.slot, SMLM_SLOT_SLOT_STATE_FOREIGN);
		SMLM_CHECK(unit, start.image.bytes == NULL);
	}
	free(slot.image);
}

/* One changed bit, of the image or of the digest, leaves no image to load. */
static void
test_damaged(smlm_unit_t *unit)
{
	smlm_ready_start_t start;
	slot_t slot;

	write_slot(&slot, IMAGE_BYTES);
	for (size_t i = 0; i < IMAGE_BYTES + SMLM_SHA256_BYTES; i++) {
		uint8_t *byte = i < IMAGE_BYTES ? &slot.image[i] :
		    &slot.unit[SMLM_SLOT_HEADER_DIGEST_OFFSET + i - IMAGE_BYTES];

		*byte ^= 0x10;
		start = start_of(&slot);
		*byte ^= 0x10;
		SMLM_CHECK_EQ(unit, start.slot, SMLM_SLOT_SLOT_STATE_PRESENT);
		SMLM_CHECK(unit, start.image.bytes == NULL);
		SMLM_CHECK(unit, start.image.size == 0);
	}
	free(slot.image);
}

static uint64_t
now([[maybe_unused]] void *ctx)
{
	return (0);
}

static void
alarm([[maybe_unused]] void *ctx, [[maybe_unused]] uint64_t at)
{
}

/* The engine takes the arena it was sized for, to the last bytes. */
static void
test_config(smlm_unit_t *unit)
{
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	const smlm_board_t board = { .device_count = 0 };
	const uint8_t junk[] = "not an image";
	const smlm_image_t image = { .bytes = junk, .size = sizeof(junk) };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_engine_t *engine;
	smlm_config_t config;

	for (size_t less = 0; less < 2 * SMLM_ARENA_ALIGN; less++) {
		SMLM_CHECK(unit, smlm_ready_config(ARENA_BYTES - less,
		    smlm_kinds_table, SMLM_KINDS_COUNT, &board, &config));
		SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &config),
		    SMLM_OK);
		SMLM_CHECK(unit, arena.bytes <= ARENA_BYTES - less &&
		    arena.bytes > ARENA_BYTES - less - SMLM_ARENA_ALIGN);
	}
	SMLM_CHECK(unit, smlm_ready_config(ARENA_BYTES, smlm_kinds_table,
	    SMLM_KINDS_COUNT, &board, &config));
	arena.bytes = ARENA_BYTES;
	arena.base = smlm_unit_alloc(ARENA_BYTES);
	SMLM_CHECK_EQ(unit, smlm_init(&engine, &arena, 1, &config, &port),
	    SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_ready_load(engine, &image), SMLM_ERR_IMAGE);
	free(arena.base);
	SMLM_CHECK(unit, !smlm_ready_config(64, smlm_kinds_table,
	    SMLM_KINDS_COUNT, &board, &config));
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_present),
	SMLM_UNIT_CASE(test_no_program),
	SMLM_UNIT_CASE(test_too_long),
	SMLM_UNIT_CASE(test_damaged),
	SMLM_UNIT_CASE(test_config),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
