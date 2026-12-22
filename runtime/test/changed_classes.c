/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * An image whose class table changes inside a load, after its blocks were
 * reserved: the load is refused, leaves the engine as it was and writes no
 * byte past what it reserved.  The loader is compiled with its call of
 * admission renamed to the one here, which enlarges the stack of the last
 * class, which a start clears, once the code is admitted.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

#define	CLASSES	2
#define	PATTERN	0xA5

smlm_admission_outcome_t meddling_admit(smlm_isa_role_t role,
    const smlm_sections_t *sections, void *scratch, size_t scratch_bytes,
    smlm_code_storage_t *storage, const smlm_code_t **code,
    smlm_refusal_t *refusal);

/*
 * The second byte of the last class's stack size in the image, and what to
 * write there.
 */
static uint8_t *stack_at;
static uint8_t grown;

smlm_admission_outcome_t
meddling_admit(smlm_isa_role_t role, const smlm_sections_t *sections,
    void *scratch, size_t scratch_bytes, smlm_code_storage_t *storage,
    const smlm_code_t **code, smlm_refusal_t *refusal)
{
	smlm_admission_outcome_t outcome = smlm_admit(role, sections, scratch,
	    scratch_bytes, storage, code, refusal);

	*stack_at = grown;
	return (outcome);
}

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static void
test_grown_class(smlm_unit_t *unit)
{
	/* RET r0,1 */
	static const uint8_t code[] = { 0x01, SMLM_ISA_OPCODE_RET };
	static const uint8_t table[] = { 0, 0, 0, 0 };
	static const smlm_class_t classes[CLASSES] = {
		{ .stack_bytes = 64, .heap_space_bytes = 64 },
		{ .stack_bytes = 64, .heap_space_bytes = 64 },
	};
	const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	/* Far more than the image takes, so that a larger stack fits too. */
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1u << 14 };
	uint8_t bytes[SMLM_SAMPLE_MAX];
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_container_t container;
	smlm_image_t image = { .bytes = bytes };
	smlm_layout_t layout;
	smlm_sections_t sections;
	smlm_demand_t demand;
	size_t past;
	smlm_engine_t *e;
	uint8_t *tables;

	image.size = smlm_sample_app(code, sizeof(code), table, sizeof(table),
	    classes, CLASSES, bytes);
	SMLM_CHECK_EQ(unit, smlm_container_read(bytes, image.size, &container),
	    SMLM_CONTAINER_ACCEPTED);
	sections = smlm_image_sections(&container);
	SMLM_CHECK_EQ(unit, smlm_load_demand(&sections, &demand), SMLM_OK);
	stack_at = bytes + (sections.classes - bytes) +
	    (CLASSES - 1) * SMLM_IMAGE_PROCESS_CLASS_SIZE +
	    SMLM_IMAGE_PROCESS_CLASS_STACK_BYTES_OFFSET + 1;
	SMLM_CHECK_EQ(unit, *stack_at, 0);
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	arena.base = smlm_unit_alloc(arena.bytes);
	memset(arena.base, PATTERN, arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_init(&e, &arena, 1, &cfg, &port), SMLM_OK);
	SMLM_CHECK(unit, smlm_engine_layout(&cfg, SIZE_MAX, &layout));
	tables = smlm_unit_alloc(layout.tables_end);
	memcpy(tables, arena.base, layout.tables_end);

	/* 8 KiB more: past the blocks and admission's working memory. */
	grown = 0x20;
	past = layout.tables_end + demand.normal + demand.scratch +
	    2 * SMLM_ARENA_ALIGN;
	SMLM_CHECK(unit, past + 1024 < arena.bytes);
	SMLM_CHECK_EQ(unit, smlm_load(e, &image, NULL, NULL), SMLM_ERR_IMAGE);
	SMLM_CHECK(unit, memcmp(tables, arena.base, layout.tables_end) == 0);
	for (size_t i = past; i < arena.bytes; i++)
		SMLM_CHECK_EQ(unit, ((const uint8_t *)arena.base)[i], PATTERN);

	/* The same image, unchanged inside its load, is loaded. */
	*stack_at = 0;
	grown = 0;
	SMLM_CHECK_EQ(unit, smlm_load(e, &image, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(e, 0), CLASSES);
	free(tables);
	free(arena.base);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_grown_class),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
