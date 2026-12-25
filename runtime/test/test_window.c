/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The window load over real owners, and the byte reversals, run by the
 * interpreter on hand-assembled code under every dispatch strategy.
 *
 * Each window is a program of its own: LI and LIH put the owner word in
 * slot 1, the bit offset in slot 2 and a mark in slots 3 and 4, LDW loads
 * the window into slot 3 (and 4 above 32 bits) from the base in slots 1
 * and 2, and HALT ends it.  Each program is admitted with the constant
 * section below and started with an object memory of its own, made for it,
 * whose heap holds one byte string with the same bytes as the constant
 * OWNER.  A result is checked against the window's bits taken one by one
 * from the test's copy of the bytes, and the call's work against one
 * window load, one owner resolution, one range test, and the bytes that hold
 * the window as its place; a fault against Bounds with both
 * marks in place.  A program may first build the same byte string in a
 * region, and may reverse the window's bytes after the load, as a field
 * whose first byte is its least significant does.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "assembly.h"
#include "interp.h"
#include "least_quotas.h"
#include "object.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "unit.h"
#include "units.h"
#include "unstopped.h"

/* The block: word 0, heap, its map, scratch, its map, collector memory. */
#define	HEAP_AT		1
#define	HEAP_WORDS	16
#define	HEAP_MAP_AT	(HEAP_AT + HEAP_WORDS)
#define	SCRATCH_AT	(HEAP_MAP_AT + 1)
#define	SCRATCH_WORDS	8
#define	SCRATCH_MAP_AT	(SCRATCH_AT + SCRATCH_WORDS)
#define	MARK_AT		(SCRATCH_MAP_AT + 1)
#define	BLOCKS_AT	(MARK_AT + 1)
#define	MARK_STACK_AT	(BLOCKS_AT + 2)
#define	MARK_ENTRIES	2
#define	BLOCK_WORDS	(MARK_STACK_AT + 2 * MARK_ENTRIES)

static const smlm_block_layout_t LAYOUT = {
	.heap_at = HEAP_AT, .heap_words = HEAP_WORDS, .heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT, .scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
	.mark_at = MARK_AT, .blocks_at = BLOCKS_AT,
	.mark_stack_at = MARK_STACK_AT, .mark_stack_entries = MARK_ENTRIES,
};

/* The reference word of word w of the constant section. */
#define	IMAGE(w)	(UINT32_C(1) << 31 | 4 * (w))

/*
 * The constant section: the byte string OWNER of OWNER_BYTES bytes at word
 * 0, the bit string BITS of BITS_COUNT bits at word 5, whose last byte has
 * bits set beyond its length, and a byte string of twelve bytes at word 8, so
 * that readable bytes lie on both sides of the first two.  The section ends at
 * no multiple of eight bytes, so eight aligned bytes around its last byte pass
 * its end.
 */
enum {
	OWNER_BYTES = 12,
	BITS_COUNT = 20,
	CONSTANT_WORDS = 13,
	SLOTS = 8,
	MARK = 0x5EED,
};

#define	OWNER		IMAGE(0)
#define	BITS		IMAGE(5)
/* The byte string whose bytes end the section. */
#define	LAST		IMAGE(8)
/* The heap's byte string, the first object of its heap. */
#define	HEAP_OWNER	(4 * HEAP_AT)
/* In place of an owner word: the byte string the program builds itself. */
#define	REGION_OWNER	UINT32_MAX

/* Bytes that each differ from their own bit reversal. */
static const uint8_t owner_bytes[OWNER_BYTES] = { 0x01, 0x13, 0x26, 0x38,
    0x4C, 0x57, 0x6B, 0x70, 0x8E, 0x95, 0xA3, 0xC4 };
/* The bit string's bytes; the low four bits of the last lie beyond it. */
static const uint8_t bits_bytes[3] = { 0xB6, 0x29, 0xE7 };

typedef struct fixture fixture_t;

struct fixture {
	smlm_code_storage_t	 code_storage;
	smlm_objects_storage_t	 storage;
	smlm_process_storage_t	 process;
	/* The region state the heap string is created under. */
	smlm_regions_storage_t	 regions;
	smlm_refusal_t		 refusal;
	const smlm_code_t	*code;
	smlm_objects_t		*objects;
	uint8_t			*scratch;
	uint8_t			 table[4];
	smlm_asm_t		 program;
	/* Of exactly its size, so a read past its end is a report. */
	uint8_t			*constants;
	uint32_t		 starts[1];
	uint32_t		 block[BLOCK_WORDS];
	uint32_t		 stack[SLOTS];
};

/* The outcome of one program: its call and its work. */
typedef struct outcome outcome_t;

struct outcome {
	smlm_call_t		call;
	smlm_call_work_t	work;
	uint32_t		slots[SLOTS];
};

static void
put_le(uint8_t *at, uint32_t value)
{
	for (int i = 0; i < 4; i++)
		at[i] = (uint8_t)(value >> 8 * i);
}

/* The word of count bytes from bytes, the first at its low end. */
static uint32_t
word_of(const uint8_t *bytes, uint32_t count)
{
	uint32_t w = 0;

	for (uint32_t i = 0; i < count && i < 4; i++)
		w |= (uint32_t)bytes[i] << 8 * i;
	return (w);
}

static uint32_t
header(uint32_t shape, uint32_t size)
{
	smlm_header_t h;

	(void)smlm_header_make(smlm_shape_id(shape), size, &h);
	return (h.raw);
}

static void
constant_section(uint8_t *constants)
{
	const uint32_t words[CONSTANT_WORDS] = {
		header(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 4), OWNER_BYTES,
		word_of(owner_bytes, 4), word_of(owner_bytes + 4, 4),
		word_of(owner_bytes + 8, 4),
		header(SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING, 2), BITS_COUNT,
		word_of(bits_bytes, 3) | UINT32_C(0x5D) << 24,
		header(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING, 4), 12, 0x4281F00F,
		0x1E2D3C4B, 0x8796A5B4,
	};

	for (int i = 0; i < CONSTANT_WORDS; i++)
		put_le(constants + 4 * i, words[i]);
}

static uint32_t
image_field(smlm_image_word_field_t f, uint32_t value)
{
	smlm_image_word_field_info_t info = { .shift = 0 };

	(void)smlm_image_word_field_lookup(f, &info);
	return (value << info.shift);
}

/* LI and LIH: slot a becomes the word k. */
static void
emit_word32(fixture_t *f, uint32_t a, uint32_t k)
{
	smlm_op_li(&f->program, a, k & 0xFFFF);
	smlm_op_lih(&f->program, a, k >> 16);
}

/*
 * Admits the code emitted into f, ended by HALT r0, with the constant
 * section, and makes its object memory, whose heap holds the byte string
 * of owner_bytes when heap is set and nothing otherwise.
 */
static void
admit(smlm_unit_t *unit, fixture_t *f, bool heap)
{
	smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	smlm_object_t o;
	smlm_sections_t sections;
	smlm_step_outcome_t step;
	smlm_owner_t owner = { .kind = SMLM_PENDING_CREATION,
	    .pc = UINT32_MAX };
	size_t scratch_bytes;
	uint32_t fill = 0;

	smlm_op_halt(&f->program, 0);
	put_le(f->table, image_field(SMLM_IMAGE_WORD_FIELD_ENTRY, 0) |
	    image_field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT, SLOTS - 1));
	f->constants = smlm_unit_alloc(CONSTANT_WORDS * 4);
	constant_section(f->constants);
	sections = (smlm_sections_t){
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = f->table, .table_bytes = sizeof(f->table),
		.code = f->program.bytes,
		.code_bytes = smlm_asm_finish(&f->program),
		.constants = f->constants,
		.constants_bytes = CONSTANT_WORDS * 4,
		.starts = f->starts, .start_words = 1,
	};
	scratch_bytes = smlm_admission_scratch_bytes(&sections);
	f->scratch = smlm_unit_alloc(scratch_bytes);
	if (smlm_admit(SMLM_ISA_ROLE_TEST, &sections, f->scratch,
	    scratch_bytes, &f->code_storage, &f->code, &f->refusal) !=
	    SMLM_ADMITTED ||
	    !smlm_objects_init(&f->storage, f->block, BLOCK_WORDS, &LAYOUT,
	    f->code, &f->objects))
		smlm_unit_fail(unit, __FILE__, __LINE__, "fixture"), exit(1);
	if (!heap)
		return;
	smlm_objects_bind(f->objects, f->code,
	    smlm_regions_init(&f->regions, UINT32_MAX));
	if (smlm_create_begin(f->objects, owner, SMLM_SPACE_HEAP,
	    smlm_shape_id(SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING), OWNER_BYTES,
	    1) != SMLM_CREATE_STARTED)
		smlm_unit_fail(unit, __FILE__, __LINE__, "heap string"), exit(1);
	do
		step = smlm_create_step(f->objects, owner, &fill, &o);
	while (step == SMLM_CREATE_MORE);
	if (step != SMLM_CREATE_DONE || o.at != HEAP_AT ||
	    !smlm_resolve(f->objects, HEAP_OWNER, &any, &o))
		smlm_unit_fail(unit, __FILE__, __LINE__, "heap string"), exit(1);
	/* The payload after the count word: element 0 at a word's low end. */
	for (uint32_t i = 0; i < OWNER_BYTES / 4; i++)
		f->block[HEAP_AT + 2 + i] = word_of(owner_bytes + 4 * i, 4);
}

/*
 * Runs the admitted program of f under strategy with the object memory
 * objects (NULL for none) until it ends.
 */
static outcome_t
run(smlm_unit_t *unit, fixture_t *f, smlm_objects_t *objects,
    smlm_dispatch_t strategy)
{
	smlm_process_t *process;
	outcome_t out;

	if (!smlm_process_start(&(smlm_start_t){ .code = f->code,
	    .objects = objects, .stack = f->stack,
	    .entry = smlm_function_id(0), .stack_words = smlm_words(SLOTS),
	    .scratch_bytes = UINT32_MAX }, &f->process, &process).started)
		smlm_unit_fail(unit, __FILE__, __LINE__, "start"), exit(1);
	out.call = smlm_interpret_by(strategy, process, smlm_fuel(1000),
	    &smlm_unstopped,
	    &out.work, NULL);
	memcpy(out.slots, f->stack, sizeof(out.slots));
	return (out);
}

static void
release(fixture_t *f)
{
	free(f->constants);
	free(f->scratch);
	free(f);
}

/* Builds the byte string of owner_bytes in a region: slot 1 its word. */
static void
emit_region_owner(fixture_t *f)
{
	emit_word32(f, 1, 8 * OWNER_BYTES);
	smlm_op_buildr(&f->program, 1, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
	for (uint32_t i = 0; i < OWNER_BYTES; i += 2) {
		smlm_op_li(&f->program, 4,
		    (uint32_t)owner_bytes[i] << 8 | owner_bytes[i + 1]);
		/* The operand is the width less one. */
		smlm_op_put(&f->program, 4, 15);
	}
	smlm_op_seal(&f->program, 1);
}

/*
 * The window load of width bits at displacement from owner and offset, its
 * bytes then reversed by REV or REV64 when reversed is set.
 */
static outcome_t
load_then(smlm_unit_t *unit, uint32_t owner, uint32_t offset,
    uint32_t displacement, uint32_t width, bool reversed,
    smlm_dispatch_t strategy)
{
	fixture_t *f = smlm_unit_alloc(sizeof(*f));
	outcome_t out;

	if (owner == REGION_OWNER)
		emit_region_owner(f);
	else
		emit_word32(f, 1, owner);
	emit_word32(f, 2, offset);
	emit_word32(f, 3, MARK);
	emit_word32(f, 4, MARK);
	smlm_op_ldw(&f->program, 3, 1, width, displacement);
	if (reversed)
		(width > 32 ? smlm_op_rev64 : smlm_op_rev)(&f->program, 3,
		    width / 8);
	admit(unit, f, true);
	out = run(unit, f, f->objects, strategy);
	release(f);
	return (out);
}

/* The window load of width bits at displacement from owner and offset. */
static outcome_t
load(smlm_unit_t *unit, uint32_t owner, uint32_t offset,
    uint32_t displacement, uint32_t width, smlm_dispatch_t strategy)
{
	return (load_then(unit, owner, offset, displacement, width, false,
	    strategy));
}

/* The width bits from bit first of bytes, the first most significant. */
static uint64_t
expected(const uint8_t *bytes, uint64_t first, uint32_t width)
{
	uint64_t v = 0;

	for (uint64_t bit = first; bit < first + width; bit++)
		v = v << 1 | ((bytes[bit / 8] >> (7 - bit % 8)) & 1u);
	return (v);
}

/*
 * Whether out is the window of width bits from bit first of bytes, read
 * by one load, resolution and range test, its place recorded as the bytes that
 * hold it, the pair's second slot left as it was for a window of one slot.
 */
static bool
loaded(const outcome_t *out, const uint8_t *bytes, uint64_t first,
    uint32_t width)
{
	uint64_t want = expected(bytes, first, width);
	uint32_t first_byte = (uint32_t)(first / 8);
	uint32_t last_byte = (uint32_t)((first + width - 1) / 8);
	const smlm_call_work_t *w = &out->work;

	return (out->call.result == SMLM_ISA_RESULT_HALTED &&
	    out->slots[3] == (uint32_t)want &&
	    out->slots[4] == (width > 32 ? (uint32_t)(want >> 32) : MARK) &&
	    w->window_loads == 1 && w->owner_resolutions == 1 &&
	    w->range_tests == 1 && w->first_byte == first_byte &&
	    w->last_byte == last_byte &&
	    w->last_reads == last_byte - first_byte + 1 &&
	    w->bytes_read == w->last_reads);
}

/*
 * Whether out faulted with Bounds, its marks in place, after one load and
 * one resolution, tests of its range tested, and no byte read.
 */
static bool
refused(const outcome_t *out, uint64_t tests)
{
	return (out->call.result == SMLM_ISA_RESULT_FAULTED &&
	    out->call.fault == SMLM_ISA_FAULT_BOUNDS &&
	    out->slots[3] == MARK && out->slots[4] == MARK &&
	    out->work.window_loads == 1 && out->work.owner_resolutions == 1 &&
	    out->work.range_tests == tests && out->work.bytes_read == 0);
}

static const smlm_dispatch_t strategies[] = { SMLM_DISPATCH_SWITCH,
    SMLM_DISPATCH_GOTO, SMLM_DISPATCH_TAIL };

static uint8_t
bit_reversal(uint8_t b)
{
	uint8_t r = 0;

	for (int i = 0; i < 8; i++)
		r = (uint8_t)(r << 1 | ((b >> i) & 1));
	return (r);
}

/*
 * A window at every start modulo eight and of every width from 1 to 64,
 * over the constant OWNER and the heap's string of the same bytes, under
 * every strategy: the start is a byte past the owner's first, so a byte
 * holding none of the window's bits lies before it and after it.  The
 * start is in the base's offset for an odd width and in the displacement
 * for an even one.  Each result is the window's bits, read from exactly
 * the bytes that hold them, with one resolution and one range test.
 */
static void
test_window_every_start_and_width(smlm_unit_t *unit)
{
	const uint32_t owners[] = { OWNER, HEAP_OWNER };
	uint32_t m, s, w, p;
	outcome_t out;

	for (uint32_t i = 0; i < OWNER_BYTES; i++)
		SMLM_CHECK(unit, bit_reversal(owner_bytes[i]) != owner_bytes[i]);
	for (s = 0; s < sizeof(strategies) / sizeof(strategies[0]); s++)
		for (uint32_t o = 0; o < 2; o++)
			for (m = 0; m < 8; m++)
				for (w = 1; w <= 64; w++) {
					p = 8 + m;
					out = w % 2 != 0 ?
					    load(unit, owners[o], p, 0, w,
					    strategies[s]) :
					    load(unit, owners[o], 8, m, w,
					    strategies[s]);
					SMLM_CHECK(unit, loaded(&out,
					    owner_bytes, p, w));
				}
}

/*
 * A window that ends at its owner's last bit gives its bits; the same
 * window one bit later, which overruns the owner by one bit into readable
 * bytes, faults with Bounds having read nothing: over the byte string
 * OWNER for every width, and over the bit string BITS, whose last byte
 * holds bits beyond its length, for every width it holds.  A window of that
 * whole last byte is refused under every strategy: the count of a bit string
 * is of bits, not of bytes.
 */
static void
test_window_owner_end(smlm_unit_t *unit)
{
	uint32_t end, w;
	outcome_t out;

	end = 8 * OWNER_BYTES;
	for (w = 1; w <= 64; w++) {
		out = load(unit, OWNER, end - w, 0, w, SMLM_DISPATCH_SWITCH);
		SMLM_CHECK(unit, loaded(&out, owner_bytes, end - w, w));
		out = load(unit, OWNER, end - w, 1, w, SMLM_DISPATCH_SWITCH);
		SMLM_CHECK(unit, refused(&out, 1));
	}
	for (w = 1; w <= BITS_COUNT; w++) {
		out = load(unit, BITS, BITS_COUNT - w, 0, w,
		    SMLM_DISPATCH_SWITCH);
		SMLM_CHECK(unit, loaded(&out, bits_bytes, BITS_COUNT - w, w));
		out = load(unit, BITS, BITS_COUNT - w + 1, 0, w,
		    SMLM_DISPATCH_SWITCH);
		SMLM_CHECK(unit, refused(&out, 1));
	}
	for (size_t s = 0; s < sizeof(strategies) / sizeof(strategies[0]);
	    s++) {
		out = load(unit, BITS, BITS_COUNT / 8 * 8, 0, 8, strategies[s]);
		SMLM_CHECK(unit, refused(&out, 1));
	}
}

/* The bytes from first on as an integer, the first least significant. */
static uint64_t
expected_little(const uint8_t *first, uint32_t bytes)
{
	uint64_t v = 0;

	for (uint32_t i = 0; i < bytes; i++)
		v += (uint64_t)first[i] << 8 * i;
	return (v);
}

/*
 * A window of 8, 16, 32 and 64 bits at every bit of its owner that leaves
 * it whole, from the first to the one that ends at the owner's last, over
 * the constant section, the heap and a region, under every strategy: its
 * bits, and at the start of a byte
 * also the integer of those bytes in the other order after a reversal.  A
 * window that ends a bit or a byte past the owner, and one that starts at
 * its end, fault with Bounds and read nothing.
 */
static void
test_window_whole_byte_widths(smlm_unit_t *unit)
{
	const uint32_t owners[] = { HEAP_OWNER, REGION_OWNER, OWNER };
	const uint32_t end = 8 * OWNER_BYTES;
	outcome_t out;
	uint64_t little;

	for (size_t s = 0; s < sizeof(strategies) / sizeof(strategies[0]); s++)
		for (uint32_t o = 0; o < 3; o++)
			for (uint32_t w = 8; w <= 64; w *= 2) {
				for (uint32_t p = 0; p <= end - w; p++) {
					out = load(unit, owners[o], p, 0, w,
					    strategies[s]);
					SMLM_CHECK(unit, loaded(&out,
					    owner_bytes, p, w));
					if (p % 8 != 0 || w == 8)
						continue;
					out = load_then(unit, owners[o], p, 0,
					    w, true, strategies[s]);
					little = expected_little(owner_bytes +
					    p / 8, w / 8);
					SMLM_CHECK(unit, out.slots[3] ==
					    (uint32_t)little && out.slots[4] ==
					    (w == 64 ? (uint32_t)(little >> 32) :
					    MARK));
				}
				for (uint32_t past = 1; past <= w; past +=
				    past == 1 ? 7 : past) {
					out = load(unit, owners[o], end - w,
					    past, w, strategies[s]);
					SMLM_CHECK(unit, refused(&out, 1));
				}
			}
}

/*
 * The last byte of the constant section, which nothing follows in memory: a
 * window of every width that ends at each of its bits gives its bits.  The
 * work counts the bytes that hold a window and not the reads themselves, so
 * a load that read a byte more is found here, by a build that reports reads
 * past an allocation.
 */
static void
test_window_section_end(smlm_unit_t *unit)
{
	const uint8_t last[] = { 0x0F, 0xF0, 0x81, 0x42, 0x4B, 0x3C, 0x2D,
	    0x1E, 0xB4, 0xA5, 0x96, 0x87 };
	const uint32_t bits = 8 * sizeof(last);
	outcome_t out;

	for (uint32_t end = bits - 7; end <= bits; end++)
		for (uint32_t w = 1; w <= 64 && w <= end; w++) {
			out = load(unit, LAST, end - w, 0, w,
			    SMLM_DISPATCH_SWITCH);
			SMLM_CHECK(unit, loaded(&out, last, end - w, w));
		}
}

/*
 * A base whose offset is 2^32 - 1 with a displacement of 1, which a
 * position computed in 32 bits wraps to the owner's first bit, one whose
 * offset is negative as an int, and one whole byte before 2^32 with a
 * displacement of a byte, for windows of whole bytes under every strategy,
 * each fault with Bounds.
 */
static void
test_window_offset_wraps(smlm_unit_t *unit)
{
	outcome_t out;

	out = load(unit, OWNER, UINT32_MAX, 1, 8, SMLM_DISPATCH_SWITCH);
	SMLM_CHECK(unit, refused(&out, 1));
	out = load(unit, OWNER, UINT32_C(1) << 31, 0, 8, SMLM_DISPATCH_SWITCH);
	SMLM_CHECK(unit, refused(&out, 1));
	for (size_t s = 0; s < sizeof(strategies) / sizeof(strategies[0]); s++)
		for (uint32_t w = 8; w <= 32; w *= 2) {
			out = load(unit, OWNER, UINT32_MAX - 7, 8, w,
			    strategies[s]);
			SMLM_CHECK(unit, refused(&out, 1));
		}
}

/*
 * A load whose destination is one of its base's two slots, by the short way of
 * whole bytes: the other slot of the base keeps its word.
 */
static void
test_window_over_its_base(smlm_unit_t *unit)
{
	const uint32_t base[] = { HEAP_OWNER, 8 };
	fixture_t *f;
	outcome_t out;

	for (size_t s = 0; s < sizeof(strategies) / sizeof(strategies[0]); s++)
		for (uint32_t a = 0; a < 2; a++) {
			f = smlm_unit_alloc(sizeof(*f));
			emit_word32(f, 1, base[0]);
			emit_word32(f, 2, base[1]);
			smlm_op_ldw(&f->program, (uint8_t)(1 + a), 1, 32, 0);
			admit(unit, f, true);
			out = run(unit, f, f->objects, strategies[s]);
			SMLM_CHECK(unit, out.slots[1 + a] ==
			    (uint32_t)expected(owner_bytes, 8, 32) &&
			    out.slots[2 - a] == base[1 - a]);
			release(f);
		}
}

/*
 * LDBY: the byte at a slot's index and a constant, the sum modulo 2^32, over
 * the byte string in the constants and the one in the heap, under every
 * strategy: each byte by three ways to say its index, and none before the
 * first, past the last or far from both, which fault with Bounds and write
 * nothing.
 */
static void
test_window_byte_at(smlm_unit_t *unit)
{
	const uint32_t owners[] = { OWNER, HEAP_OWNER };
	const uint32_t count = sizeof(owner_bytes);
	const struct {
		uint32_t	index;
		int32_t		addend;
	} none[] = {
		{ count, 0 }, { count - 1, 1 }, { 0, -1 }, { 5, -6 },
		{ UINT32_MAX, 0 }, { UINT32_MAX, -128 }, { INT32_MAX, 1 },
		{ UINT32_C(1) << 31, -1 }, { UINT32_C(1) << 30, 0 },
		{ UINT32_C(1) << 29, 0 }, { (UINT32_C(1) << 30) + 1, -1 },
	};
	const int32_t addends[] = { 0, 1, -1, 127, -128 };
	const size_t faults = sizeof(none) / sizeof(none[0]);
	const size_t ways = sizeof(addends) / sizeof(addends[0]);

	for (size_t s = 0; s < sizeof(strategies) / sizeof(strategies[0]); s++)
		for (size_t c = 0; c < 2 * (faults + ways * count); c++) {
			const size_t n = c / 2;
			const bool faulted = n < faults;
			const uint32_t at = faulted ? 0 :
			    (uint32_t)((n - faults) / ways);
			const int32_t addend = faulted ? none[n].addend :
			    addends[(n - faults) % ways];
			const uint32_t index = faulted ? none[n].index :
			    at - (uint32_t)addend;
			fixture_t *f = smlm_unit_alloc(sizeof(*f));
			outcome_t out;

			emit_word32(f, 1, owners[c % 2]);
			emit_word32(f, 2, index);
			smlm_op_ldby(&f->program, 1, 1, 2, addend);
			admit(unit, f, true);
			out = run(unit, f, f->objects, strategies[s]);
			SMLM_CHECK(unit, out.slots[1] == (faulted ?
			    owners[c % 2] : owner_bytes[at]) &&
			    out.slots[2] == index);
			release(f);
		}
}

/*
 * Owner words that give no bytes fault with Bounds after the resolution
 * and before any range test: null, an interior word of OWNER, a word one
 * byte past its header, the word past the heap's frontier where the next
 * object would be built, and the heap string's word in a process whose
 * own heap is empty, which another process's heap would give.  A process
 * without object memory reads no constant.
 */
static void
test_window_owner_refused(smlm_unit_t *unit)
{
	const uint32_t words[] = { 0, IMAGE(1), OWNER | 1,
	    HEAP_OWNER + 4 * (1 + 1 + OWNER_BYTES / 4) };
	fixture_t *f;
	outcome_t out;

	for (size_t i = 0; i < sizeof(words) / sizeof(words[0]); i++) {
		out = load(unit, words[i], 0, 0, 8, SMLM_DISPATCH_SWITCH);
		SMLM_CHECK(unit, refused(&out, 0));
	}
	for (int empty = 0; empty < 2; empty++) {
		f = smlm_unit_alloc(sizeof(*f));
		emit_word32(f, 1, empty ? HEAP_OWNER : OWNER);
		emit_word32(f, 2, 0);
		emit_word32(f, 3, MARK);
		emit_word32(f, 4, MARK);
		smlm_op_ldw(&f->program, 3, 1, 8, 0);
		admit(unit, f, false);
		out = run(unit, f, empty ? f->objects : NULL,
		    SMLM_DISPATCH_SWITCH);
		SMLM_CHECK(unit, refused(&out, 0));
		release(f);
	}
}

/*
 * REV by every n from 2 to 4 and REV64 by every n from 2 to 8, over a
 * value whose bytes above the low n are ones: each gives the low n bytes
 * byte-swapped, zeros above, as a 64-bit byte swap of the n bytes shifted
 * down gives them.
 */
static void
test_reversal_every_width(smlm_unit_t *unit)
{
	const uint64_t value = UINT64_C(0x8877665544332211);
	uint64_t low, want;
	fixture_t *f;
	outcome_t out;

	for (uint32_t pair = 0; pair < 2; pair++)
		for (uint32_t n = 2; n <= (pair ? 8u : 4u); n++) {
			low = n == 8 ? value : (value & ((UINT64_C(1) <<
			    8 * n) - 1)) | ~UINT64_C(0) << 8 * n;
			if (!pair)
				low = (uint32_t)low;
			want = __builtin_bswap64(value) >> (64 - 8 * n);
			f = smlm_unit_alloc(sizeof(*f));
			emit_word32(f, 3, (uint32_t)low);
			emit_word32(f, 4, (uint32_t)(low >> 32));
			(pair ? smlm_op_rev64 : smlm_op_rev)(&f->program, 3, n);
			admit(unit, f, false);
			out = run(unit, f, NULL, SMLM_DISPATCH_SWITCH);
			SMLM_CHECK(unit, out.call.result ==
			    SMLM_ISA_RESULT_HALTED &&
			    out.slots[3] == (uint32_t)want &&
			    out.slots[4] == (pair ? (uint32_t)(want >> 32) :
			    (uint32_t)(low >> 32)));
			release(f);
		}
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_window_every_start_and_width),
	SMLM_UNIT_CASE(test_window_owner_end),
	SMLM_UNIT_CASE(test_window_whole_byte_widths),
	SMLM_UNIT_CASE(test_window_section_end),
	SMLM_UNIT_CASE(test_window_offset_wraps),
	SMLM_UNIT_CASE(test_window_byte_at),
	SMLM_UNIT_CASE(test_window_owner_refused),
	SMLM_UNIT_CASE(test_window_over_its_base),
	SMLM_UNIT_CASE(test_reversal_every_width),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
