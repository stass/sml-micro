/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory of a process: the allocation interface and the
 * resolver (object.h; design section 6).
 *
 * A space is a run of words of the block with a frontier: below it lie
 * complete objects, each a header and its payload, and the start map of the
 * space has a bit set exactly at each header.  A creation writes its object
 * beyond the frontier, at most SMLM_ISA_CREATION_CHUNK words a step, each word
 * with its start bit, and the step that writes the last word moves the
 * frontier past it; nothing else moves a frontier forward.  The scratch's
 * frontier is the bump offset of the region state the object memory is
 * bound to, so ENTER and LEAVE (smlm_region_enter, smlm_region_leave) move
 * it too, LEAVE back to its mark, releasing the region's objects.  So the bits below a
 * frontier are exact, and the resolver, which reads a header only where
 * the map of a space below its frontier has a bit, reads only headers that
 * a creation wrote.  The maps are not cleared at the start: no bit beyond a
 * frontier is read.
 *
 * How an object of a shape is laid out (its description, its size from its
 * count) is read from the shape table of the code, which admission judged,
 * and from the generated tables of spec/image; the built-in byte and bit
 * strings are packed a byte wide with a count of bytes or bits.
 *
 * The constant section is the code's, read-only: admission found every
 * object of it complete, of a shape no write accepts, and of the size its
 * count gives, and derived its start map.  Every write to an object goes
 * through a writable_t, which only writable_of() makes and only from an
 * object of the heap or the scratch, so no write reaches the section.
 */

#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "load.h"
#include "object.h"
#include "smlm_image.h"
#include "units.h"

/*
 * A space of the block: words [at, at + words), complete below its frontier
 * (frontier()), with its start map at map_at.
 */
typedef struct space space_t;

struct space {
	uint32_t	at;
	uint32_t	words;
	uint32_t	map_at;
};

/*
 * The region state (object.h): the current bump offset and ceiling, and the
 * marks in use, marks[0] the outermost and marks[depth - 1] the innermost.
 */
struct smlm_regions {
	smlm_region_state_t	now;
	smlm_region_state_t	marks[SMLM_ISA_REGION_MARKS];
	uint32_t		depth;
};

static_assert(sizeof(smlm_regions_t) <= sizeof(smlm_regions_storage_t),
    "the region state fits its storage");
static_assert(_Alignof(smlm_regions_t) <= _Alignof(smlm_regions_storage_t),
    "the region state is aligned in its storage");

/*
 * The creation under way, if any: the instruction that began it (owner),
 * its space, its header's word, its shape
 * and the header made from it, the payload size and count it validated
 * before writing, its source's words, a packed element's bits (0 for any
 * other source), the bits of its last word that hold elements (tail_mask),
 * and the words of the object (header included)
 * written so far.
 */
typedef struct creation creation_t;

struct creation {
	bool			active;
	smlm_owner_t		owner;
	bool			count_word;
	smlm_space_kind_t	space;
	smlm_shape_id_t		shape;
	smlm_header_t		header;
	uint32_t		at;
	uint32_t		size;
	uint32_t		count;
	uint32_t		source_words;
	uint32_t		element_bits;
	uint32_t		tail_mask;
	uint32_t		written;
};

struct smlm_objects {
	uint32_t		*block;
	const smlm_code_t	*code;
	space_t			 heap;
	space_t			 scratch;
	uint32_t		 heap_frontier;
	/* The scratch's frontier and room; NULL until bound. */
	smlm_regions_t		*regions;
	creation_t		 creation;
};

/*
 * An object a write may change: one the resolver found below the frontier
 * of the heap or the scratch, for a writing access, as the words of the
 * block from its header on, and the report of it.  Only writable_of()
 * makes one, and only from the block's spaces; an object of the constant
 * section, which is the code's read-only bytes and not words of the block,
 * has no writable_t.  Every write to a published object, its header
 * included, passes through put_word() with one.
 */
typedef struct writable writable_t;

struct writable {
	uint32_t	*words;
	smlm_object_t	 object;
};

static_assert(sizeof(smlm_objects_t) <= sizeof(smlm_objects_storage_t),
    "smlm_objects_storage_t is too small for the object memory");
static_assert(_Alignof(smlm_objects_t) <= _Alignof(smlm_objects_storage_t),
    "smlm_objects_storage_t is too weakly aligned for the object memory");
static_assert(SMLM_IMAGE_WORD_BYTES == sizeof(uint32_t),
    "a word of the object memory is a uint32_t");
static_assert(SMLM_IMAGE_COUNT_WORD == 0,
    "the count word is the first payload word");
static_assert(SMLM_IMAGE_OBJECT_HEADER_WORDS == 1, "a header is one word");
static_assert(SMLM_IMAGE_ELEMENT_PAYLOAD_WORDS <
    (UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS) &&
    SMLM_IMAGE_MAX_SHAPES <=
    (UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SHAPE_BITS),
    "every size and shape a creation writes fits its header field");

static bool	accepts(const smlm_objects_t *objects,
    const smlm_access_t *access, const smlm_object_t *object);
static bool	disjoint(uint32_t a, uint32_t a_words, uint32_t b,
    uint32_t b_words);
static bool	element_count(const smlm_objects_t *objects,
    const smlm_object_t *object, const smlm_description_t *d, uint32_t *count);
static bool	element_at(const smlm_objects_t *objects,
    const smlm_object_t *object, uint32_t index, smlm_description_t *d);
static bool	inside(uint32_t at, uint32_t words, uint32_t block_words);
static bool	map_has(const uint32_t *map, uint32_t bit);
static uint32_t	packed_tail_mask(uint32_t count, uint32_t element_bits);
static uint32_t	packed_fill(uint32_t value, uint32_t element_bits);
static uint32_t	payload_word(const smlm_objects_t *objects,
    const smlm_object_t *object, uint32_t index);
static void	map_put(uint32_t *map, uint32_t bit, bool set);
static void	put_word(writable_t object, uint32_t at, uint32_t value);
static bool	reaches_image(const smlm_access_t *access);
static bool	resolve_block(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object);
static space_t	*space_of(smlm_objects_t *objects, smlm_space_kind_t space);
static uint32_t	frontier(const smlm_objects_t *objects, smlm_space_kind_t space);
static uint32_t	room_end(const smlm_objects_t *objects, smlm_space_kind_t space);
static void	publish(smlm_objects_t *objects, smlm_space_kind_t space,
    uint32_t end);
static bool	same_description(const smlm_objects_t *objects,
    const smlm_description_t *d, const smlm_access_t *access);
static bool	writable_of(smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, writable_t *object);

bool
smlm_header_make(smlm_shape_id_t shape, uint32_t size, smlm_header_t *header)
{
	if (size >= UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS ||
	    shape.raw >= UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SHAPE_BITS)
		return (false);
	header->raw = shape.raw << SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT | size;
	return (true);
}

smlm_regions_t *
smlm_regions_init(smlm_regions_storage_t *storage, uint32_t scratch_bytes)
{
	smlm_regions_t *regions = (smlm_regions_t *)(void *)storage;

	*regions = (smlm_regions_t){ .now = { .bump = 0,
	    .ceiling = scratch_bytes } };
	return (regions);
}

/*
 * The ceiling is never below the bump offset, so the new one is the bump
 * offset plus the smaller of limit and the room left, and no sum wraps.
 */
bool
smlm_region_enter(smlm_regions_t *regions, uint32_t limit)
{
	uint32_t room;

	if (regions->depth >= SMLM_ISA_REGION_MARKS)
		return (false);
	regions->marks[regions->depth] = regions->now;
	regions->depth++;
	room = regions->now.ceiling - regions->now.bump;
	regions->now.ceiling = regions->now.bump + (limit < room ? limit : room);
	return (true);
}

bool
smlm_region_leave(smlm_regions_t *regions)
{
	if (regions->depth == 0)
		return (false);
	regions->depth--;
	regions->now = regions->marks[regions->depth];
	return (true);
}

smlm_region_state_t
smlm_region_now(const smlm_regions_t *regions)
{
	return (regions->now);
}

uint32_t
smlm_region_depth(const smlm_regions_t *regions)
{
	return (regions->depth);
}

bool
smlm_region_mark(const smlm_regions_t *regions, uint32_t level,
    smlm_region_state_t *saved)
{
	if (level == 0 || level > regions->depth)
		return (false);
	*saved = regions->marks[level - 1];
	return (true);
}

bool
smlm_objects_for(const smlm_objects_t *objects, const smlm_code_t *code)
{
	return (objects->code == code);
}

void
smlm_objects_bind(smlm_objects_t *objects, const smlm_code_t *copy,
    smlm_regions_t *regions)
{
	/* Below 2^31: the block is (smlm_objects_init). */
	uint32_t scratch_bytes = objects->scratch.words * SMLM_IMAGE_WORD_BYTES;

	objects->code = copy;
	objects->regions = regions;
	if (regions->now.ceiling > scratch_bytes)
		regions->now.ceiling = scratch_bytes;
	/*
	 * The process's pending construction is the one creation under way, so
	 * none begun before its start may be taken for it.
	 */
	smlm_create_abandon(objects);
}

bool
smlm_objects_init(smlm_objects_storage_t *storage, uint32_t *block,
    uint32_t block_words, const smlm_block_layout_t *layout,
    const smlm_code_t *code, smlm_objects_t **objects)
{
	/*
	 * Admission bounds the section, so every word offset of it is an image
	 * reference's.
	 */
	static_assert(SMLM_IMAGE_MAX_CONSTANT_BYTES <=
	    UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT,
	    "an image reference reaches every word of the constant section");
	smlm_block_layout_t l;
	uint32_t at[4], words[4];
	smlm_objects_t *o;

	/* Read once: the layout judged is the layout kept. */
	l = *layout;
	at[0] = l.heap_at;
	words[0] = l.heap_words;
	at[1] = l.heap_map_at;
	words[1] = smlm_start_map_words(l.heap_words);
	at[2] = l.scratch_at;
	words[2] = l.scratch_words;
	at[3] = l.scratch_map_at;
	words[3] = smlm_start_map_words(l.scratch_words);
	/* Every offset of a block smaller than 2^31 bytes is a word. */
	if (block_words > (UINT32_C(1) << 31) / SMLM_IMAGE_WORD_BYTES - 1)
		return (false);
	for (int i = 0; i < 4; i++) {
		if (!inside(at[i], words[i], block_words))
			return (false);
		for (int j = 0; j < i; j++)
			if (!disjoint(at[i], words[i], at[j], words[j]))
				return (false);
	}

	o = (smlm_objects_t *)(void *)storage;
	*o = (smlm_objects_t){
		.block = block,
		.code = code,
		.heap = { .at = l.heap_at, .words = l.heap_words,
		    .map_at = l.heap_map_at },
		.scratch = { .at = l.scratch_at, .words = l.scratch_words,
		    .map_at = l.scratch_map_at },
		.heap_frontier = l.heap_at,
	};
	*objects = o;
	return (true);
}

uint32_t
smlm_object_word(const smlm_object_t *object)
{
	uint32_t word;

	word = object->at * SMLM_IMAGE_WORD_BYTES;
	if (object->space == SMLM_SPACE_IMAGE)
		word |= UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT;
	return (word);
}

uint32_t
smlm_frontier(const smlm_objects_t *objects, smlm_space_kind_t space)
{
	if (space == SMLM_SPACE_IMAGE)
		return (smlm_code_constants(objects->code).words);
	return (frontier(objects, space));
}

bool
smlm_heap_has_room(const smlm_objects_t *objects, uint32_t words)
{
	uint32_t end;

	return (!ckd_add(&end, objects->heap_frontier, words) &&
	    end <= room_end(objects, SMLM_SPACE_HEAP));
}

bool
smlm_creation_pending(const smlm_objects_t *objects)
{
	return (objects->creation.active);
}

smlm_create_outcome_t
smlm_create_begin(smlm_objects_t *objects, smlm_owner_t owner,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words)
{
	smlm_description_t d;
	smlm_header_t header;
	space_t *s;
	uint32_t at, end, size, total, unit;

	if (objects->creation.active)
		return (SMLM_CREATE_BUSY);
	s = space_of(objects, space);
	if (s == NULL || !smlm_code_describe(objects->code, shape, &d))
		return (SMLM_CREATE_REFUSED);
	/* What one read of the source gives: an element, or the payload. */
	unit = d.element && d.element_bits > 0 ? 1 : d.slots;
	if (source_words != 0 && source_words != unit)
		return (SMLM_CREATE_REFUSED);

	size = d.slots;
	if (d.element) {
		if (count < 0)
			return (SMLM_CREATE_NEGATIVE);
		if (!smlm_element_size(&d, (uint32_t)count, &size))
			return (SMLM_CREATE_TOO_LARGE);
	}
	total = size + SMLM_IMAGE_OBJECT_HEADER_WORDS;
	at = frontier(objects, space);
	if (ckd_add(&end, at, total) || end > room_end(objects, space))
		return (SMLM_CREATE_NO_ROOM);
	/* Both fields fit (the assertions above): never refused here. */
	if (!smlm_header_make(shape, size, &header))
		return (SMLM_CREATE_REFUSED);

	objects->creation = (creation_t){
		.active = true,
		.owner = owner,
		.count_word = d.count_word,
		.space = space,
		.shape = shape,
		.header = header,
		.at = at,
		.size = size,
		.count = d.element ? (uint32_t)count : 0,
		.source_words = source_words,
		.element_bits = d.element ? d.element_bits : 0,
		.tail_mask = d.element && d.element_bits > 0 ?
		    packed_tail_mask((uint32_t)count, d.element_bits) :
		    UINT32_MAX,
		.written = 0,
	};
	return (SMLM_CREATE_STARTED);
}

smlm_step_outcome_t
smlm_create_step(smlm_objects_t *objects, smlm_owner_t owner,
    const uint32_t *source, smlm_object_t *object)
{
	creation_t *c;
	space_t *s;
	uint32_t n, p, total, value, w;

	c = &objects->creation;
	if (!c->active)
		return (SMLM_CREATE_IDLE);
	/*
	 * The seeded fault SMLM_OBJECT_SEED_ANY_OWNER (test/CMakeLists.txt)
	 * drops the comparison, so a step continues any creation under way.
	 */
#ifndef SMLM_OBJECT_SEED_ANY_OWNER
	if (c->owner.kind != owner.kind || c->owner.pc != owner.pc)
		return (SMLM_CREATE_NOT_OWNER);
#else
	(void)owner;
#endif
	s = space_of(objects, c->space);
	total = c->size + SMLM_IMAGE_OBJECT_HEADER_WORDS;
	n = total - c->written;
	if (n > SMLM_ISA_CREATION_CHUNK)
		n = SMLM_ISA_CREATION_CHUNK;
	for (w = c->written; w < c->written + n; w++) {
		if (w == 0)
			value = c->header.raw;
		else if (w == 1 && c->count_word)
			value = c->count;
		else {
			p = w - SMLM_IMAGE_OBJECT_HEADER_WORDS -
			    (c->count_word ? 1 : 0);
			value = source == NULL || c->source_words == 0 ? 0 :
			    c->element_bits > 0 ?
			    packed_fill(source[0], c->element_bits) :
			    source[p % c->source_words];
			/* Padding is zero, whatever the source holds there. */
			if (w + 1 == total)
				value &= c->tail_mask;
		}
		objects->block[c->at + w] = value;
		map_put(objects->block + s->map_at, c->at + w - s->at, w == 0);
	}
	c->written += n;
	if (c->written < total)
		return (SMLM_CREATE_MORE);

	publish(objects, c->space, c->at + total);
	*object = (smlm_object_t){ .space = c->space, .at = c->at,
	    .shape = c->shape, .size = c->size };
	c->active = false;
	return (SMLM_CREATE_DONE);
}

void
smlm_create_abandon(smlm_objects_t *objects)
{
	objects->creation.active = false;
}

bool
smlm_resolve(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	const smlm_constants_t k = smlm_code_constants(objects->code);
	smlm_header_t header;
	smlm_object_t found;
	uint32_t w;

	if (word >> SMLM_IMAGE_IMAGE_REFERENCE_BIT == 0)
		return (resolve_block(objects, word, access, object));
	if (word % SMLM_IMAGE_WORD_BYTES != 0 || !reaches_image(access))
		return (false);
	w = (word & ~(UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT)) /
	    SMLM_IMAGE_WORD_BYTES;
	if (w >= k.words || !map_has(k.starts, w))
		return (false);
	/* Admission found the object at a start bit whole in the section. */
	header.raw = smlm_load_le(k.bytes + (size_t)w * SMLM_IMAGE_WORD_BYTES,
	    SMLM_IMAGE_WORD_BYTES);
	found = (smlm_object_t){ .space = SMLM_SPACE_IMAGE, .at = w,
	    .shape = smlm_header_shape(header),
	    .size = smlm_header_size(header) };
	if (!accepts(objects, access, &found))
		return (false);
	*object = found;
	return (true);
}

/*
 * The resolver for the heap and the scratch: an object below the frontier
 * of either, by the rule smlm_resolve() states, or false.  A word with the
 * image bit names none.
 */
static bool
resolve_block(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	const space_t *s;
	smlm_header_t header;
	smlm_object_t found;
	uint32_t end, w;

	if (word == 0 || word % SMLM_IMAGE_WORD_BYTES != 0)
		return (false);
	/*
	 * A word with the image bit is past every space: the block is smaller
	 * than 2^31 bytes.
	 */
	w = word / SMLM_IMAGE_WORD_BYTES;
	if (w >= objects->heap.at && w < frontier(objects, SMLM_SPACE_HEAP)) {
		s = &objects->heap;
		found.space = SMLM_SPACE_HEAP;
	} else if (w >= objects->scratch.at &&
	    w < frontier(objects, SMLM_SPACE_SCRATCH)) {
		s = &objects->scratch;
		found.space = SMLM_SPACE_SCRATCH;
	} else
		return (false);
	end = frontier(objects, found.space);
	if (!map_has(objects->block + s->map_at, w - s->at))
		return (false);
	header.raw = objects->block[w];
	/*
	 * A payload ends below the frontier whatever the start map holds, so
	 * no word of the block outside the space is reached.
	 */
	if (smlm_header_size(header) > end - w - 1)
		return (false);
	found.at = w;
	found.shape = smlm_header_shape(header);
	found.size = smlm_header_size(header);
	if (!accepts(objects, access, &found))
		return (false);
	*object = found;
	return (true);
}

/*
 * Resolves word for the writing access and fills *object with the words of
 * the object found, or returns false: only an object of the heap or the
 * scratch passes.  The seeded fault SMLM_OBJECT_SEED_WRITE_IMAGE takes an
 * object of the constant section as the collector would, its word offset
 * in the section read as one in the block.
 */
static bool
writable_of(smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, writable_t *object)
{
	smlm_object_t found;

#ifdef SMLM_OBJECT_SEED_WRITE_IMAGE
	smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };

	if (word >> SMLM_IMAGE_IMAGE_REFERENCE_BIT != 0 &&
	    smlm_resolve(objects, word, &any, &found)) {
		*object = (writable_t){ .words = objects->block + found.at,
		    .object = found };
		return (true);
	}
#endif
	if (!resolve_block(objects, word, access, &found))
		return (false);
	*object = (writable_t){ .words = objects->block + found.at,
	    .object = found };
	return (true);
}

/* Writes value to word at of the object, its header word 0. */
static void
put_word(writable_t object, uint32_t at, uint32_t value)
{
	object.words[at] = value;
}

bool
smlm_object_load(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, uint32_t index, uint32_t *value)
{
	smlm_object_t o;

	/*
	 * The resolver kept the payload inside its space or section.  The
	 * seeded fault SMLM_OBJECT_SEED_NO_LOAD_BOUND (test/CMakeLists.txt)
	 * drops the bound on index.
	 */
	if (!smlm_resolve(objects, word, access, &o))
		return (false);
#ifndef SMLM_OBJECT_SEED_NO_LOAD_BOUND
	if (index >= o.size)
		return (false);
#endif
	*value = payload_word(objects, &o, index);
	return (true);
}

bool
smlm_object_tag(const smlm_objects_t *objects, uint32_t word, uint32_t *tag)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_TAG };
	smlm_description_t d;
	smlm_object_t o;

	/* The resolver passes a constructor shape of the table only. */
	if (!smlm_resolve(objects, word, &access, &o) ||
	    !smlm_code_describe(objects->code, o.shape, &d))
		return (false);
	*tag = d.shape.link;
	return (true);
}

bool
smlm_object_length(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t *count)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD, .shape = shape };
	smlm_description_t d;
	smlm_object_t o;

	return (smlm_resolve(objects, word, &access, &o) &&
	    smlm_code_describe(objects->code, o.shape, &d) && d.element &&
	    element_count(objects, &o, &d, count));
}

/*
 * A packed element lies inside one payload word: its width in bits
 * divides 32, so neither element step shifts a word by 32 or reads a
 * second word for one element.
 */
static_assert(SMLM_IMAGE_MAX_PACKED_WIDTH <= 2,
    "a packed width of 3 bytes would cross a payload word");

bool
smlm_object_element_load(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, uint32_t *value)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD, .shape = shape };
	smlm_description_t d;
	smlm_object_t o;
	uint32_t bit, i, slots;

	if (!smlm_resolve(objects, word, &access, &o) ||
	    !element_at(objects, &o, index, &d))
		return (false);
	if (d.element_bits > 0) {
		/* The element's bits, zero-extended; element 0 at the low end. */
		bit = index * d.element_bits;
		value[0] = (payload_word(objects, &o, 1 + bit / 32) >>
		    (bit % 32)) & ((UINT32_C(1) << d.element_bits) - 1);
		return (true);
	}
	slots = smlm_element_slots(&d.shape);
	for (i = 0; i < slots; i++)
		value[i] = payload_word(objects, &o, index * slots + i);
	return (true);
}

bool
smlm_object_element_store(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, const uint32_t *value)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_STORE, .shape = shape };
	smlm_description_t d;
	writable_t w;
	uint32_t at, bit, i, mask, slots;

	if (!writable_of(objects, word, &access, &w) ||
	    !element_at(objects, &w.object, index, &d))
		return (false);
	if (d.element_bits > 0) {
		/* Only the element's low bits enter the object. */
		bit = index * d.element_bits;
		mask = ((UINT32_C(1) << d.element_bits) - 1) << bit % 32;
		at = SMLM_IMAGE_OBJECT_HEADER_WORDS + 1 + bit / 32;
		put_word(w, at, (w.words[at] & ~mask) |
		    ((value[0] << (bit % 32)) & mask));
		return (true);
	}
	slots = smlm_element_slots(&d.shape);
	for (i = 0; i < slots; i++)
		put_word(w, SMLM_IMAGE_OBJECT_HEADER_WORDS + index * slots + i,
		    value[i]);
	return (true);
}

bool
smlm_object_store(smlm_objects_t *objects, uint32_t word, smlm_shape_id_t shape,
    uint32_t index, uint32_t value)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_STORE, .shape = shape };
	smlm_description_t d;
	writable_t w;

	if (!writable_of(objects, word, &access, &w) || index >= w.object.size ||
	    !smlm_code_describe(objects->code, w.object.shape, &d) ||
	    (d.count_word && index == SMLM_IMAGE_COUNT_WORD))
		return (false);
	put_word(w, SMLM_IMAGE_OBJECT_HEADER_WORDS + index, value);
	return (true);
}

bool
smlm_freeze(smlm_objects_t *objects, uint32_t word, smlm_shape_id_t vector)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_FREEZE, .shape = vector };
	smlm_header_t header;
	writable_t array;

	if (!writable_of(objects, word, &access, &array) ||
	    !smlm_header_make(vector, array.object.size, &header))
		return (false);
	put_word(array, 0, header.raw);
	return (true);
}

/*
 * Whether the object found is one the access accepts, by the table of
 * design section 6, "One resolver"; the spaces were judged already.
 */
static bool
accepts(const smlm_objects_t *objects, const smlm_access_t *access,
    const smlm_object_t *object)
{
	smlm_description_t d;
	smlm_shape_t named;
	bool table;

	table = smlm_code_describe(objects->code, object->shape, &d) && d.table;
	switch (access->kind) {
	case SMLM_ACCESS_LOAD:
		return (table && object->shape.raw == access->shape.raw);
	case SMLM_ACCESS_TAG:
#ifdef SMLM_OBJECT_SEED_TAG_ANY_KIND
		/* The seeded fault of test/CMakeLists.txt: every kind. */
		return (table);
#else
		return (table &&
		    d.shape.kind == SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR);
#endif
	case SMLM_ACCESS_STORE:
		return (table && d.writable &&
		    object->shape.raw == access->shape.raw);
	case SMLM_ACCESS_CALL:
#ifdef SMLM_OBJECT_SEED_CALL_ANY_OBJECT
		/* A seeded fault: any table object. */
		return (table);
#else
		return (table && d.shape.kind == SMLM_IMAGE_SHAPE_KIND_CLOSURE);
#endif
	case SMLM_ACCESS_FREEZE:
#ifdef SMLM_OBJECT_SEED_FREEZE_ANY_OBJECT
		/* The seeded fault of test/CMakeLists.txt: any table object. */
		(void)named;
		return (table);
#else
		return (table && smlm_code_shape(objects->code, access->shape,
		    &named) && named.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR &&
		    object->shape.raw == named.link);
#endif
	case SMLM_ACCESS_KERNEL:
		return (table && d.element &&
		    (!access->writes || d.writable) &&
		    same_description(objects, &d, access));
	case SMLM_ACCESS_OWNER:
		return (object->shape.raw ==
		    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING ||
		    object->shape.raw == SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING);
	case SMLM_ACCESS_COLLECTOR:
		return (true);
	}
	return (false);
}

/*
 * Payload word index of an object the resolver found, below its size: the
 * resolver kept a payload of the block below its space's frontier, and
 * admission found each object of the section whole in it.
 */
static uint32_t
payload_word(const smlm_objects_t *objects, const smlm_object_t *object,
    uint32_t index)
{
	if (object->space == SMLM_SPACE_IMAGE)
		return (smlm_load_le(smlm_code_constants(objects->code).bytes +
		    ((size_t)object->at + 1 + index) * SMLM_IMAGE_WORD_BYTES,
		    SMLM_IMAGE_WORD_BYTES));
	return (objects->block[object->at + 1 + index]);
}

/*
 * The count of elements of an object of the element description d that
 * the resolver found: of a run of slots, its size over its slots
 * (count_word is clear only when slots > 0); else its count word, if it
 * has one.  False, giving nothing, where the object has no count word.
 * Every object's size is the one its count gives: a creation derives the
 * size from the count, admission refuses a constant whose size is another,
 * no store writes a count word and the freeze keeps the size.
 */
static bool
element_count(const smlm_objects_t *objects, const smlm_object_t *object,
    const smlm_description_t *d, uint32_t *count)
{
	if (!d->count_word)
		*count = object->size / d->slots;
	else if (object->size > SMLM_IMAGE_COUNT_WORD)
		*count = payload_word(objects, object, SMLM_IMAGE_COUNT_WORD);
	else
		return (false);
	return (true);
}

/*
 * Fills *d with the description of the object the resolver found for an
 * element access, or returns false when its shape has no element
 * description or index, read unsigned, is not below the object's count.
 * Below the count the element lies inside the payload, since the size is
 * the one the count gives: a run's index times its slots plus its slots
 * is at most the size, and a packed element's bit lies below the count's
 * bits, which fit the payload, so neither product wraps.  The seeded fault
 * SMLM_OBJECT_SEED_NO_ELEMENT_BOUND drops the index test.
 */
static bool
element_at(const smlm_objects_t *objects, const smlm_object_t *object,
    uint32_t index, smlm_description_t *d)
{
	uint32_t count;

	if (!smlm_code_describe(objects->code, object->shape, d) ||
	    !d->element || !element_count(objects, object, d, &count))
		return (false);
#ifndef SMLM_OBJECT_SEED_NO_ELEMENT_BOUND
	if (index >= count)
		return (false);
#else
	(void)count;
	(void)index;
#endif
	return (true);
}

/*
 * A payload word of packed elements each equal to the low element_bits
 * bits of value (design section 6, "An allocation"): the high bits of a
 * hand-built slot reach no element.  element_bits divides 32.
 */
static uint32_t
packed_fill(uint32_t value, uint32_t element_bits)
{
	uint32_t fill, bits;

	fill = element_bits >= 32 ? value :
	    value & ((UINT32_C(1) << element_bits) - 1);
	for (bits = element_bits; bits < 32; bits *= 2)
		fill |= fill << bits;
	return (fill);
}

/*
 * The bits of a packed object's last payload word that hold its count
 * elements of element_bits bits (design section 6, "Padding is zero from
 * creation on"): every bit when they fill whole words; else the bytes they
 * reach from the word's low end, and of a bit string's last byte only the
 * bits of its length, from bit 7 down (design section 7, "Bit syntax").
 * Elements of 8 or 16 bits end on a byte, so only a bit string has a
 * partial byte.
 */
static uint32_t
packed_tail_mask(uint32_t count, uint32_t element_bits)
{
	uint32_t bits, whole;

	bits = (uint32_t)((uint64_t)count * element_bits % 32);
	if (bits == 0)
		return (UINT32_MAX);
	/* The bits of the whole bytes, then the high bits of the next byte. */
	whole = bits / 8 * 8;
	return (((UINT32_C(1) << whole) - 1) |
	    ((UINT32_C(0xFF) << (8 - bits % 8)) & 0xFF) << whole);
}

/*
 * Whether the element description d is exactly the access's: the packed
 * width, or the slots of a run and the reference bit of each, compared a
 * bitmap word at a time: at most 2,048 words, as an element has at most
 * element_payload_words slots.  Bits past the slots name no slot and are
 * not compared.
 */
static bool
same_description(const smlm_objects_t *objects, const smlm_description_t *d,
    const smlm_access_t *access)
{
	uint32_t i, left, mask, words;

	if (d->shape.width != access->width || d->shape.slots != access->slots)
		return (false);
	words = (d->shape.slots + 31) / 32;
	for (i = 0; i < words; i++) {
		left = d->shape.slots - i * 32;
		mask = left < 32 ? (UINT32_C(1) << left) - 1 : UINT32_MAX;
		if (smlm_code_shape_bitmap(objects->code, d->stated_by, i) !=
		    (access->references[i] & mask))
			return (false);
	}
	return (true);
}

/*
 * Whether the access may reach the image: only those named here, which
 * write nothing there.
 */
static bool
reaches_image(const smlm_access_t *access)
{
	switch (access->kind) {
	case SMLM_ACCESS_LOAD:
	case SMLM_ACCESS_TAG:
	case SMLM_ACCESS_CALL:
	case SMLM_ACCESS_OWNER:
	case SMLM_ACCESS_COLLECTOR:
		return (true);
	case SMLM_ACCESS_KERNEL:
		return (!access->writes);
	case SMLM_ACCESS_STORE:
	case SMLM_ACCESS_FREEZE:
		return (false);
	}
	return (false);
}

static space_t *
space_of(smlm_objects_t *objects, smlm_space_kind_t space)
{
	if (space == SMLM_SPACE_HEAP)
		return (&objects->heap);
	if (space == SMLM_SPACE_SCRATCH)
		return (&objects->scratch);
	return (NULL);
}

/*
 * The frontier of the heap or the scratch, in words of the block.  The
 * scratch's is the bump offset of the region state (design section 6, "The
 * scratch's frontier is its bump offset"), a whole number of words; an
 * unbound scratch is empty.
 */
static uint32_t
frontier(const smlm_objects_t *objects, smlm_space_kind_t space)
{
	if (space == SMLM_SPACE_HEAP)
		return (objects->heap_frontier);
	if (objects->regions == NULL)
		return (objects->scratch.at);
	return (objects->scratch.at +
	    objects->regions->now.bump / SMLM_IMAGE_WORD_BYTES);
}

/*
 * Where the room of the heap or the scratch ends, in words of the block:
 * the end of the heap; the ceiling of the scratch, whole words under it,
 * which the binding keeps within the scratch (smlm_objects_bind), and no
 * room in an unbound scratch.  The seeded fault SMLM_OBJECT_SEED_SCRATCH_END
 * (test/CMakeLists.txt) ends the scratch's room at the end of the scratch,
 * so a region allocation passes its ceiling.
 */
static uint32_t
room_end(const smlm_objects_t *objects, smlm_space_kind_t space)
{
	if (space == SMLM_SPACE_HEAP)
		return (objects->heap.at + objects->heap.words);
	if (objects->regions == NULL)
		return (objects->scratch.at);
#ifdef SMLM_OBJECT_SEED_SCRATCH_END
	return (objects->scratch.at + objects->scratch.words);
#else
	return (objects->scratch.at +
	    objects->regions->now.ceiling / SMLM_IMAGE_WORD_BYTES);
#endif
}

/* Moves the frontier of the heap or the scratch forward to end. */
static void
publish(smlm_objects_t *objects, smlm_space_kind_t space, uint32_t end)
{
	if (space == SMLM_SPACE_HEAP)
		objects->heap_frontier = end;
	else
		objects->regions->now.bump = (end - objects->scratch.at) *
		    SMLM_IMAGE_WORD_BYTES;
}

/* Whether words [at, at + words) lie in the block and miss word 0. */
static bool
inside(uint32_t at, uint32_t words, uint32_t block_words)
{
	uint32_t end;

	return (words == 0 || (at > 0 && !ckd_add(&end, at, words) &&
	    end <= block_words));
}

/* Whether two runs of words, each inside the block, share no word. */
static bool
disjoint(uint32_t a, uint32_t a_words, uint32_t b, uint32_t b_words)
{
	return (a_words == 0 || b_words == 0 || a + a_words <= b ||
	    b + b_words <= a);
}

static bool
map_has(const uint32_t *map, uint32_t bit)
{
	return ((map[bit / 32] >> bit % 32 & 1) != 0);
}

static void
map_put(uint32_t *map, uint32_t bit, bool set)
{
	uint32_t mask;

	mask = UINT32_C(1) << bit % 32;
	map[bit / 32] = set ? map[bit / 32] | mask : map[bit / 32] & ~mask;
}
