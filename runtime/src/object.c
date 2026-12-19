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

/*
 * Where a collection stands.  Marking clears the bitmap, takes the top
 * frame, visits the listed slots of each frame from the top down, visits
 * the scratch objects in address order and pays the walks owed; between
 * the roots it traces to an empty stack.  The rest, compute, update and
 * slide, is one unit.
 */
typedef enum stage {
	STAGE_NONE = 0,			/* no collection is under way */
	STAGE_CLEAR,
	STAGE_TOP,
	STAGE_FRAMES,
	STAGE_SCRATCH,
	STAGE_WALK,
	STAGE_REST,
} stage_t;

/*
 * The state of the collection under way, all of it, so that a step resumes
 * after the last unit the step before it did and does none twice.  Every
 * field is a number: the working memory is found from the object memory
 * and the frames are given to each step, so the state holds no pointer.
 *
 * request: the heap words the collection point asked for.
 * original: the original frontier, in heap words, the frontier at which
 *   the collection started; only the slide moves the frontier.
 * live: the heap words marked so far.
 * depth: the entries of the mark stack in use.  Each entry is the block
 *   word of an object's header and the payload index of the reference it
 *   has found and not yet followed, NONE while the search for its first goes
 *   on; only the top entry is ever NONE, as an entry below it found the
 *   reference whose object is above it.
 * seek: the payload index of the top entry's object that tracing examines
 *   next.
 * fill, fill_end: the heap words of the object marking reached last whose
 *   bits are not yet set, from fill below fill_end; none when equal.  Its
 *   header's bit is set when it is marked.
 * owed: the lowest block word of an object marked without a stack entry
 *   that a walk still owes, NONE when none is owed.
 * walk: the block word from which the walk under way reads the bitmap
 *   next, NONE when no walk is under way.  While the object a walk took is
 *   traced, it is the end of that object.
 * cursor: in STAGE_CLEAR the next word of the bitmap to clear, in
 *   STAGE_SCRATCH the block word of the header of the scratch object
 *   visited.
 * field: the payload index of that scratch object that STAGE_SCRATCH
 *   examines next, NONE while its header is not yet read.
 * base, pc, bound: the frame whose slots STAGE_FRAMES visits, the slots
 *   below bound from the stack word base, its root map the one at pc.
 * map_word, slots: the next word of that root map to read, and the slots
 *   of the word read before it not yet visited.
 */
typedef struct collection collection_t;

struct collection {
	stage_t		stage;
	uint32_t	request;
	uint32_t	original;
	uint32_t	live;
	uint32_t	depth;
	uint32_t	seek;
	uint32_t	fill;
	uint32_t	fill_end;
	uint32_t	owed;
	uint32_t	walk;
	uint32_t	cursor;
	uint32_t	field;
	uint32_t	base;
	uint32_t	pc;
	uint32_t	bound;
	uint32_t	map_word;
	uint32_t	slots;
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
	collection_t		 collection;
	/* The collector's working memory (smlm_block_layout_t). */
	uint32_t		 mark_at;
	uint32_t		 blocks_at;
	uint32_t		 mark_stack_at;
	uint32_t		 mark_stack_entries;
	bool			 collect_always;
	smlm_collections_t	 collections;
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

/*
 * One step of the collection under way, the view its units work through:
 * the object memory, its collection's state (s), the frames of its
 * process, and the collector's working memory, the mark bitmap (bit h for
 * heap word h), the block table and the mark stack.  Built afresh by each
 * step; nothing of it outlives the step but what it wrote through s.
 */
typedef struct collector collector_t;

struct collector {
	smlm_objects_t		*objects;
	collection_t		*s;
	const smlm_frames_t	*frames;
	uint32_t		*bits;
	uint32_t		*blocks;
	uint32_t		*stack;
};

#define	NONE	UINT32_MAX

/*
 * What one unit of a collection left: more to do, or the collection's end,
 * with the room made, HeapLimit after marking, or Bounds for a word or a
 * frame that marking refused.
 */
typedef enum unit_outcome {
	UNIT_MORE = 1,
	UNIT_THERE,
	UNIT_HEAP_LIMIT,
	UNIT_BOUNDS,
} unit_outcome_t;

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
static smlm_create_outcome_t measure(const smlm_objects_t *objects,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words, smlm_description_t *d, uint32_t *size);
static void	count_collection(smlm_objects_t *objects, uint32_t live);
static bool	may_hold_reference(const smlm_objects_t *objects, uint32_t at,
    smlm_description_t *d);
static bool	is_reference(const smlm_objects_t *objects, uint32_t at,
    uint32_t index);
static bool	next_reference(const smlm_objects_t *objects, uint32_t at,
    uint32_t from, uint32_t *index);
static uint32_t	next_marked(const collector_t *c, uint32_t at);
static unit_outcome_t collect_unit(collector_t *c);
static unit_outcome_t mark_unit(collector_t *c);
static void	fill_unit(collector_t *c);
static unit_outcome_t trace_unit(collector_t *c);
static unit_outcome_t frame_unit(collector_t *c);
static unit_outcome_t scratch_unit(collector_t *c);
static unit_outcome_t walk_unit(collector_t *c);
static unit_outcome_t top_frame(collector_t *c);
static unit_outcome_t end_marking(collector_t *c);
static unit_outcome_t finish(collector_t *c);
static bool	mark(collector_t *c, uint32_t word);
static void	push(collector_t *c, uint32_t at);
static bool	moved(const collector_t *c, uint32_t word, uint32_t *to);
static bool	update_fields(collector_t *c, uint32_t at);
static bool	update_frames(collector_t *c);
static bool	update_scratch(collector_t *c);
static bool	update_heap(collector_t *c);
static uint32_t	compute(collector_t *c);
static void	slide(collector_t *c, uint32_t prefix);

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
	/* Nor may a collection begun before it go on. */
	objects->collection.stage = STAGE_NONE;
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
	uint32_t at[7], words[7];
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
	at[4] = l.mark_at;
	words[4] = smlm_start_map_words(l.heap_words);
	at[5] = l.blocks_at;
	words[5] = smlm_start_map_words(l.heap_words);
	at[6] = l.mark_stack_at;
	/* Every offset of a block smaller than 2^31 bytes is a word. */
	if (block_words > (UINT32_C(1) << 31) / SMLM_IMAGE_WORD_BYTES - 1 ||
	    ckd_mul(&words[6], l.mark_stack_entries, UINT32_C(2)) ||
	    (l.heap_words > 0 && l.mark_stack_entries == 0))
		return (false);
	for (int i = 0; i < 7; i++) {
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
		.mark_at = l.mark_at,
		.blocks_at = l.blocks_at,
		.mark_stack_at = l.mark_stack_at,
		.mark_stack_entries = l.mark_stack_entries,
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
	smlm_create_outcome_t measured;
	smlm_description_t d;
	smlm_header_t header;
	uint32_t at, end, size, total;

	if (objects->creation.active)
		return (SMLM_CREATE_BUSY);
	measured = measure(objects, space, shape, count, source_words, &d,
	    &size);
	if (measured != SMLM_CREATE_STARTED)
		return (measured);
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

/*
 * The description and payload size of the object a creation of shape in
 * space would make, for smlm_create_begin(): SMLM_CREATE_STARTED with both
 * filled, or the refusal that comes before any room is tested.
 */
static smlm_create_outcome_t
measure(const smlm_objects_t *objects, smlm_space_kind_t space,
    smlm_shape_id_t shape, int32_t count, uint32_t source_words,
    smlm_description_t *d, uint32_t *size)
{
	uint32_t unit;

	if ((space != SMLM_SPACE_HEAP && space != SMLM_SPACE_SCRATCH) ||
	    !smlm_code_describe(objects->code, shape, d))
		return (SMLM_CREATE_REFUSED);
	/* What one read of the source gives: an element, or the payload. */
	unit = d->element && d->element_bits > 0 ? 1 : d->slots;
	if (source_words != 0 && source_words != unit)
		return (SMLM_CREATE_REFUSED);
	*size = d->slots;
	if (d->element) {
		if (count < 0)
			return (SMLM_CREATE_NEGATIVE);
		if (!smlm_element_size(d, (uint32_t)count, size))
			return (SMLM_CREATE_TOO_LARGE);
	}
	return (SMLM_CREATE_STARTED);
}

bool
smlm_create_words(const smlm_objects_t *objects, smlm_space_kind_t space,
    smlm_shape_id_t shape, int32_t count, uint32_t source_words,
    uint32_t *words)
{
	smlm_description_t d;
	uint32_t size;

	if (measure(objects, space, shape, count, source_words, &d, &size) !=
	    SMLM_CREATE_STARTED)
		return (false);
	/* Below the element payload limit, so the header does not wrap. */
	*words = size + SMLM_IMAGE_OBJECT_HEADER_WORDS;
	return (true);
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

/* ------------------------------------------------------------ collector */

void
smlm_objects_collect_always(smlm_objects_t *objects)
{
	objects->collect_always = true;
}

smlm_collections_t
smlm_objects_collections(const smlm_objects_t *objects)
{
	return (objects->collections);
}

/*
 * Only marking reads a word that the process wrote and could refuse it, and
 * marking writes the working memory alone, so every refusal and the
 * HeapLimit test come before the first word of the process changes.  The
 * update and the slide meet only words that marking accepted and headers
 * that creations wrote; the resolver reads the start map and the frontier,
 * which neither changes before the slide, so the update's second answer for
 * a word is marking's.
 */
smlm_room_outcome_t
smlm_heap_make_room(smlm_objects_t *objects, const smlm_frames_t *frames,
    uint32_t words)
{
	smlm_room_outcome_t outcome;
	uint32_t used;

	if (!smlm_collection_begin(objects, words, &outcome))
		return (outcome);
	while (!smlm_collection_step(objects, frames, UINT32_MAX, &used,
	    &outcome))
		continue;
	return (outcome);
}

bool
smlm_collection_begin(smlm_objects_t *objects, uint32_t words,
    smlm_room_outcome_t *decided)
{
	if (objects->collection.stage != STAGE_NONE) {
		*decided = SMLM_ROOM_BOUNDS;
		return (false);
	}
	if (words > objects->heap.words) {
		*decided = SMLM_ROOM_HEAP_LIMIT;
		return (false);
	}
	if (!objects->collect_always && smlm_heap_has_room(objects, words)) {
		*decided = SMLM_ROOM_THERE;
		return (false);
	}
	/* A creation writes beyond the frontier that the slide moves back. */
	if (objects->creation.active) {
		*decided = SMLM_ROOM_BOUNDS;
		return (false);
	}
	objects->collection = (collection_t){
		.stage = STAGE_CLEAR,
		.request = words,
		.original = objects->heap_frontier - objects->heap.at,
		.owed = NONE,
		.walk = NONE,
	};
	return (true);
}

bool
smlm_collection_step(smlm_objects_t *objects, const smlm_frames_t *frames,
    uint32_t units, uint32_t *used, smlm_room_outcome_t *ended)
{
	collector_t c = {
		.objects = objects,
		.s = &objects->collection,
		.frames = frames,
		.bits = objects->block + objects->mark_at,
		.blocks = objects->block + objects->blocks_at,
		.stack = objects->block + objects->mark_stack_at,
	};
	unit_outcome_t outcome = UNIT_MORE;

	*used = 0;
	if (c.s->stage == STAGE_NONE) {
		*ended = SMLM_ROOM_BOUNDS;
		return (true);
	}
#ifdef SMLM_OBJECT_SEED_FILL_DROPPED
	c.s->fill = c.s->fill_end;
#endif
	while (outcome == UNIT_MORE && *used < units) {
		outcome = collect_unit(&c);
		(*used)++;
	}
	switch (outcome) {
	case UNIT_MORE:
		return (false);
	case UNIT_THERE:
		*ended = SMLM_ROOM_THERE;
		break;
	case UNIT_HEAP_LIMIT:
		*ended = SMLM_ROOM_HEAP_LIMIT;
		break;
	case UNIT_BOUNDS:
		*ended = SMLM_ROOM_BOUNDS;
		break;
	}
	c.s->stage = STAGE_NONE;
	return (true);
}

bool
smlm_collection_pending(const smlm_objects_t *objects)
{
	return (objects->collection.stage != STAGE_NONE);
}

/* Adds a collection that found live live words to the counts. */
static void
count_collection(smlm_objects_t *objects, uint32_t live)
{
	smlm_collections_t *k = &objects->collections;
	uint64_t sum;

	if (k->count < UINT64_MAX)
		k->count++;
	k->live_words = ckd_add(&sum, k->live_words, (uint64_t)live) ?
	    UINT64_MAX : sum;
	if (live > k->most_live_words)
		k->most_live_words = live;
}

/*
 * Whether the object whose header a creation wrote at block word at may
 * hold a reference, with its shape's description in *d.  Packed elements,
 * an array of elements of no slot and the records of a scope hold none.
 */
static bool
may_hold_reference(const smlm_objects_t *objects, uint32_t at,
    smlm_description_t *d)
{
	smlm_header_t header = { .raw = objects->block[at] };

	return (smlm_code_describe(objects->code, smlm_header_shape(header),
	    d) && !(d->element && (d->element_bits > 0 || d->slots == 0)));
}

/*
 * Whether payload word index of the object whose header a creation wrote at
 * block word at holds a reference: a bitmap shape's bitmap says, or for an
 * array or vector of a run of slots the bitmap of one element applied to
 * each.  An array of a run of slots has no count word.
 */
static bool
is_reference(const smlm_objects_t *objects, uint32_t at, uint32_t index)
{
	smlm_description_t d;
	uint32_t slot;

	if (!may_hold_reference(objects, at, &d))
		return (false);
	slot = d.element ? index % d.slots : index;
	return ((smlm_code_shape_bitmap(objects->code, d.stated_by,
	    slot / 32) >> slot % 32 & 1) != 0);
}

/*
 * The index of the first payload word at or after from of the object whose
 * header a creation wrote at block word at that holds a reference, in
 * *index, and true; false when none does.
 */
static bool
next_reference(const smlm_objects_t *objects, uint32_t at, uint32_t from,
    uint32_t *index)
{
	smlm_header_t header = { .raw = objects->block[at] };

	for (uint32_t p = from; p < smlm_header_size(header); p++)
		if (is_reference(objects, at, p)) {
			*index = p;
			return (true);
		}
	return (false);
}

/*
 * The block word of the first marked heap word at or above block word at,
 * or the original frontier's.  Marking marks objects whole, so from the
 * end of an object or of the live prefix the next marked word is a header.
 */
static uint32_t
next_marked(const collector_t *c, uint32_t at)
{
	uint32_t h = at - c->objects->heap.at, word;

	while (h < c->s->original) {
		/* Bits at and above the original frontier are clear. */
		word = c->bits[h / 32] >> h % 32;
		if (word != 0) {
			h += (uint32_t)__builtin_ctz(word);
			break;
		}
		h += 32 - h % 32;
	}
	return (c->objects->heap.at + (h < c->s->original ? h : c->s->original));
}

/*
 * Does the next unit of the collection under way, work of a fixed bound
 * whatever the heap holds, and records its cursor with its work.  Each
 * stage moves to the next in the unit that finds its own sequence done.
 */
static unit_outcome_t
collect_unit(collector_t *c)
{
	collection_t *s = c->s;

	switch (s->stage) {
	case STAGE_CLEAR:
		/* Every bit a later phase reads, the last word's whole. */
		if (s->cursor < smlm_start_map_words(s->original))
			c->bits[s->cursor++] = 0;
		if (s->cursor >= smlm_start_map_words(s->original))
			s->stage = STAGE_TOP;
		return (UNIT_MORE);
	case STAGE_TOP:
		return (top_frame(c));
	case STAGE_FRAMES:
	case STAGE_SCRATCH:
	case STAGE_WALK:
		return (mark_unit(c));
	case STAGE_REST:
		return (finish(c));
	case STAGE_NONE:
		break;
	}
	return (UNIT_BOUNDS);
}

/*
 * One unit of marking from the roots: the bits of the object reached last
 * come first, then tracing until the stack is empty, and only then the
 * next root or the walk's next word, so each root is traced to an empty
 * stack before the next is taken.
 */
static unit_outcome_t
mark_unit(collector_t *c)
{
	collection_t *s = c->s;

	if (s->fill < s->fill_end) {
		fill_unit(c);
		return (UNIT_MORE);
	}
	if (s->depth > 0)
		return (trace_unit(c));
	if (s->stage == STAGE_FRAMES)
		return (frame_unit(c));
	if (s->stage == STAGE_SCRATCH)
		return (scratch_unit(c));
	return (walk_unit(c));
}

/*
 * Sets the bits of the payload of the object marked last that one word of
 * the bitmap holds.  Only a walk and the compute read payload bits, and
 * neither runs before every fill is done.
 */
static void
fill_unit(collector_t *c)
{
	collection_t *s = c->s;
	uint32_t end = s->fill - s->fill % 32 + 32, n;

	if (end > s->fill_end)
		end = s->fill_end;
	n = end - s->fill;
	c->bits[s->fill / 32] |= (n == 32 ? UINT32_MAX :
	    (UINT32_C(1) << n) - 1) << s->fill % 32;
	s->fill = end;
}

/*
 * Examines payload word seek of the top entry's object.  A word that holds
 * no reference only advances seek.  At a reference, or past the payload's
 * end, the reference that the entry found before it is followed, after the
 * entry has taken the new one or, past the end, been given up: so an entry
 * is given up before its last reference is followed, and a list holds one
 * entry and a tree as many as its depth.
 */
static unit_outcome_t
trace_unit(collector_t *c)
{
	collection_t *s = c->s;
	uint32_t *top = c->stack + 2 * (s->depth - 1);
	uint32_t at = top[0], follow = top[1];
	uint32_t size = smlm_header_size((smlm_header_t){
	    .raw = c->objects->block[at] });

	if (s->seek < size && !is_reference(c->objects, at, s->seek)) {
		s->seek++;
		return (UNIT_MORE);
	}
	if (s->seek < size) {
		top[1] = s->seek++;
	} else if (--s->depth > 0) {
		/* The new top resumes after the reference it has not followed. */
		top = c->stack + 2 * (s->depth - 1);
		s->seek = top[1] + 1;
	}
	if (follow == NONE)
		return (UNIT_MORE);
	return (mark(c, c->objects->block[at + 1 + follow]) ? UNIT_MORE :
	    UNIT_BOUNDS);
}

/*
 * Takes the top frame, whose function's frame size bounds its slots.
 * Bounds for a PC that names no function or a frame that leaves the stack.
 */
static unit_outcome_t
top_frame(collector_t *c)
{
	const smlm_frames_t *frames = c->frames;
	smlm_function_t function;

	if (!smlm_code_function_at(c->objects->code,
	    smlm_code_units(frames->pc), &function) ||
	    frames->base > frames->words ||
	    function.last_slot.raw >= frames->words - frames->base)
		return (UNIT_BOUNDS);
	c->s->base = frames->base;
	c->s->pc = frames->pc;
	c->s->bound = function.last_slot.raw + 1;
	c->s->map_word = 0;
	c->s->slots = 0;
	c->s->stage = STAGE_FRAMES;
	return (UNIT_MORE);
}

/*
 * One unit of the frames' roots: marks from the next slot listed in the
 * root-map word read last, reads the next word of the frame's root map, or
 * moves to the frame below by its call's record, which bounds that frame's
 * slots at the record slot, so no frame's visit reads the record, the
 * arguments or the results of the frame above it and each slot is visited
 * once.  Past the bottom frame come the scratch's roots.  Bounds for a
 * record whose slot reaches below the stack.  The seeded fault
 * SMLM_OBJECT_SEED_TOP_FRAME_ONLY visits the top frame alone.
 */
static unit_outcome_t
frame_unit(collector_t *c)
{
	collection_t *s = c->s;
	smlm_frame_record_t record;
	uint32_t slot;

	if (s->slots != 0) {
		slot = (s->map_word - 1) * 32 + (uint32_t)__builtin_ctz(s->slots);
		s->slots &= s->slots - 1;
		return (mark(c, c->frames->stack[s->base + slot]) ? UNIT_MORE :
		    UNIT_BOUNDS);
	}
	if (s->map_word < smlm_start_map_words(s->bound)) {
		s->slots = smlm_code_root_bits(c->objects->code,
		    smlm_code_units(s->pc), s->map_word, s->bound);
		s->map_word++;
		return (UNIT_MORE);
	}
#ifdef SMLM_OBJECT_SEED_TOP_FRAME_ONLY
	s->base = 0;
#endif
	if (s->base == 0) {
		s->stage = STAGE_SCRATCH;
		s->cursor = c->objects->scratch.at;
		s->field = NONE;
		return (UNIT_MORE);
	}
	record = smlm_frame_record_read(c->frames->stack[s->base - 1]);
	if (record.slot >= s->base)
		return (UNIT_BOUNDS);
	s->base -= 1 + record.slot;
	s->pc = record.pc;
	s->bound = record.slot;
	s->map_word = 0;
	return (UNIT_MORE);
}

/*
 * One unit of the scratch's roots, which are the reference words of the
 * scratch objects: reads the header of the next scratch object, marks from
 * one payload word of the object whose header was read if it holds a
 * reference, or moves past that object once its payload is examined.  A
 * scratch object takes no stack entry, so marking from the scratch needs
 * none even where there is no heap and no stack.  The scratch below its
 * frontier is a run of whole objects from its start; Bounds for a size
 * that leaves it or an object the collector's access refuses, so that the
 * update, which relies on every scratch object resolving, never meets one.
 * After the last come the walks owed.
 */
static unit_outcome_t
scratch_unit(collector_t *c)
{
	const smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	collection_t *s = c->s;
	uint32_t end = frontier(c->objects, SMLM_SPACE_SCRATCH), at = s->cursor;
	uint32_t size, index;
	smlm_description_t d;
	smlm_object_t o;

	if (s->field == NONE && at >= end) {
		s->stage = STAGE_WALK;
		return (UNIT_MORE);
	}
	size = smlm_header_size((smlm_header_t){
	    .raw = c->objects->block[at] });
	if (s->field == NONE) {
		if (size > end - at - 1 || !smlm_resolve(c->objects,
		    at * SMLM_IMAGE_WORD_BYTES, &any, &o))
			return (UNIT_BOUNDS);
		s->field = may_hold_reference(c->objects, at, &d) ? 0 : size;
		return (UNIT_MORE);
	}
	if (s->field < size) {
		index = s->field++;
		if (!is_reference(c->objects, at, index))
			return (UNIT_MORE);
		return (mark(c, c->objects->block[at + 1 + index]) ?
		    UNIT_MORE : UNIT_BOUNDS);
	}
	s->cursor = at + 1 + size;
	s->field = NONE;
	return (UNIT_MORE);
}

/*
 * One unit of the walks owed once the roots are traced: reads the bitmap
 * word at the walk's cursor.  Marking marks objects whole, so the first
 * marked word there is a header, and its object is traced as if just
 * reached, an entry on the empty stack.  An object left during a walk below
 * its cursor owes another; each walk is owed by an object first marked
 * since the last, so the walks end, and with none owed marking ends.  The
 * seeded fault SMLM_OBJECT_SEED_NO_WALK pays none.
 */
static unit_outcome_t
walk_unit(collector_t *c)
{
	collection_t *s = c->s;
	uint32_t end = c->objects->heap.at + s->original, h, word, at;
	smlm_description_t d;

#ifdef SMLM_OBJECT_SEED_NO_WALK
	s->owed = NONE;
#endif
	if (s->walk == NONE) {
		if (s->owed == NONE)
			return (end_marking(c));
		s->walk = s->owed;
		s->owed = NONE;
		return (UNIT_MORE);
	}
	if (s->walk >= end) {
		s->walk = NONE;
		return (UNIT_MORE);
	}
	h = s->walk - c->objects->heap.at;
	word = c->bits[h / 32] >> h % 32;
	if (word == 0) {
		s->walk += 32 - h % 32;
		return (UNIT_MORE);
	}
	at = s->walk + (uint32_t)__builtin_ctz(word);
	s->walk = at + 1 + smlm_header_size((smlm_header_t){
	    .raw = c->objects->block[at] });
	/*
	 * The stack is empty, and holds one entry at least: a walk is owed only
	 * by a heap object, and an object memory with a heap has a stack.
	 */
	if (may_hold_reference(c->objects, at, &d))
		push(c, at);
	return (UNIT_MORE);
}

/*
 * The ending of marking, in the unit that finds no walk owed: the live
 * words are known, and a request that does not fit in what they leave ends
 * the collection with HeapLimit, counted, before any word of the process
 * has changed.
 */
static unit_outcome_t
end_marking(collector_t *c)
{
	if (c->s->request > c->objects->heap.words - c->s->live) {
		count_collection(c->objects, c->s->live);
		return (UNIT_HEAP_LIMIT);
	}
	c->s->stage = STAGE_REST;
	return (UNIT_MORE);
}

/*
 * The rest of the collection after marking, in one unit: the block table,
 * the update of every reference word, the slide, and the counts.
 */
static unit_outcome_t
finish(collector_t *c)
{
	uint32_t prefix = compute(c);

	/* Never false: marking accepted each word and each scratch object. */
	if (!update_frames(c) || !update_scratch(c) || !update_heap(c))
		return (UNIT_BOUNDS);
	slide(c, prefix);
	count_collection(c->objects, c->s->live);
	return (UNIT_THERE);
}

/*
 * Marks the heap object that the reference word names, if it is one not
 * yet marked: its words counted live, its header's bit set and the bits of
 * its payload owed to the fill units that come next, and if it may hold a
 * reference a stack entry for it, or where the stack is full the walk it
 * owes, unless the walk under way reaches it: an object at or above the
 * end of the object that walk took.  Null, the scratch and the image need
 * nothing.
 * False for a word the collector's access refuses.
 */
static bool
mark(collector_t *c, uint32_t word)
{
	const smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	collection_t *s = c->s;
	smlm_description_t d;
	smlm_object_t o;
	uint32_t h;

	if (word == 0)
		return (true);
	if (!smlm_resolve(c->objects, word, &any, &o))
		return (false);
	if (o.space != SMLM_SPACE_HEAP)
		return (true);
	h = o.at - c->objects->heap.at;
	/* The header's bit, set here, marks the object once whatever follows. */
	if (map_has(c->bits, h))
		return (true);
	c->bits[h / 32] |= UINT32_C(1) << h % 32;
	s->fill = h + 1;
	s->fill_end = h + 1 + o.size;
	s->live += 1 + o.size;
	if (!may_hold_reference(c->objects, o.at, &d))
		return (true);
	if (s->depth < c->objects->mark_stack_entries)
		push(c, o.at);
	else if ((s->walk == NONE || o.at < s->walk) && o.at < s->owed)
		s->owed = o.at;
	return (true);
}

/* Pushes an entry for the object at block word at, its search not begun. */
static void
push(collector_t *c, uint32_t at)
{
	collection_t *s = c->s;

	c->stack[2 * s->depth] = at;
	c->stack[2 * s->depth + 1] = NONE;
	s->depth++;
	s->seek = 0;
}

/*
 * The reference word that names the object the word names once the slide
 * has moved it, in *to: the start of the heap plus the marked words below
 * the object, its block's count and the marked bits below it in its word.
 * Null, the scratch and the image keep their word.  The seeded fault
 * SMLM_OBJECT_SEED_DESTINATION_PAST puts every destination a word higher.
 */
static bool
moved(const collector_t *c, uint32_t word, uint32_t *to)
{
	const smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	smlm_object_t o;
	uint32_t h;

	*to = word;
	if (word == 0)
		return (true);
	if (!smlm_resolve(c->objects, word, &any, &o))
		return (false);
	if (o.space == SMLM_SPACE_HEAP) {
		h = o.at - c->objects->heap.at;
		*to = (c->objects->heap.at + c->blocks[h / 32] +
		    (uint32_t)__builtin_popcount(c->bits[h / 32] &
		    ((UINT32_C(1) << h % 32) - 1))) * SMLM_IMAGE_WORD_BYTES;
#ifdef SMLM_OBJECT_SEED_DESTINATION_PAST
		*to += SMLM_IMAGE_WORD_BYTES;
#endif
	}
	return (true);
}

/*
 * Updates the reference fields of the object at block word at, of the heap
 * or the scratch, once each in ascending order, through the writing funnel.
 */
static bool
update_fields(collector_t *c, uint32_t at)
{
	const smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	writable_t object;
	uint32_t p, word;

	if (!next_reference(c->objects, at, 0, &p))
		return (true);
	if (!writable_of(c->objects, at * SMLM_IMAGE_WORD_BYTES, &any, &object))
		return (false);
	do {
		if (!moved(c, object.words[1 + p], &word))
			return (false);
		put_word(object, 1 + p, word);
	} while (next_reference(c->objects, at, p + 1, &p));
	return (true);
}

/*
 * Updates the slots that the root maps list in every frame, from the top
 * frame down, each below its frame's bound, as marking visited them.
 */
static bool
update_frames(collector_t *c)
{
	const smlm_frames_t *frames = c->frames;
	smlm_frame_record_t record;
	smlm_function_t function;
	uint32_t base, bound, pc, bits, *slot;

	if (!smlm_code_function_at(c->objects->code,
	    smlm_code_units(frames->pc), &function) ||
	    frames->base > frames->words ||
	    function.last_slot.raw >= frames->words - frames->base)
		return (false);
	base = frames->base;
	pc = frames->pc;
	bound = function.last_slot.raw + 1;
	for (;;) {
		for (uint32_t w = 0; w < smlm_start_map_words(bound); w++) {
			bits = smlm_code_root_bits(c->objects->code,
			    smlm_code_units(pc), w, bound);
			for (; bits != 0; bits &= bits - 1) {
				slot = frames->stack + base + w * 32 +
				    (uint32_t)__builtin_ctz(bits);
				if (!moved(c, *slot, slot))
					return (false);
			}
		}
#ifdef SMLM_OBJECT_SEED_TOP_FRAME_ONLY
		base = 0;
#endif
		if (base == 0)
			return (true);
		record = smlm_frame_record_read(frames->stack[base - 1]);
		if (record.slot >= base)
			return (false);
		base -= 1 + record.slot;
		pc = record.pc;
		bound = record.slot;
	}
}

/* Updates the reference fields of the scratch objects in address order. */
static bool
update_scratch(collector_t *c)
{
	uint32_t end = frontier(c->objects, SMLM_SPACE_SCRATCH);
	uint32_t size;

	for (uint32_t at = c->objects->scratch.at; at < end; at += 1 + size) {
		size = smlm_header_size((smlm_header_t){
		    .raw = c->objects->block[at] });
		if (size > end - at - 1 || !update_fields(c, at))
			return (false);
	}
	return (true);
}

/* Updates the reference fields of every marked heap object. */
static bool
update_heap(collector_t *c)
{
	uint32_t end = c->objects->heap.at + c->s->original;

	for (uint32_t at = next_marked(c, c->objects->heap.at); at < end;
	    at = next_marked(c, at + 1 + smlm_header_size((smlm_header_t){
	    .raw = c->objects->block[at] })))
		if (!update_fields(c, at))
			return (false);
	return (true);
}

/*
 * Fills the block table, each block's count the marked words below it, and
 * returns the live prefix, the heap words below the first unmarked one.
 */
static uint32_t
compute(collector_t *c)
{
	uint32_t prefix = c->s->original, sum = 0, gap;

	for (uint32_t b = 0; b < smlm_start_map_words(c->s->original); b++) {
		c->blocks[b] = sum;
		sum += (uint32_t)__builtin_popcount(c->bits[b]);
		if (prefix == c->s->original && c->bits[b] != UINT32_MAX) {
			gap = b * 32 + (uint32_t)__builtin_ctz(~c->bits[b]);
			if (gap < prefix)
				prefix = gap;
		}
	}
	return (prefix);
}

/*
 * Moves the frontier back to the end of the live prefix and slides each
 * marked object above it down to the frontier in address order, ascending
 * word by word with its start bits, then publishes it.  Its destination is
 * at or below its source, so a word written was read already, of its own
 * object or of one before it; the next object's header is read after the
 * last word of this one is written, and is intact.
 */
static void
slide(collector_t *c, uint32_t prefix)
{
	smlm_objects_t *objects = c->objects;
	uint32_t *map = objects->block + objects->heap.map_at;
	uint32_t end = objects->heap.at + c->s->original;
	uint32_t to, total;

	publish(objects, SMLM_SPACE_HEAP, objects->heap.at + prefix);
	for (uint32_t at = next_marked(c, objects->heap_frontier); at < end;
	    at = next_marked(c, at + total)) {
		total = 1 + smlm_header_size((smlm_header_t){
		    .raw = objects->block[at] });
		to = objects->heap_frontier;
		for (uint32_t i = 0; i < total; i++) {
			objects->block[to + i] = objects->block[at + i];
			map_put(map, to + i - objects->heap.at, i == 0);
		}
		publish(objects, SMLM_SPACE_HEAP, to + total);
	}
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
