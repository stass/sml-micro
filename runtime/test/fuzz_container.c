/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the container reader (fuzz_container.h).  It aborts
 * where the reader breaks a promise of container.h:
 *
 *   - a refusal is one of the rules and leaves *out unchanged;
 *   - an accepted image's sections lie inside its bytes, after the header
 *     and the directory,
 *     on the alignment and disjoint, so no reader of a section can be led
 *     outside the image or into another section;
 *   - the answer is the same on a second read.
 *
 * Then it loads the image, its CRC corrected so that the engine that makes
 * the inputs reaches past it, starts it and runs it on a little fuel, and
 * aborts where the loader breaks a promise of smlmicro.h:
 *
 *   - a refused load leaves the engine's tables as they were;
 *   - no byte of the image is written, whatever its process does.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container.h"
#include "defs.h"
#include "engine.h"
#include "fuzz_container.h"
#include "smlm_image.h"
#include "smlmicro.h"

/* The shares of the engine an input is loaded into, its runs and their fuel. */
#define	FAST_SHARE	16384u
#define	NORMAL_SHARE	32768u
#define	RUNS		4
#define	RUN_FUEL	2048u

static uint64_t
now(void *ctx)
{
	return (*(const uint64_t *)ctx);
}

static void
alarm_none(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* Writes the CRC of the image of size bytes, at least a header, in place. */
static void
correct_crc(uint8_t *image, size_t size)
{
	uint8_t *at = image + SMLM_IMAGE_HEADER_CRC32_OFFSET;
	uint32_t crc = UINT32_MAX;

	memset(at, 0, SMLM_IMAGE_HEADER_CRC32_SIZE);
	for (size_t i = 0; i < size; i++) {
		crc ^= image[i];
		for (int bit = 0; bit < 8; bit++)
			crc = crc >> 1 ^ (crc & 1 ? 0xedb88320u : 0);
	}
	for (int i = 0; i < SMLM_IMAGE_HEADER_CRC32_SIZE; i++)
		at[i] = (uint8_t)(~crc >> 8 * i);
}

/*
 * Loads and runs a copy of the image in arenas of exactly their sizes, on a clock
 * that goes to the wake time of each run, so that what waits for one goes on.
 */
static void
check_load(const uint8_t *data, size_t size)
{
	const smlm_config_t cfg = { .apps = 1, .fast_bytes = FAST_SHARE,
	    .normal_bytes = NORMAL_SHARE };
	uint64_t clock = 0, wake;
	const smlm_port_t port = { .ctx = &clock, .now = now,
	    .alarm = alarm_none, .tick_hz = 1000000 };
	smlm_arena_t arenas[2];
	smlm_engine_t *e;
	smlm_layout_t layout;
	smlm_image_t image;
	uint8_t *bytes, *copy, *fast, *normal, *tables;

	bytes = malloc(size);
	copy = malloc(size);
	fast = aligned_alloc(SMLM_ARENA_ALIGN, smlm_required(&cfg,
	    SMLM_MEMORY_FAST));
	normal = aligned_alloc(SMLM_ARENA_ALIGN, smlm_required(&cfg,
	    SMLM_MEMORY_NORMAL));
	if (!smlm_engine_layout(&cfg, SIZE_MAX, &layout))
		abort();
	tables = malloc(layout.tables_end);
	if (bytes == NULL || copy == NULL || fast == NULL || normal == NULL ||
	    tables == NULL)
		abort();
	memcpy(bytes, data, size);
	correct_crc(bytes, size);
	memcpy(copy, bytes, size);
	arenas[0] = (smlm_arena_t){ .base = fast,
	    .bytes = smlm_required(&cfg, SMLM_MEMORY_FAST),
	    .memory_class = SMLM_MEMORY_FAST };
	arenas[1] = (smlm_arena_t){ .base = normal,
	    .bytes = smlm_required(&cfg, SMLM_MEMORY_NORMAL),
	    .memory_class = SMLM_MEMORY_NORMAL };
	if (smlm_init(&e, arenas, 2, &cfg, &port) != SMLM_OK)
		abort();
	memcpy(tables, normal, layout.tables_end);
	image = (smlm_image_t){ .bytes = bytes, .size = size };
	if (smlm_load(e, &image, NULL, NULL) != SMLM_OK) {
		if (memcmp(tables, normal, layout.tables_end) != 0)
			abort();
	} else {
		if (smlm_start(e) != SMLM_OK)
			abort();
		for (int i = 0; i < RUNS; i++) {
			wake = smlm_run(e, RUN_FUEL, SMLM_NEVER).wake;
			if (wake != SMLM_NEVER && wake > clock)
				clock = wake;
		}
	}
	if (memcmp(copy, bytes, size) != 0)
		abort();
	free(tables);
	free(normal);
	free(fast);
	free(copy);
	free(bytes);
}

static void
check_sections(const uint8_t *image, size_t size, const smlm_container_t *c)
{
	/* Accepted, so the header and its section count are present. */
	const size_t dir_end = SMLM_IMAGE_HEADER_SIZE +
	    SMLM_IMAGE_DIRECTORY_RECORD_SIZE *
	    ((size_t)image[SMLM_IMAGE_HEADER_SECTION_COUNT_OFFSET] |
	    (size_t)image[SMLM_IMAGE_HEADER_SECTION_COUNT_OFFSET + 1] << 8);

	for (size_t k = 0; k < SMLM_IMAGE_SECTION_KIND_COUNT; k++) {
		const smlm_container_section_t *s = &c->sections[k];
		size_t at;

		if (s->bytes < image || s->bytes > image + size)
			abort();
		at = (size_t)(s->bytes - image);
		if (s->size > size - at)
			abort();
		if (s->size == 0)
			continue;
		if (at < dir_end ||
		    at % SMLM_IMAGE_ALIGNMENT != 0)
			abort();
		for (size_t j = 0; j < k; j++) {
			const smlm_container_section_t *t = &c->sections[j];

			if (t->size != 0 && s->bytes < t->bytes + t->size &&
			    t->bytes < s->bytes + s->size)
				abort();
		}
	}
}

smlm_container_rule_t
smlm_fuzz_container(const uint8_t *data, size_t size)
{
	smlm_container_t out, untouched;
	smlm_container_rule_t rule;
	uint8_t *image;

	if (size > SMLM_FUZZ_CONTAINER_MAX_INPUT)
		size = SMLM_FUZZ_CONTAINER_MAX_INPUT;
	/* An allocation of exactly the input, so a read past it reports. */
	image = malloc(size != 0 ? size : 1);
	if (image == NULL)
		abort();
	memcpy(image, data, size);
	memset(&out, 0xEE, sizeof(out));
	untouched = out;

	rule = smlm_container_read(image, size, &out);
	if (rule > SMLM_CONTAINER_RULE_LAST)
		abort();
	if (rule != SMLM_CONTAINER_ACCEPTED &&
	    memcmp(&out, &untouched, sizeof(out)) != 0)
		abort();
	if (rule == SMLM_CONTAINER_ACCEPTED)
		check_sections(image, size, &out);
	if (smlm_container_read(image, size, &out) != rule)
		abort();
	free(image);
	if (size >= SMLM_IMAGE_HEADER_SIZE)
		check_load(data, size);
	return (rule);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	(void)smlm_fuzz_container(data, size);
	return (0);
}
