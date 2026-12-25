/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "start.h"
#include "sha256.h"

static_assert(SMLM_SHA256_BYTES == SMLM_SLOT_HEADER_DIGEST_SIZE);

smlm_ready_start_t
smlm_ready_start(const uint8_t *unit, size_t unit_bytes, const uint8_t *image,
    uint32_t capacity)
{
	smlm_ready_start_t start = { .image = { .bytes = NULL } };
	uint8_t digest[SMLM_SHA256_BYTES];
	smlm_slot_program_t program;

	start.slot = smlm_slot_read_header(unit, unit_bytes, capacity, &program);
	if (start.slot != SMLM_SLOT_SLOT_STATE_PRESENT)
		return (start);
	__builtin_memcpy(start.digest, program.digest, sizeof(start.digest));
	smlm_sha256(image, program.length, digest);
#ifndef SMLM_READYMADE_SEED_DIGEST
	/* Seeded fault: without this, bytes that nobody meant are a program. */
	if (__builtin_memcmp(digest, start.digest, sizeof(digest)) != 0)
		return (start);
#endif
	start.image = (smlm_image_t){ .bytes = image, .size = program.length };
	return (start);
}

bool
smlm_ready_config(size_t arena_bytes, const smlm_kind_t *kinds,
    uint32_t kind_count, const smlm_board_t *board, smlm_config_t *out)
{
	smlm_config_t config = { .apps = 1, .kinds = kinds,
	    .kind_count = kind_count, .board = board };
	smlm_arena_t tables = { .memory_class = SMLM_MEMORY_NORMAL };
	size_t left;

	if (smlm_size_arenas(&tables, 1, &config) != SMLM_OK ||
	    tables.bytes >= arena_bytes)
		return (false);
	left = arena_bytes - tables.bytes;
	left -= left % SMLM_ARENA_ALIGN;
	config.normal_bytes = left < UINT32_MAX ? (uint32_t)left :
	    UINT32_MAX - UINT32_MAX % SMLM_ARENA_ALIGN;
	*out = config;
	return (true);
}

smlm_err
smlm_ready_load(smlm_engine_t *engine, const smlm_image_t *image)
{
	const smlm_policy_t policy = { .entry_count = SMLM_EVERY_ENTRY };
	const smlm_err err = smlm_load(engine, image, &policy, NULL);

	return (err == SMLM_OK ? smlm_start(engine) : err);
}
