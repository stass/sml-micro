/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm_load:
 * an image is admitted in place, keeping in the arenas only its admitted
 * code; every failure, before reservation or after it, leaves the engine as
 * it found it.
 *
 * The engine's tables hold every mark, room and slot it has, so a failed
 * load is shown to leave nothing reserved by comparing them byte for byte,
 * and by the next load being given the blocks a fresh engine would give.
 * Images are built by the container samples (container_samples.h) in
 * memory of their own, outside every arena.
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
#include "process_block.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

/* The most bytes of engine tables the cases copy. */
#define TABLES_MAX	4096

/* Units of the program most cases load, and of one that needs more. */
#define SMALL		8
#define LARGE		80

/* An image in memory of its own. */
typedef struct {
	uint8_t		*bytes;
	size_t		 size;
} image_t;

/* An engine whose arena is exactly the size smlm_required() gives. */
typedef struct {
	smlm_config_t	 cfg;
	smlm_layout_t	 layout;
	uint8_t		*normal;
	smlm_engine_t	*e;
} fixture_t;

static uint64_t
now_zero(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm_none(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static size_t
round_up(size_t n)
{
	return ((n + SMLM_ARENA_ALIGN - 1) / SMLM_ARENA_ALIGN *
	    SMLM_ARENA_ALIGN);
}

/*
 * The NORMAL share one load keeps: its admitted code, whatever its size,
 * and after it the start map of a constant section of constants_bytes.
 */
static size_t
normal_kept_with(size_t constants_bytes)
{
	return (round_up(round_up(sizeof(smlm_code_storage_t)) +
	    smlm_admission_start_words(constants_bytes) * sizeof(uint32_t)));
}

/* The NORMAL share of a load with no constant. */
static size_t
normal_kept(void)
{
	return (normal_kept_with(0));
}

/* Admission's working memory for a program of units code units. */
static size_t
scratch(size_t units)
{
	return (round_up(smlm_admission_scratch_bytes(units *
	    SMLM_ISA_CODE_UNIT_BYTES, 0)));
}

/* A configuration with room for exactly one load of SMALL units. */
static smlm_config_t
small_config(void)
{
	return ((smlm_config_t){ .apps = 2, .normal_bytes =
	    (uint32_t)(normal_kept() + scratch(SMALL)) });
}

static void
fixture_init(smlm_unit_t *unit, fixture_t *f, smlm_config_t cfg)
{
	smlm_arena_t arena;
	smlm_port_t port = { .now = now_zero, .alarm = alarm_none,
	    .tick_hz = 1000000 };

	*f = (fixture_t){ .cfg = cfg };
	SMLM_CHECK(unit, smlm_engine_layout(&cfg, SIZE_MAX, &f->layout));
	SMLM_CHECK(unit, f->layout.tables_end <= TABLES_MAX);
	/* With no FAST arena, NORMAL holds that share as well. */
	arena = (smlm_arena_t){ .memory_class = SMLM_MEMORY_NORMAL };
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	f->normal = smlm_unit_alloc(arena.bytes);
	arena.base = f->normal;
	SMLM_CHECK_EQ(unit, smlm_init(&f->e, &arena, 1, &cfg, &port),
	    SMLM_OK);
}

static void
fixture_free(fixture_t *f)
{
	free(f->normal);
}

/* Sets the unit at pc to op with operand B b. */
static void
put_unit(uint8_t *code, size_t pc, uint32_t op, uint32_t b)
{
	smlm_isa_word_field_info_t opf = { .width = 0 }, bf = { .width = 0 };
	uint32_t unit;

	(void)smlm_isa_word_field_lookup(SMLM_ISA_WORD_FIELD_OP, &opf);
	(void)smlm_isa_word_field_lookup(SMLM_ISA_WORD_FIELD_B, &bf);
	unit = op << opf.shift | b << bf.shift;
	for (size_t i = 0; i < SMLM_ISA_CODE_UNIT_BYTES; i++)
		code[pc * SMLM_ISA_CODE_UNIT_BYTES + i] = (uint8_t)(unit >> 8 * i);
}

/*
 * An image of one function of units code units: NOPs (a unit of zero) and,
 * when ends is true, a FAULT 1 in its last unit; without it the function
 * runs off its end, which admission refuses.
 */
static image_t
program(size_t units, bool ends)
{
	smlm_image_word_info_t word = { .bytes = 0 };
	uint8_t code[2 * LARGE * SMLM_ISA_CODE_UNIT_BYTES] = { 0 };
	uint8_t table[16] = { 0 };
	image_t image;

	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word);
	if (ends)
		put_unit(code, units - 1, SMLM_ISA_OPCODE_FAULT, 1);
	image.bytes = smlm_unit_alloc(SMLM_SAMPLE_MAX);
	image.size = smlm_sample_program(code, units *
	    SMLM_ISA_CODE_UNIT_BYTES, table, word.bytes, image.bytes);
	return (image);
}

/*
 * An image of the program of SMALL units that ends, with the constant
 * section of constant_words words.
 */
static image_t
with_constants(const uint32_t *constant_words, size_t count)
{
	smlm_image_word_info_t word = { .bytes = 0 };
	uint8_t code[SMALL * SMLM_ISA_CODE_UNIT_BYTES] = { 0 };
	uint8_t table[16] = { 0 }, constants[16];
	smlm_sample_t sample;
	image_t image;

	(void)smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word);
	put_unit(code, SMALL - 1, SMLM_ISA_OPCODE_FAULT, 1);
	for (size_t i = 0; i < 4 * count; i++)
		constants[i] = (uint8_t)(constant_words[i / 4] >> 8 * (i % 4));
	sample = smlm_sample_image(code, sizeof(code), table, word.bytes,
	    NULL, 0, constants, (uint32_t)(4 * count));
	image.bytes = smlm_unit_alloc(SMLM_SAMPLE_MAX);
	image.size = smlm_sample_encode(&sample, image.bytes);
	return (image);
}

static smlm_err
load(fixture_t *f, const image_t *image)
{
	smlm_image_t host = { .bytes = image->bytes, .size = image->size };

	return (smlm_load(f->e, &host, NULL, NULL));
}

/*
 * Whether loads that each keep normal_kept() filled the slots up to slot,
 * the last with code that borrows the image's code section, one after
 * another from the first free byte of the arena.
 */
static bool
loaded_at(const fixture_t *f, uint32_t slot, const image_t *image)
{
	const smlm_code_t *code = smlm_engine_app(f->e, slot);

	return (code != NULL && smlm_code_bytes(code) ==
	    image->bytes + SMLM_SAMPLE_PROGRAM_CODE_AT &&
	    (const uint8_t *)code == f->normal + f->layout.tables_end +
	    slot * normal_kept());
}

/*
 * The counting test: a load keeps in NORMAL its admitted code alone and
 * nothing in FAST, of which the engine has none, and copies no byte of the
 * image: the admitted code reads the image's own code section, and the image
 * is unchanged.  The share is exact, so a load that kept anything more would
 * fail, and with one alignment unit less the second load does.
 */
static void
test_load_copies_nothing(smlm_unit_t *unit)
{
	image_t large = program(LARGE, true);
	smlm_config_t cfg = { .apps = 2,
	    .normal_bytes = (uint32_t)(2 * normal_kept() + scratch(LARGE)) };
	uint8_t *copy;
	fixture_t f;

	copy = smlm_unit_alloc(large.size);
	memcpy(copy, large.bytes, large.size);
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &large), SMLM_OK);
	SMLM_CHECK(unit, loaded_at(&f, 0, &large));
	SMLM_CHECK_EQ(unit, load(&f, &large), SMLM_OK);
	SMLM_CHECK(unit, loaded_at(&f, 1, &large));
	SMLM_CHECK(unit, memcmp(copy, large.bytes, large.size) == 0);
	fixture_free(&f);

	cfg.normal_bytes -= SMLM_ARENA_ALIGN;
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &large), SMLM_OK);
	SMLM_CHECK_EQ(unit, load(&f, &large), SMLM_ERR_MEMORY);
	fixture_free(&f);
	free(copy);
	free(large.bytes);
}

/*
 * Loads image into a fresh engine of cfg, preceded by `before` loads of
 * the small program, and expects want; then checks that the engine's tables
 * are as they were before the failed load and, when the configuration has
 * the room, that the small program is then given the blocks the first load
 * of a fresh engine would be.
 */
static void
check_fails(smlm_unit_t *unit, smlm_config_t cfg, int before,
    const image_t *image, smlm_err want)
{
	image_t small = program(SMALL, true);
	uint8_t tables[TABLES_MAX];
	fixture_t f;

	fixture_init(unit, &f, cfg);
	for (int i = 0; i < before; i++)
		SMLM_CHECK_EQ(unit, load(&f, &small), SMLM_OK);
	memcpy(tables, f.normal, f.layout.tables_end);
	SMLM_CHECK_EQ(unit, load(&f, image), want);
	SMLM_CHECK(unit, memcmp(tables, f.normal, f.layout.tables_end) == 0);
	SMLM_CHECK(unit, smlm_engine_app(f.e, (uint32_t)before) == NULL);
	if (before == 0) {
		SMLM_CHECK_EQ(unit, load(&f, &small), SMLM_OK);
		SMLM_CHECK(unit, loaded_at(&f, 0, &small));
	}
	fixture_free(&f);
	free(small.bytes);
}

/* The bytes of the stack of the apps app() makes, which holds their frame. */
#define	SMLM_APP_STACK	1024

/* program(SMALL, true) with a table of the count classes at classes. */
static image_t
app(const smlm_class_t *classes, size_t count)
{
	image_t plain = program(SMALL, true);
	smlm_container_t c;
	smlm_container_section_t code, table;
	image_t image;

	(void)smlm_container_read(plain.bytes, plain.size, &c);
	code = smlm_container_section(&c, SMLM_IMAGE_SECTION_KIND_CODE);
	table = smlm_container_section(&c, SMLM_IMAGE_SECTION_KIND_FUNCTIONS);
	image.bytes = smlm_unit_alloc(SMLM_SAMPLE_MAX);
	image.size = smlm_sample_app(code.bytes, code.size, table.bytes,
	    table.size, classes, count, image.bytes);
	free(plain.bytes);
	return (image);
}

/* Sets the CRC of an image that a test changed. */
static void
seal(image_t *image)
{
	uint8_t *crc_at = image->bytes + SMLM_IMAGE_HEADER_CRC32_OFFSET;
	uint32_t crc = UINT32_MAX;

	memset(crc_at, 0, 4);
	for (size_t i = 0; i < image->size; i++) {
		crc ^= image->bytes[i];
		for (int bit = 0; bit < 8; bit++)
			crc = crc >> 1 ^ (crc & 1 ? 0xedb88320u : 0);
	}
	for (int i = 0; i < 4; i++)
		crc_at[i] = (uint8_t)(~crc >> 8 * i);
}

/* Sets the header's count of process classes. */
static void
recount(image_t *image, uint8_t count)
{
	image->bytes[SMLM_IMAGE_HEADER_PROCESS_CLASS_COUNT_OFFSET] = count;
	seal(image);
}

/* Sets the message limit, the first word of the quota section. */
static void
relimit(smlm_unit_t *unit, image_t *image, uint32_t limit)
{
	smlm_container_t container;
	uint8_t *at;

	SMLM_CHECK_EQ(unit, smlm_container_read(image->bytes, image->size,
	    &container), SMLM_CONTAINER_ACCEPTED);
	at = image->bytes + (smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_IMPORTS_QUOTAS_AND_PROCESS_CLASSES).bytes -
	    image->bytes);
	for (int i = 0; i < 4; i++)
		at[i] = (uint8_t)(limit >> 8 * i);
	seal(image);
}

/*
 * Each reservation fails in turn, the app slot, NORMAL, and then admission
 * after everything is taken; and each check before reservation
 * refuses.  None leaves anything reserved.
 */
static void
test_load_failures_leave_nothing(smlm_unit_t *unit)
{
	image_t large = program(LARGE, true);
	image_t open_end = program(SMALL, false);
	smlm_config_t cfg = small_config();
	smlm_config_t one = small_config();
	smlm_container_section_t code, table;
	smlm_container_t container;
	smlm_sample_t s;
	image_t shapes, small, crc;

	one.apps = 1;
	check_fails(unit, one, 1, &large, SMLM_ERR_APPS);
	/* LARGE needs more of the share for admission's working memory. */
	check_fails(unit, cfg, 0, &large, SMLM_ERR_MEMORY);
	check_fails(unit, cfg, 0, &open_end, SMLM_ERR_IMAGE);

	crc = program(SMALL, true);
	crc.bytes[crc.size - 1] ^= 1;
	check_fails(unit, cfg, 0, &crc, SMLM_ERR_IMAGE);
	crc.size = 0;
	check_fails(unit, cfg, 0, &crc, SMLM_ERR_IMAGE);

	/*
	 * A shapes section is admitted with the code: one whose head counts
	 * more shapes than it holds (the pattern of the encoder) is refused.
	 */
	small = program(SMALL, true);
	SMLM_CHECK_EQ(unit, smlm_container_read(small.bytes, small.size,
	    &container), SMLM_CONTAINER_ACCEPTED);
	code = smlm_container_section(&container, SMLM_IMAGE_SECTION_KIND_CODE);
	table = smlm_container_section(&container,
	    SMLM_IMAGE_SECTION_KIND_FUNCTIONS);
	s = smlm_sample_image(code.bytes, (uint32_t)code.size, table.bytes,
	    (uint32_t)table.size, NULL, 4, NULL, 0);
	shapes.bytes = smlm_unit_alloc(SMLM_SAMPLE_MAX);
	shapes.size = smlm_sample_encode(&s, shapes.bytes);
	check_fails(unit, cfg, 0, &shapes, SMLM_ERR_IMAGE);

	free(shapes.bytes);
	free(small.bytes);
	free(crc.bytes);
	free(open_end.bytes);
	free(large.bytes);
}

/*
 * A share is exact: the padding that rounds an arena up to the alignment
 * is not available to a load.  A load that needs all of NORMAL's share, for
 * the block it keeps and admission's working memory, is refused by a share
 * one byte short, however far below the alignment, and admitted by the exact
 * one.
 */
static void
test_load_share_is_exact(smlm_unit_t *unit)
{
	image_t small = program(SMALL, true);
	smlm_config_t cfg = small_config();
	fixture_t f;

	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &small), SMLM_OK);
	fixture_free(&f);
	cfg.normal_bytes--;
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &small), SMLM_ERR_MEMORY);
	fixture_free(&f);
	free(small.bytes);
}

/*
 * A load of an image with constants keeps the section's start map in its
 * NORMAL share, right after the admitted code: the exact share admits it,
 * with the map's bit at the one object's header, and a share one byte short
 * refuses it.  An image whose constant admission refuses (a byte string
 * whose payload runs past the section) is refused as an image, and keeps
 * nothing: the exact share then admits the good image.
 */
static void
test_load_constants(smlm_unit_t *unit)
{
	const uint32_t abc[3] = { SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING <<
	    SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT | 2, 3, 0x00636261 };
	uint32_t past[3] = { abc[0] + 1, abc[1], abc[2] };
	image_t good = with_constants(abc, 3), bad = with_constants(past, 3);
	smlm_config_t cfg = small_config();
	const smlm_code_t *code;
	smlm_constants_t k;
	fixture_t f;

	cfg.normal_bytes = (uint32_t)(normal_kept_with(sizeof(abc)) +
	    scratch(SMALL));
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &bad), SMLM_ERR_IMAGE);
	SMLM_CHECK_EQ(unit, load(&f, &good), SMLM_OK);
	code = smlm_engine_app(f.e, 0);
	SMLM_CHECK(unit, code != NULL);
	if (code != NULL) {
		k = smlm_code_constants(code);
		SMLM_CHECK(unit, k.words == 3 && k.starts[0] == 1 &&
		    (const uint8_t *)k.starts == (const uint8_t *)code +
		    round_up(sizeof(smlm_code_storage_t)));
	}
	fixture_free(&f);

	cfg.normal_bytes--;
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &good), SMLM_ERR_MEMORY);
	fixture_free(&f);
	free(good.bytes);
	free(bad.bytes);
}

/*
 * Where the parts of a block lie: one after another, of the sizes the class
 * states.  That the object memory takes its layout is shown by the loads
 * below, whose start would trap.
 */
static void
test_process_block_parts(smlm_unit_t *unit)
{
	const smlm_class_t sizes[] = {
		{ .stack_bytes = 4, .heap_space_bytes = 4 },
		{ .stack_bytes = 64, .heap_space_bytes = 1025 * 4,
		    .scratch_bytes = 33 * 4 },
	};
	smlm_process_block_t b;

	for (size_t i = 0; i < 2; i++) {
		SMLM_CHECK(unit, smlm_process_block(&sizes[i], 0, &b));
		SMLM_CHECK(unit, b.objects_at ==
		    sizeof(smlm_process_storage_t));
		SMLM_CHECK(unit, b.stack_at - b.objects_at ==
		    sizeof(smlm_objects_storage_t));
		SMLM_CHECK(unit, b.memory_at - b.stack_at ==
		    sizes[i].stack_bytes);
		SMLM_CHECK(unit, b.bytes - b.memory_at ==
		    b.memory_words * sizeof(uint32_t));
		/* The word null names is the class's own. */
		SMLM_CHECK(unit, b.memory.heap_words + 1 ==
		    sizes[i].heap_space_bytes / 4);
		/* The maps cover the heap space, its first word included. */
		SMLM_CHECK(unit, b.memory.scratch_map_at -
		    b.memory.heap_map_at == smlm_start_map_words(
		    sizes[i].heap_space_bytes / 4));
		SMLM_CHECK(unit, b.memory.scratch_words ==
		    sizes[i].scratch_bytes / 4);
	}
}

/*
 * A block of 2^31 bytes or more is none, whichever size makes it and
 * however the sizes add up; one word less is.
 */
static void
test_process_block_limit(smlm_unit_t *unit)
{
	const uint32_t most = UINT32_MAX - 3;
	const smlm_class_t past[] = {
		{ .stack_bytes = most, .heap_space_bytes = 4 },
		{ .stack_bytes = 4, .heap_space_bytes = most },
		{ .stack_bytes = 4, .heap_space_bytes = 4,
		    .scratch_bytes = most },
		{ .stack_bytes = most, .heap_space_bytes = most,
		    .scratch_bytes = most },
		{ .stack_bytes = 1u << 30, .heap_space_bytes = 1u << 30 },
	};
	smlm_class_t c = { .stack_bytes = 4, .heap_space_bytes = 4 };
	smlm_process_block_t b;

	for (size_t i = 0; i < sizeof(past) / sizeof(past[0]); i++)
		SMLM_CHECK(unit, !smlm_process_block(&past[i], 0, &b));
	SMLM_CHECK(unit, smlm_process_block(&c, 0, &b));
	c.stack_bytes += (uint32_t)((UINT64_C(1) << 31) - b.bytes) - 4;
	SMLM_CHECK(unit, smlm_process_block(&c, 0, &b));
	SMLM_CHECK(unit, b.bytes == (UINT64_C(1) << 31) - 4);
	c.stack_bytes += 4;
	SMLM_CHECK(unit, !smlm_process_block(&c, 0, &b));
}

/*
 * What the table of process classes makes a load answer: each rule broken, by
 * the first class or by the last, and a block no arena holds.  None leaves
 * anything reserved.
 */
static void
test_load_class_refusals(smlm_unit_t *unit)
{
	const smlm_class_t good = { .stack_bytes = SMLM_APP_STACK,
	    .heap_space_bytes = 64, SMLM_STARTS(1) };
/* The figures of n of slots processes started, in the memory class memory. */
#define	COUNTS(n, slots_, memory_)					\
	.start = (n), .slots = (slots_), .memory = (memory_)
#define	NORMAL	SMLM_IMAGE_PROCESS_MEMORY_NORMAL
#define	FAST	SMLM_IMAGE_PROCESS_MEMORY_FAST
	const struct {
		smlm_class_t	 classes[2];
		size_t		 count;
		smlm_err	 want;
	} cases[] = {
		{ { { 1, SMLM_APP_STACK, 64, 0, SMLM_STARTS(1) } }, 1,
		    SMLM_ERR_IMAGE },
		{ { { UINT32_MAX, SMLM_APP_STACK, 64, 0, SMLM_STARTS(1) } }, 1,
		    SMLM_ERR_IMAGE },
		{ { { 0, 6, 64, 0, SMLM_STARTS(1) } }, 1, SMLM_ERR_IMAGE },
		{ { { 0, SMLM_APP_STACK, 66, 0, SMLM_STARTS(1) } }, 1,
		    SMLM_ERR_IMAGE },
		{ { { 0, SMLM_APP_STACK, 64, 1, SMLM_STARTS(1) } }, 1,
		    SMLM_ERR_IMAGE },
		{ { { 0, 0, 64, 0, SMLM_STARTS(1) } }, 1, SMLM_ERR_IMAGE },
		{ { { 0, SMLM_APP_STACK, 0, 0, SMLM_STARTS(1) } }, 1,
		    SMLM_ERR_IMAGE },
		{ { good, { 0, SMLM_APP_STACK, 0, 0, SMLM_STARTS(1) } }, 2,
		    SMLM_ERR_IMAGE },
		{ { good, { 1, SMLM_APP_STACK, 64, 0, SMLM_STARTS(1) } }, 2,
		    SMLM_ERR_IMAGE },
		{ { good, { 0, SMLM_APP_STACK, 1u << 20, 0, SMLM_STARTS(1) } }, 2,
		    SMLM_ERR_MEMORY },
		{ { { 0, UINT32_MAX - 3, UINT32_MAX - 3, UINT32_MAX - 3,
		    SMLM_STARTS(1) } }, 1, SMLM_ERR_MEMORY },
		{ { { 0, SMLM_APP_STACK, 1u << 20, 0, SMLM_STARTS(1) } }, 1,
		    SMLM_ERR_MEMORY },
		/* No slot; some slots started; a memory class of no process. */
		{ { good, { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(0, 0, NORMAL) } }, 2, SMLM_ERR_IMAGE },
		{ { good, { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(1, 2, NORMAL) } }, 2, SMLM_ERR_IMAGE },
		{ { good, { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(2, 1, NORMAL) } }, 2, SMLM_ERR_IMAGE },
		{ { good, { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(1, 1, 0) } }, 2, SMLM_ERR_IMAGE },
		{ { good, { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(1, 1, 3) } }, 2, SMLM_ERR_IMAGE },
		/* More slots than the share holds, started and spawned. */
		{ { { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(65535, 65535, NORMAL) } }, 1, SMLM_ERR_MEMORY },
		{ { good, { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(0, 65535, NORMAL) } }, 2, SMLM_ERR_MEMORY },
		/* The engine has no share of FAST. */
		{ { { 0, SMLM_APP_STACK, 64, 0,
		    COUNTS(1, 1, FAST) } }, 1, SMLM_ERR_MEMORY },
	};
#undef COUNTS
#undef NORMAL
#undef FAST
	smlm_config_t cfg = small_config();
	image_t image;

	/* Room for the blocks of two good classes. */
	cfg.normal_bytes += 8192;
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		image = app(cases[i].classes, cases[i].count);
		check_fails(unit, cfg, 0, &image, cases[i].want);
		free(image.bytes);
	}
	/* The header's count and the table disagree. */
	image = app(&good, 1);
	recount(&image, 0);
	check_fails(unit, cfg, 0, &image, SMLM_ERR_IMAGE);
	recount(&image, 2);
	check_fails(unit, cfg, 0, &image, SMLM_ERR_IMAGE);
	free(image.bytes);
	/* A message limit below its range, and one above. */
	image = app(&good, 1);
	relimit(unit, &image, 0);
	check_fails(unit, cfg, 0, &image, SMLM_ERR_IMAGE);
	relimit(unit, &image, 257);
	check_fails(unit, cfg, 0, &image, SMLM_ERR_IMAGE);
	free(image.bytes);
}

/*
 * The blocks of a class whose bytes, slots times a block of 2^17, are 2^32: no
 * load states less, whatever the width of a size.
 */
static void
test_slots_times_block(smlm_unit_t *unit)
{
	const size_t bytes = (size_t)1 << 17;
	smlm_class_t c = { .stack_bytes = SMLM_APP_STACK,
	    .heap_space_bytes = 64, SMLM_STARTS(1u << 15) };
	smlm_process_block_t b;
	smlm_container_t container;
	smlm_sections_t sections;
	smlm_demand_t demand;
	image_t image;
	smlm_err err;

	SMLM_CHECK(unit, smlm_process_block(&c, 0, &b));
	c.stack_bytes += (uint32_t)(bytes - b.bytes);
	SMLM_CHECK(unit, smlm_process_block(&c, 0, &b) && b.bytes == bytes);
	image = app(&c, 1);
	SMLM_CHECK_EQ(unit, smlm_container_read(image.bytes, image.size,
	    &container), SMLM_CONTAINER_ACCEPTED);
	sections = smlm_image_sections(&container);
	err = smlm_load_demand(&sections, &demand);
	SMLM_CHECK(unit, err == SMLM_ERR_MEMORY ||
	    (err == SMLM_OK && demand.normal / c.slots >= bytes));
	free(image.bytes);
}

/*
 * The FAST share holds the blocks of the classes that name it, and one
 * alignment unit less refuses the load, whatever NORMAL has left.
 */
static void
test_fast_share(smlm_unit_t *unit)
{
	const smlm_class_t classes[] = {
		{ .stack_bytes = SMLM_APP_STACK, .heap_space_bytes = 64,
		    .start = 2, .slots = 2,
		    .memory = SMLM_IMAGE_PROCESS_MEMORY_FAST },
		{ .stack_bytes = SMLM_APP_STACK, .heap_space_bytes = 64,
		    .slots = 1, .memory = SMLM_IMAGE_PROCESS_MEMORY_FAST },
	};
	image_t image = app(classes, 2);
	smlm_config_t cfg = small_config();
	smlm_process_block_t b;
	fixture_t f;

	SMLM_CHECK(unit, smlm_process_block(&classes[0], 0, &b));
	cfg.normal_bytes += 8192;
	cfg.fast_bytes = (uint32_t)(3 * round_up(b.bytes));
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(f.e, 0), 2);
	fixture_free(&f);
	cfg.fast_bytes -= SMLM_ARENA_ALIGN;
	check_fails(unit, cfg, 0, &image, SMLM_ERR_MEMORY);
	free(image.bytes);
}

/*
 * The processes' blocks are reserved with the rest, whole or not at all: the
 * exact share holds them, one alignment unit less refuses the load and leaves
 * nothing.  Two apps' blocks lie apart, and nothing of the image is
 * copied into either.
 */
static void
test_load_reserves_processes(smlm_unit_t *unit)
{
	const smlm_class_t classes[] = {
		{ .stack_bytes = SMLM_APP_STACK,
		    .heap_space_bytes = 1026 * 4, .scratch_bytes = 33 * 4,
		    SMLM_STARTS(1) },
		{ .stack_bytes = SMLM_APP_STACK + 4, .heap_space_bytes = 4,
		    SMLM_STARTS(2) },
		{ .stack_bytes = SMLM_APP_STACK, .heap_space_bytes = 64,
		    .slots = 3, .memory = SMLM_IMAGE_PROCESS_MEMORY_NORMAL },
	};
	image_t image = app(classes, 3);
	smlm_app_layout_t l;
	smlm_config_t cfg = small_config();
	smlm_process_block_t b;
	uint8_t *copy;
	fixture_t f;
	smlm_block_run_t run;
	size_t kept;

	SMLM_CHECK(unit, smlm_app_layout(normal_kept(), 6, 1, 0, &l));
	for (size_t i = 0; i < 3; i++)
		SMLM_CHECK(unit, smlm_process_block(&classes[i], 0, &b) &&
		    smlm_app_layout_class(&l, SMLM_MEMORY_NORMAL, b.bytes,
		    classes[i].slots, &run));
	kept = round_up(l.normal);
	cfg.normal_bytes = (uint32_t)(2 * kept + scratch(SMALL));
	copy = smlm_unit_alloc(image.size);
	memcpy(copy, image.bytes, image.size);
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK(unit, (const uint8_t *)smlm_engine_app(f.e, 1) -
	    (const uint8_t *)smlm_engine_app(f.e, 0) == (ptrdiff_t)kept);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(f.e, 0), 3);
	SMLM_CHECK(unit, memcmp(copy, image.bytes, image.size) == 0);
	fixture_free(&f);

	cfg.normal_bytes -= (uint32_t)kept + SMLM_ARENA_ALIGN;
	check_fails(unit, cfg, 0, &image, SMLM_ERR_MEMORY);
	free(copy);
	free(image.bytes);
}

/* Adds added to the little-endian u32 at bytes. */
static void
add_to(uint8_t *bytes, uint32_t added)
{
	uint32_t value = 0;

	for (int i = 0; i < 4; i++)
		value |= (uint32_t)bytes[i] << 8 * i;
	value += added;
	for (int i = 0; i < 4; i++)
		bytes[i] = (uint8_t)(value >> 8 * i);
}

/* One descriptor, of a u8: the count, its record and its table. */
static const uint32_t u8_schema[] = { 1, 4, 0x00000001, 0x00010001,
    SMLM_IMAGE_TABLE_LEAF_U8 << 16 | SMLM_IMAGE_RUN_KIND_LEAF };

/*
 * image with count words after what its section of kind holds; *at is the
 * offset of the first of them.
 */
static image_t
with_words(const image_t *image, smlm_image_section_kind_t extended,
    const uint32_t *words, size_t count, size_t *at)
{
	const uint32_t bytes = (uint32_t)count * SMLM_IMAGE_WORD_BYTES;
	smlm_container_section_t section;
	smlm_container_t c;
	image_t with;

	(void)smlm_container_read(image->bytes, image->size, &c);
	section = smlm_container_section(&c, extended);
	*at = (size_t)(section.bytes - image->bytes) + section.size;
	with.size = image->size + bytes;
	with.bytes = smlm_unit_alloc(with.size);
	memcpy(with.bytes, image->bytes, *at);
	for (size_t i = 0; i < bytes; i++)
		with.bytes[*at + i] = (uint8_t)(words[i / 4] >> 8 * (i % 4));
	memcpy(with.bytes + *at + bytes, image->bytes + *at, image->size - *at);
	add_to(with.bytes + SMLM_IMAGE_HEADER_TOTAL_BYTES_OFFSET, bytes);
	for (size_t kind = extended; kind < SMLM_IMAGE_SECTION_KIND_COUNT;
	    kind++) {
		uint8_t *record = with.bytes + SMLM_IMAGE_HEADER_SIZE +
		    (kind - 1) * SMLM_IMAGE_DIRECTORY_RECORD_SIZE;

		if (kind == extended)
			add_to(record + SMLM_IMAGE_DIRECTORY_RECORD_BYTES_OFFSET,
			    bytes);
		else
			add_to(record +
			    SMLM_IMAGE_DIRECTORY_RECORD_OFFSET_OFFSET, bytes);
	}
	recount(&with, with.bytes[SMLM_IMAGE_HEADER_PROCESS_CLASS_COUNT_OFFSET]);
	return (with);
}

/* image with u8_schema as its schema section, which is empty in image. */
static image_t
with_schema(const image_t *image, size_t *at)
{
	return (with_words(image, SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS,
	    u8_schema, sizeof(u8_schema) / sizeof(u8_schema[0]), at));
}

/*
 * An image whose schema section holds a message descriptor loads, in the
 * working memory that the passes over a table need, and one whose section
 * breaks a rule is refused with nothing left reserved.
 */
static void
test_load_judges_schemas(smlm_unit_t *unit)
{
	image_t image = program(SMALL, true);
	smlm_config_t cfg = small_config();
	size_t at;
	image_t with = with_schema(&image, &at);
	fixture_t f;

	/* The engine that holds the image without the section is too small. */
	check_fails(unit, cfg, 0, &with, SMLM_ERR_MEMORY);
	cfg.normal_bytes += 8192;
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &with), SMLM_OK);
	fixture_free(&f);

	/* A figure that the table does not give. */
	with.bytes[at + 8]++;
	recount(&with, with.bytes[SMLM_IMAGE_HEADER_PROCESS_CLASS_COUNT_OFFSET]);
	check_fails(unit, cfg, 0, &with, SMLM_ERR_IMAGE);
	free(with.bytes);
	free(image.bytes);
}

/*
 * The mailboxes of a class's processes are reserved with the rest: each block
 * holds the record of one, after the object memory's, and its ring at the end;
 * behind that, aligned, each registration slot takes 32 bytes and the message
 * limit in whole words.  The share that holds them all loads, and one that
 * lacks an alignment unit of the last block refuses the load and leaves
 * nothing.
 */
static void
test_load_reserves_mailboxes(smlm_unit_t *unit)
{
	const uint32_t ring = 4096, slots = 3;
	/* The limit that the images here state. */
	const uint32_t limit = 64;
	smlm_class_t class = { .stack_bytes = 1024, .heap_space_bytes = 256,
	    SMLM_STARTS(2) };
	smlm_config_t cfg = small_config();
	smlm_process_block_t with, without, fires;
	smlm_app_layout_t l;
	smlm_block_run_t run;
	smlm_sections_t sections;
	smlm_container_t c;
	smlm_demand_t demand;
	image_t plain, image;
	fixture_t f;
	size_t at;

	SMLM_CHECK(unit, smlm_process_block(&class, 0, &without));
	class.mailbox = 1;
	class.mailbox_bytes = ring;
	SMLM_CHECK(unit, smlm_process_block(&class, 0, &with));
	class.registrations = slots;
	for (uint32_t most = 61; most <= 65; most++) {
		SMLM_CHECK(unit, smlm_process_block(&class, most, &fires));
		SMLM_CHECK(unit, fires.ring_at == with.ring_at &&
		    fires.registrations_at % 8 == 0 &&
		    fires.registrations_at - with.bytes < 8 &&
		    fires.bytes == fires.registrations_at +
		    (size_t)slots * (32 + (most + 3) / 4 * 4));
	}
	SMLM_CHECK(unit, smlm_process_block(&class, limit, &fires));
	SMLM_CHECK(unit, with.inbox_at == without.stack_at &&
	    with.stack_at - with.inbox_at == sizeof(smlm_inbox_t) &&
	    with.ring_at - with.memory_at ==
	    without.bytes - without.memory_at &&
	    with.bytes == with.ring_at + ring && with.ring_words == ring / 4 &&
	    without.ring_words == 0);

	plain = app(&class, 1);
	image = with_schema(&plain, &at);
	SMLM_CHECK_EQ(unit, smlm_container_read(image.bytes, image.size, &c),
	    SMLM_CONTAINER_ACCEPTED);
	sections = smlm_image_sections(&c);
	SMLM_CHECK_EQ(unit, smlm_load_demand(&sections, &demand), SMLM_OK);
	SMLM_CHECK(unit, smlm_app_layout(normal_kept(), 2, 0,
	    2 * smlm_class_timers(&class), &l) &&
	    smlm_app_layout_class(&l, SMLM_MEMORY_NORMAL, fires.bytes, 2,
	    &run) && demand.normal == l.normal);
	cfg.normal_bytes = (uint32_t)(round_up(demand.normal) +
	    round_up(demand.scratch));
	fixture_init(unit, &f, cfg);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(f.e, 0), 2);
	fixture_free(&f);
	cfg.normal_bytes = (uint32_t)round_up(demand.normal) -
	    SMLM_ARENA_ALIGN;
	check_fails(unit, cfg, 0, &image, SMLM_ERR_MEMORY);
	free(plain.bytes);
	free(image.bytes);
}

/*
 * A class that restarts its processes, which nothing here does, is refused as
 * unsupported once the section's rules have passed, and an entry of the table
 * of restarts that breaks one is no image; both give the reservation back.
 */
static void
test_load_refuses_restarts(smlm_unit_t *unit)
{
	const smlm_class_t class = { .stack_bytes = 1024,
	    .heap_space_bytes = 256, SMLM_STARTS(1) };
	uint32_t restart[] = {
	    SMLM_IMAGE_FAULT_POLICY_RESTART << 16 |
	    SMLM_IMAGE_EXIT_POLICY_STOP << 24, 16, 1000 };
	const size_t words = sizeof(restart) / sizeof(restart[0]);
	image_t plain = app(&class, 1), image;
	size_t at;

	for (int broken = 0; broken < 2; broken++) {
		if (broken)
			restart[1] = 17;
		image = with_words(&plain,
		    SMLM_IMAGE_SECTION_KIND_IMPORTS_QUOTAS_AND_PROCESS_CLASSES,
		    restart, words, &at);
		image.bytes[at - SMLM_IMAGE_PROCESS_CLASS_SIZE -
		    SMLM_IMAGE_APP_QUOTA_SIZE +
		    SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_OFFSET] = 1;
		recount(&image, 1);
		check_fails(unit, small_config(), 0, &image,
		    broken ? SMLM_ERR_IMAGE : SMLM_ERR_UNSUPPORTED);
		free(image.bytes);
	}
	free(plain.bytes);
}

/*
 * The checks on the host's arguments: a null image, a policy this build
 * does not offer, and an image that shares a byte with an arena or wraps
 * the address space, refused before any byte of it is read.
 */
static void
test_load_refuses_arguments(smlm_unit_t *unit)
{
	image_t small = program(SMALL, true);
	smlm_image_t host = { .bytes = small.bytes, .size = small.size };
	const uint8_t policy = 0;
	uint8_t tables[TABLES_MAX];
	fixture_t f;

	fixture_init(unit, &f, small_config());
	memcpy(tables, f.normal, f.layout.tables_end);
	SMLM_CHECK_EQ(unit, smlm_load(f.e, NULL, NULL, NULL), SMLM_ERR_IMAGE);
	host.bytes = NULL;
	SMLM_CHECK_EQ(unit, smlm_load(f.e, &host, NULL, NULL), SMLM_ERR_IMAGE);
	host.bytes = small.bytes;
	SMLM_CHECK_EQ(unit, smlm_load(f.e, &host,
	    (const smlm_policy_t *)(const void *)&policy, NULL),
	    SMLM_ERR_UNSUPPORTED);
	host = (smlm_image_t){ .bytes = f.normal + f.layout.tables_end,
	    .size = 1 };
	SMLM_CHECK_EQ(unit, smlm_load(f.e, &host, NULL, NULL),
	    SMLM_ERR_ARENA_OVERLAP);
	host = (smlm_image_t){ .bytes = (const void *)((uintptr_t)f.normal - 1),
	    .size = 2 };
	SMLM_CHECK_EQ(unit, smlm_load(f.e, &host, NULL, NULL),
	    SMLM_ERR_ARENA_OVERLAP);
	host = (smlm_image_t){ .bytes = (const void *)(UINTPTR_MAX - 3),
	    .size = 8 };
	SMLM_CHECK_EQ(unit, smlm_load(f.e, &host, NULL, NULL),
	    SMLM_ERR_ARENA_OVERLAP);
	SMLM_CHECK(unit, memcmp(tables, f.normal, f.layout.tables_end) == 0);
	fixture_free(&f);
	free(small.bytes);
}

/*
 * An image that shares a byte with the FAST arena is refused like one that
 * shares a byte with NORMAL.
 */
static void
test_load_refuses_fast_overlap(smlm_unit_t *unit)
{
	smlm_config_t cfg = small_config();
	smlm_port_t port = { .now = now_zero, .alarm = alarm_none,
	    .tick_hz = 1000000 };
	size_t fast_bytes, normal_bytes;
	uint8_t *fast, *normal;
	smlm_arena_t arenas[2];
	smlm_image_t host;
	smlm_engine_t *e;

	cfg.fast_bytes = 64;
	fast_bytes = smlm_required(&cfg, SMLM_MEMORY_FAST);
	normal_bytes = smlm_required(&cfg, SMLM_MEMORY_NORMAL);
	fast = smlm_unit_alloc(fast_bytes);
	normal = smlm_unit_alloc(normal_bytes);
	arenas[0] = (smlm_arena_t){ .base = normal, .bytes = normal_bytes,
	    .memory_class = SMLM_MEMORY_NORMAL };
	arenas[1] = (smlm_arena_t){ .base = fast, .bytes = fast_bytes,
	    .memory_class = SMLM_MEMORY_FAST };
	SMLM_CHECK_EQ(unit, smlm_init(&e, arenas, 2, &cfg, &port), SMLM_OK);
	host = (smlm_image_t){ .bytes = fast + fast_bytes - 1, .size = 1 };
	SMLM_CHECK_EQ(unit, smlm_load(e, &host, NULL, NULL),
	    SMLM_ERR_ARENA_OVERLAP);
	host = (smlm_image_t){ .bytes = (const void *)((uintptr_t)fast - 1),
	    .size = 2 };
	SMLM_CHECK_EQ(unit, smlm_load(e, &host, NULL, NULL),
	    SMLM_ERR_ARENA_OVERLAP);
	free(normal);
	free(fast);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_load_copies_nothing),
	SMLM_UNIT_CASE(test_process_block_parts),
	SMLM_UNIT_CASE(test_process_block_limit),
	SMLM_UNIT_CASE(test_load_class_refusals),
	SMLM_UNIT_CASE(test_slots_times_block),
	SMLM_UNIT_CASE(test_fast_share),
	SMLM_UNIT_CASE(test_load_reserves_processes),
	SMLM_UNIT_CASE(test_load_failures_leave_nothing),
	SMLM_UNIT_CASE(test_load_share_is_exact),
	SMLM_UNIT_CASE(test_load_constants),
	SMLM_UNIT_CASE(test_load_judges_schemas),
	SMLM_UNIT_CASE(test_load_reserves_mailboxes),
	SMLM_UNIT_CASE(test_load_refuses_restarts),
	SMLM_UNIT_CASE(test_load_refuses_arguments),
	SMLM_UNIT_CASE(test_load_refuses_fast_overlap),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
