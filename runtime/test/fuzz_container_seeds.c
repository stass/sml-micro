/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the container fuzz target (fuzz_container.h),
 * every sample of container_samples.h and an app of each program of
 * spec/isa that fits one, with a process class, and the apps of
 * exchange_samples.h, one new file each under the directory its command line
 * names.
 */

#include <stdbool.h>
#include <stdio.h>

#include "assembly.h"
#include "container_samples.h"
#include "exchange_samples.h"
#include "fixture_hex.h"
#include "sample_devices.h"
#include "smlm_admission_vectors.h"

/* Writes the size bytes at image to the new file name under dir. */
static bool
write_seed(const char *dir, const char *name, const uint8_t *image,
    size_t size)
{
	char path[1024];
	FILE *file;
	int n;

	n = snprintf(path, sizeof(path), "%s/%s", dir, name);
	if (n < 0 || (size_t)n >= sizeof(path)) {
		fprintf(stderr, "fuzz_container_seeds: path of %s too long\n",
		    name);
		return (false);
	}
	file = fopen(path, "wbx");
	if (file == NULL) {
		perror(path);
		return (false);
	}
	if (fwrite(image, 1, size, file) != size) {
		perror(path);
		fclose(file);
		return (false);
	}
	if (fclose(file) != 0) {
		perror(path);
		return (false);
	}
	return (true);
}

/* An app whose requests the target's board admits, or not for another pin. */
static size_t
asking_app(const char *pin, uint8_t image[SMLM_SAMPLE_MAX])
{
	const smlm_sample_need_t needs[] = {
		{ .kind = PIN_BYTES, .field = "led", .asked = pin, .end = 4 },
		{ .kind = BUS_BYTES, .field = "bus", .asked = "I2C0", .end = 1,
		    .values = bus_values, .value_count = 2 } };
	const smlm_class_t class = { .stack_bytes = 64, .heap_space_bytes = 64,
	    SMLM_STARTS(1), .needs = 2 };
	const uint8_t table[] = { 0, 0, 0, 15 };
	smlm_asm_t code = { .size = 0 };

	smlm_op_ret(&code, 0, 0);
	return (smlm_sample_devices_app(code.bytes, smlm_asm_finish(&code),
	    table, sizeof(table), &class, 1, needs, image));
}

/*
 * An app with a note in a field and one as a setting, which starts with first.
 */
static size_t
noting_app(char first, uint8_t image[SMLM_SAMPLE_MAX])
{
	const int64_t lengths[][2] = { { 7, SMLM_SAMPLE_STRING(5) },
	    { 20, SMLM_SAMPLE_STRING(1) } };
	const uint8_t text = (uint8_t)first;
	const smlm_sample_need_t needs[] = {
		{ .kind = NOTE_BYTES, .field = "note", .asked = "NOTE",
		    .end = 1, .values = lengths[0], .value_count = 2,
		    .strings = (const uint8_t *)"hello", .strings_bytes = 5 },
		{ .kind = NOTE_BYTES, .field = "note", .asked = "NOTE",
		    .end = 1, .values = lengths[1], .value_count = 2,
		    .strings = &text, .strings_bytes = 1 } };
	const smlm_class_t class = { .stack_bytes = 64, .heap_space_bytes = 64,
	    SMLM_STARTS(1), .needs = 1 };
	const uint8_t table[] = { 0, 0, 0, 15 };
	smlm_asm_t code = { .size = 0 };

	smlm_op_ret(&code, 0, 0);
	return (smlm_sample_settings_app(code.bytes, smlm_asm_finish(&code),
	    table, sizeof(table), &class, 1, needs, 1, 0, image));
}

int
main(int argc, char *argv[])
{
	const smlm_class_t app = { .stack_bytes = 1024,
	    .heap_space_bytes = 256, .scratch_bytes = 64, .start = 3,
	    .slots = 3, .memory = SMLM_IMAGE_PROCESS_MEMORY_FAST };
	const smlm_named_sample_t *samples;
	uint8_t image[SMLM_SAMPLE_MAX];
	char name[32];
	size_t count, size;
	smlm_exchanges_t exchanges;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_container_seeds DIRECTORY\n");
		return (2);
	}
	samples = smlm_samples(&count);
	for (size_t i = 0; i < count; i++) {
		size = smlm_sample_encode(&samples[i].sample, image);
		if (!write_seed(argv[1], samples[i].name, image, size))
			return (1);
	}
	for (size_t i = 0; i < sizeof(smlm_vectors) / sizeof(smlm_vectors[0]);
	    i++) {
		const smlm_vector_t *v = &smlm_vectors[i];

		size = smlm_sample_app(v->code, v->code_bytes, v->table,
		    v->table_bytes, &app, 1, image);
		(void)snprintf(name, sizeof(name), "app_%zu", i);
		if (size != 0 && !write_seed(argv[1], name, image, size))
			return (1);
	}
	smlm_exchanges_write(&exchanges);
	for (size_t i = 0; i < SMLM_EXCHANGES; i++) {
		size = smlm_exchange_image(&exchanges.named[i].program,
		    SMLM_EXCHANGE_LIMIT, image, sizeof(image));
		if (size == 0) {
			fprintf(stderr, "fuzz_container_seeds: %s does not "
			    "fit\n", exchanges.named[i].name);
			return (1);
		}
		if (!write_seed(argv[1], exchanges.named[i].name, image, size))
			return (1);
	}
	size = smlm_fixture_hex(SMLM_DEVICES_EVERY_HEX, image, sizeof(image));
	if (size == 0 || !write_seed(argv[1], "devices_every", image, size))
		return (1);
	size = asking_app("D7", image);
	if (size == 0 || !write_seed(argv[1], "asks", image, size))
		return (1);
	size = asking_app("D9", image);
	if (size == 0 || !write_seed(argv[1], "asks_none", image, size))
		return (1);
	size = noting_app('x', image);
	if (size == 0 || !write_seed(argv[1], "notes", image, size))
		return (1);
	size = noting_app('!', image);
	if (size == 0 || !write_seed(argv[1], "notes_refused", image, size))
		return (1);
	return (0);
}
