/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory's own header: its layout, where smlm_objects_t is
 * complete, and its one access funnel, the resolver, with the writing
 * funnel and the field load and store built on it.  The interpreter's
 * steps inline the resolver's heap leg, which nearly every access takes;
 * the other legs stay out of line in object.c, and object.h exports the
 * resolver and the field load and store out of line for every other
 * caller, which sees smlm_objects_t opaque.  Only object.c and the
 * interpreter (interp.c, through steps.h) define SMLM_OBJECT_ACCESS or
 * SMLM_INTERPRETER first and include it: the compile seed
 * objects_outside_access proves that another includer fails, and the
 * build check object_access_chokepoint refuses any other source that
 * defines either.
 */

#ifndef SMLM_OBJECT_ACCESS_H
#define SMLM_OBJECT_ACCESS_H

#if !defined(SMLM_OBJECT_ACCESS) && !defined(SMLM_INTERPRETER)
#error "object_access.h is the object memory's own header"
#endif

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "bit_write.h"
#include "load.h"
#include "object.h"
#include "shape_table.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_sched.h"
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
 * A creation: its space, its header's word, its shape and the header made
 * from it, the payload size and count it validated before writing, its
 * source's words, a packed element's bits (0 for any other source), the
 * bits of its last word that hold elements (tail_mask), and the words of
 * the object (header included) written so far.
 */
typedef struct creation creation_t;

struct creation {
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
 * Where a collection stands; the stages run in the order declared here.
 * Marking clears the bitmap, takes the top frame, visits the listed slots
 * of each frame from the top down, visits the scratch objects in address
 * order and pays the walks owed; between the roots it traces to an empty
 * stack.  Computing fills the block table.  Updating takes the top frame
 * again and walks the frames and the scratch as marking did, then the
 * marked heap objects by the bitmap.  Sliding moves the marked objects
 * above the live prefix down.
 */
typedef enum stage {
	STAGE_NONE = 0,			/* no collection is under way */
	STAGE_CLEAR,
	STAGE_TOP,
	STAGE_FRAMES,
	STAGE_SCRATCH,
	STAGE_WALK,
	STAGE_COMPUTE,
	STAGE_UPDATE_TOP,
	STAGE_UPDATE_FRAMES,
	STAGE_UPDATE_SCRATCH,
	STAGE_UPDATE_HEAP,
	STAGE_SLIDE,
} stage_t;

/*
 * The state of the collection under way, all of it, so that a step resumes
 * after the last unit the step before it did and does none twice.  The
 * working memory is found from the object memory.
 *
 * frames: the frames of the process, taken when the collection begins, so
 *   that every step walks the frames that marking checked; no step is given
 *   others.  A finished collection forgets them.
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
 * cursor: in STAGE_CLEAR the next word of the bitmap to clear and in
 *   STAGE_COMPUTE the next word of the bitmap to count.  In the scratch
 *   stages the block word of the header of the scratch object visited.  In
 *   STAGE_UPDATE_HEAP and STAGE_SLIDE the block word from which the bitmap
 *   is read next, or while an object is visited or moved, its header's.
 * field: the payload index of the object at cursor that a scratch stage
 *   or STAGE_UPDATE_HEAP examines next, NONE while its header is not yet
 *   read.
 * below: while a scratch stage marks from the fields of the object at
 *   cursor, the block word below which lies every scratch object they may
 *   name (mark()).
 * base, pc, bound: the frame whose slots a frames stage visits, the slots
 *   below bound from the stack word base, its root map the one at pc.
 * map_word, slots: the next word of that root map to read, and the slots
 *   of the word read before it not yet visited.
 * prefix: the end of the live prefix in heap words, the first unmarked
 *   word below the original frontier or the original frontier; computing
 *   finds it.
 * move, moved: the slide's move in progress, of the object whose source
 *   header is at cursor: its words, header included, taken from that
 *   header before its first word moves, since its first chunks may
 *   overwrite it; and the words already moved.  No move is in progress
 *   while move is 0.  The destination is the heap's frontier, which the
 *   slide moves past an object only once it has moved its last word.
 */
typedef struct collection collection_t;

struct collection {
	stage_t		stage;
	smlm_frames_t	frames;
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
	uint32_t	below;
	uint32_t	base;
	uint32_t	pc;
	uint32_t	bound;
	uint32_t	map_word;
	uint32_t	slots;
	uint32_t	prefix;
	uint32_t	move;
	uint32_t	moved;
};

/* What a collection leaves when its room is there. */
typedef enum hand_over {
	HANDS_NOTHING = 0,
	HANDS_CREATION,
	HANDS_BUILD,
} hand_over_t;

/*
 * The one pending operation of the process, which owner began: none while
 * owner.kind is PENDING_NONE; a construction, creation, under way; a bulk
 * write, bulk, with a chunk left; or a collection, collection.  A collection
 * whose hands_over is not HANDS_NOTHING carries in creation the figures that
 * its collection point validated, all but their place (at), which the
 * collection's end gives as it makes that construction pending or opens that
 * build.  Being one slot, no two of them are ever under way at once.
 */
typedef struct pending pending_t;

/*
 * The figures of a bulk write that its first chunk took, in bits: its length
 * and where in its source it begins, 0 for a fill.  How far it has come is
 * the build's (smlm_bit_write_t).
 */
typedef struct bulk bulk_t;

struct bulk {
	uint32_t	offset;
	uint32_t	length;
};

struct pending {
	smlm_owner_t	owner;
	hand_over_t	hands_over;
	creation_t	creation;
	collection_t	collection;
	bulk_t		bulk;
#ifdef SMLM_OBJECT_SEED_SOURCE_KEPT
	smlm_bit_source_t source;
#endif
};

/* The kind of the pending operation while none is pending. */
#define	PENDING_NONE	((smlm_pending_kind_t)0)

/*
 * The build that is open, if one is: the figures of the object its seal
 * publishes, validated and placed as a creation's, and the write of its
 * value, whose position is the one record of how far it has come (the
 * object's written stays 0).
 */
typedef struct build build_t;

struct build {
	bool			open;
	creation_t		object;
	smlm_bit_write_t	write;
};

struct smlm_objects {
	uint32_t		*block;
	/* The code and its shape table, set together (use_code()). */
	const smlm_code_t	*code;
	smlm_shapes_t		 shapes;
	space_t			 heap;
	space_t			 scratch;
	uint32_t		 heap_frontier;
	/* The scratch's frontier and room; NULL until bound. */
	smlm_regions_t		*regions;
	pending_t		 pending;
	build_t			 build;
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
 * block from its header on, and the report of it.  Only writable_of() and
 * heap_store_field(), by writable_found(), and, for the update of a
 * collection, collected() make one, and only from the block's spaces; an
 * object of the constant section, which is the code's read-only bytes and
 * not words of the block, has no writable_t.  Every write to a published
 * object, its header included, passes through put_word() with one.
 */
typedef struct writable writable_t;

struct writable {
	uint32_t	*words;
	smlm_object_t	 object;
};

/* Whether bit `bit` of the start map map is set. */
[[gnu::always_inline]] static inline bool
map_has(const uint32_t *map, uint32_t bit)
{
	return ((map[bit / 32] >> bit % 32 & 1) != 0);
}

/*
 * Whether a collection is under way in objects, an object memory or NULL:
 * its pending operation is a collection.  smlm_collection_pending() gives
 * it to the callers that see smlm_objects_t opaque; the interpreter's
 * steps ask it here, inline, at every collection point.
 */
[[gnu::always_inline]] static inline bool
collection_pending(const smlm_objects_t *objects)
{
	return (objects != NULL &&
	    objects->pending.owner.kind == SMLM_PENDING_COLLECTION);
}

/*
 * Whether objects refuses every change but the collector's: true while a
 * collection is under way.  writable_of() and heap_store_field() ask it for
 * every write to an object (only collected() makes a writable_t without it,
 * for the collector); what moves a frontier or a mark asks moves_refused(),
 * which refuses then too.  The seeded fault
 * SMLM_OBJECT_SEED_CHANGE_MID_COLLECTION refuses nothing.
 */
[[gnu::always_inline]] static inline bool
changes_refused(const smlm_objects_t *objects)
{
#ifdef SMLM_OBJECT_SEED_CHANGE_MID_COLLECTION
	(void)objects;
	return (false);
#else
	return (collection_pending(objects));
#endif
}

/*
 * Whether objects refuses a request that would move a frontier or a region
 * mark, or begin an operation that would: true while an operation is
 * pending, whose own steps alone go on, and while a build is open, whose
 * value lies beyond a frontier.  The one test of it: every such request, a
 * creation, a build, a collection, ENTER and LEAVE, asks here first,
 * before any other test and any effect.  It asks nothing of a load, a store
 * or a freeze, which an open build leaves alone.
 */
[[gnu::always_inline]] static inline bool
moves_refused(const smlm_objects_t *objects)
{
	return (objects->pending.owner.kind != PENDING_NONE ||
	    objects->build.open);
}

/*
 * The resolver's legs out of line: a word outside the heap (the scratch, the
 * constant section, or none), and the judgment of an access that reads the
 * object's description (smlm_accepts_described(): a tag, a closure call,
 * the freeze, a kernel's operand).
 */
bool	smlm_resolve_outside_heap(const smlm_objects_t *objects,
    uint32_t word, const smlm_access_t *access, smlm_object_t *object);
bool	smlm_accepts_described(const smlm_objects_t *objects,
    const smlm_access_t *access, const smlm_object_t *object);

/*
 * The field load and store of a word outside the heap, whole and out of
 * line: the LDF and STF steps call them, from a cold leg of their own, for
 * every word the heap's range test (in_heap()) refuses, so that the path of
 * a heap object, heap_load_field() and heap_store_field() below, makes no
 * call, passes no address of its own locals and needs no frame.  They give
 * the answers of load_resolved_field() and store_resolved_field() for any
 * word.
 */
[[gnu::cold]] bool	smlm_load_field_outside_heap(
    const smlm_objects_t *objects, uint32_t word, smlm_shape_id_t shape,
    uint32_t index, uint32_t *value);
[[gnu::cold]] bool	smlm_store_field_outside_heap(smlm_objects_t *objects,
    uint32_t word, smlm_shape_id_t shape, uint32_t index, uint32_t value);

/*
 * Whether block word w of the space s, below end, its frontier, is an
 * object start as the space's start map records, whose payload ends below
 * end; fills the at, shape and size of *found from its header.  The bound
 * holds whatever the start map holds, so no word of the block outside the
 * space is reached.  The seeded fault SMLM_OBJECT_SEED_NO_START_BIT
 * (test/CMakeLists.txt) drops the start-map test, so an interior word
 * passes as a header.
 */
[[gnu::always_inline]] static inline bool
located(const smlm_objects_t *objects, const space_t *s, uint32_t end,
    uint32_t w, smlm_object_t *found)
{
	smlm_header_t header;

#ifndef SMLM_OBJECT_SEED_NO_START_BIT
	if (!map_has(objects->block + s->map_at, w - s->at))
		return (false);
#else
	(void)s;
#endif
	header.raw = objects->block[w];
	if (smlm_header_size(header) > end - w - 1)
		return (false);
	found->at = w;
	found->shape = smlm_header_shape(header);
	found->size = smlm_header_size(header);
	return (true);
}

/*
 * Whether the object found, in a space the access reaches, is one the
 * access accepts.  A load or a store accepts exactly the shape it names,
 * by one compare: its caller passes the shape operand of an admitted
 * instruction, which admission proved a shape of the table of a kind the
 * row accepts (the rule shape_not_accepted), every kind a store row
 * accepts writable and every kind a field row accepts without a count
 * word.  So an object of that shape is of the table, writable for a store
 * and outside the constant section, which holds no writable shape, and a
 * field store never reaches a count word.  An element access describes the
 * shape after this compare (smlm_object_length() and the element load and
 * store), inline from the shape table the object memory holds, and its
 * count word is not an element: the index is bounded by the count.  The
 * owner lookup and the collector read no description either; every other
 * access does.
 */
[[gnu::always_inline]] static inline bool
accepts(const smlm_objects_t *objects, const smlm_access_t *access,
    const smlm_object_t *object)
{
	switch (access->kind) {
	case SMLM_ACCESS_LOAD:
	case SMLM_ACCESS_STORE:
		return (object->shape.raw == access->shape.raw);
	case SMLM_ACCESS_OWNER:
		return (object->shape.raw ==
		    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING ||
		    object->shape.raw == SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING);
	case SMLM_ACCESS_COLLECTOR:
		return (true);
	case SMLM_ACCESS_TAG:
	case SMLM_ACCESS_CALL:
	case SMLM_ACCESS_FREEZE:
	case SMLM_ACCESS_KERNEL:
		return (smlm_accepts_described(objects, access, object));
	}
	return (false);
}

/*
 * The place in the block of a word of the heap below its frontier.  Only
 * in_heap() makes one, so what takes one needs no range test of its own.  It
 * holds until the next allocation or collection.
 */
typedef struct heap_word {
	uint32_t	at;
} heap_word_t;

/*
 * Whether word is an offset of a word of the heap below its frontier, and if
 * so its place in *found: the range test that picks the resolver's heap leg.
 * It reads the frontier from the object memory at every test, so it holds
 * after any allocation or collection.
 */
[[gnu::always_inline]] static inline bool
in_heap(const smlm_objects_t *objects, uint32_t word, heap_word_t *found)
{
	uint32_t w = word / SMLM_IMAGE_WORD_BYTES;

	if (word % SMLM_IMAGE_WORD_BYTES != 0 || w < objects->heap.at ||
	    w >= objects->heap_frontier)
		return (false);
	*found = (heap_word_t){ .at = w };
	return (true);
}

/*
 * The resolver's heap leg: the object whose header is at word, found in the
 * start map, under a shape the access accepts.  in_heap() tested the range of
 * word, once for each access.
 */
[[gnu::always_inline]] static inline bool
resolve_in_heap(const smlm_objects_t *objects, heap_word_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	smlm_object_t found = { .space = SMLM_SPACE_HEAP };

	if (!located(objects, &objects->heap, objects->heap_frontier,
	    word.at, &found) || !accepts(objects, access, &found))
		return (false);
	*object = found;
	return (true);
}

/*
 * The one resolver of every reference word: fills *object and returns true
 * when word names the header of an object below the frontier of a space
 * the access reaches, as that space's start map records, under a shape the
 * access accepts; returns false for anything else (null, an offset that is
 * not a multiple of four, the frame stack, the saved state, a start map,
 * an interior word, storage beyond a frontier, another shape), and the
 * access then faults with Bounds before it has any effect.  object.h's
 * smlm_resolve() is this resolver out of line.  The heap's leg is inline,
 * since nearly every access is of the heap; a word with the image bit lies
 * past every space, the block being smaller than 2^31 bytes, and null,
 * word 0, lies outside the heap, which never holds word 0 (an empty heap
 * at word 0 has its frontier there too), so both take the leg out of line.
 */
[[gnu::always_inline]] static inline bool
resolve_word(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	heap_word_t w;

	if (!in_heap(objects, word, &w))
		return (smlm_resolve_outside_heap(objects, word, access,
		    object));
	return (resolve_in_heap(objects, w, access, object));
}

/* The write token of an object found in the block, not in the image. */
[[gnu::always_inline]] static inline writable_t
writable_found(smlm_objects_t *objects, smlm_object_t found)
{
	return ((writable_t){ .words = objects->block + found.at,
	    .object = found });
}

/*
 * Resolves word for the writing access and fills *object with the words of
 * the object found, or returns false: only an object of the heap or the
 * scratch passes, and none while a collection is under way.  The seeded
 * fault SMLM_OBJECT_SEED_WRITE_IMAGE takes an object of the constant
 * section as the collector would, its word offset in the section read as
 * one in the block.
 */
[[gnu::always_inline]] static inline bool
writable_of(smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, writable_t *object)
{
	smlm_object_t found;
#ifdef SMLM_OBJECT_SEED_WRITE_IMAGE
	smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
#endif

	if (changes_refused(objects))
		return (false);
#ifdef SMLM_OBJECT_SEED_WRITE_IMAGE
	if (word >> SMLM_IMAGE_IMAGE_REFERENCE_BIT != 0 &&
	    resolve_word(objects, word, &any, &found)) {
		*object = writable_found(objects, found);
		return (true);
	}
#endif
	if (!resolve_word(objects, word, access, &found) ||
	    found.space == SMLM_SPACE_IMAGE)
		return (false);
	*object = writable_found(objects, found);
	return (true);
}

/* Writes value to word at of the object, its header word 0. */
[[gnu::always_inline]] static inline void
put_word(writable_t object, uint32_t at, uint32_t value)
{
	object.words[at] = value;
}

/*
 * Payload word index of an object the resolver found, below its size: the
 * resolver kept a payload of the block below its space's frontier, and
 * admission found each object of the section whole in it.
 */
[[gnu::always_inline]] static inline uint32_t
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
 * The bytes of a byte or bit string as a window load reads them: bytes, its
 * payload from the word after its count word, and bits, its extent in bits,
 * the count of a bit string and eight times that of a byte string.  The
 * object's size is the one its count gives (creation derives it, admission
 * checks it of every constant), so every byte that holds a bit below bits
 * lies in the payload.
 */
typedef struct extent extent_t;

struct extent {
	const uint8_t	*bytes;
	uint64_t	 bits;
};

/*
 * The owner lookup gives a heap or scratch string's bytes as they lie in
 * its words, and a string's byte i is byte i % 4 of its payload word from
 * the low end, as the constant section's little-endian words hold it: so
 * payload byte i lies at memory byte i on a little-endian core alone.
 */
static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
    "the owner lookup reads a payload word's bytes in memory order");

/*
 * The owner lookup of a view: resolves word for SMLM_ACCESS_OWNER and fills
 * *extent with the bytes and the extent of the byte or bit string it names,
 * in the block or in the constant section; returns false, giving nothing,
 * for any word the resolver refuses (null, a value still being built
 * beyond its frontier, an object of another shape, a word that names no
 * object of this object memory).  A string's payload holds its count word
 * whatever its count, so the count is read inside the object.
 */
[[gnu::always_inline]] static inline bool
owner_extent(const smlm_objects_t *objects, uint32_t word, extent_t *extent)
{
	enum { BYTES_AT = SMLM_IMAGE_OBJECT_HEADER_WORDS +
	    SMLM_IMAGE_COUNT_WORD + 1 };
	smlm_access_t access = { .kind = SMLM_ACCESS_OWNER };
	smlm_object_t o;
	uint64_t count;

	if (!resolve_word(objects, word, &access, &o))
		return (false);
	count = payload_word(objects, &o, SMLM_IMAGE_COUNT_WORD);
	extent->bits = o.shape.raw == SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING ?
	    8 * count : count;
	extent->bytes = o.space == SMLM_SPACE_IMAGE ?
	    smlm_code_constants(objects->code).bytes +
	    ((size_t)o.at + BYTES_AT) * SMLM_IMAGE_WORD_BYTES :
	    (const uint8_t *)(objects->block + o.at + BYTES_AT);
	return (true);
}

/*
 * Reads payload word index of an object the resolver found into *value;
 * false, reading nothing, when index is not below the object's size.  The
 * seeded fault SMLM_OBJECT_SEED_NO_LOAD_BOUND (test/CMakeLists.txt) drops
 * that bound.
 */
[[gnu::always_inline]] static inline bool
load_field(const smlm_objects_t *objects, const smlm_object_t *object,
    uint32_t index, uint32_t *value)
{
#ifndef SMLM_OBJECT_SEED_NO_LOAD_BOUND
	if (index >= object->size)
		return (false);
#endif
	*value = payload_word(objects, object, index);
	return (true);
}

/*
 * Resolves word for the access and reads payload word index of the object into
 * *value; returns false, reading nothing, when the resolver refuses the word
 * or index is not below the object's size.  For a LOAD the caller passes the
 * shape operand of an admitted LDF (accepts()).  heap_load_field() and
 * smlm_load_field_outside_heap() are this load, each for its words.
 */
[[gnu::always_inline]] static inline bool
load_resolved_field(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, uint32_t index, uint32_t *value)
{
	smlm_object_t o;

	return (resolve_word(objects, word, access, &o) &&
	    load_field(objects, &o, index, value));
}

/*
 * What the heap leg of a field load or store answers: done; refused, with
 * nothing read or written; or, for a word in_heap() refuses, outside, with
 * nothing done, the access being smlm_load_field_outside_heap()'s or
 * smlm_store_field_outside_heap()'s.
 */
typedef enum heap_field : unsigned char {
	HEAP_FIELD_DONE,
	HEAP_FIELD_REFUSED,
	HEAP_FIELD_OUTSIDE,
} heap_field_t;

/*
 * The field load of an admitted LDF by the resolver's heap leg alone, all
 * inline, with no call: load_resolved_field() for a LOAD of the shape.
 * *value, which the step points at its destination slot, is written only
 * when the load is done.
 */
[[gnu::always_inline]] static inline heap_field_t
heap_load_field(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, uint32_t *value)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD, .shape = shape };
	heap_word_t w;
	smlm_object_t o;

	if (!in_heap(objects, word, &w))
		return (HEAP_FIELD_OUTSIDE);
	return (resolve_in_heap(objects, w, &access, &o) &&
	    load_field(objects, &o, index, value) ? HEAP_FIELD_DONE :
	    HEAP_FIELD_REFUSED);
}

/*
 * Resolves word for a store to the shape and writes value to payload word
 * index of the object; returns false, writing nothing, when the resolver
 * refuses the word or index is not below the object's size.  The caller
 * passes a shape a field store row accepts, the shape operand of an
 * admitted STF: such a shape is of the table, writable and without a count
 * word (accepts()), so the word written is a field of a mutable object.
 * Given any other shape, an object of it would be written as one.
 * smlm_store_field_outside_heap() is this store out of line and
 * heap_store_field() the heap leg's.
 */
[[gnu::always_inline]] static inline bool
store_resolved_field(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, uint32_t value)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_STORE, .shape = shape };
	writable_t w;

	if (!writable_of(objects, word, &access, &w) || index >= w.object.size)
		return (false);
	put_word(w, SMLM_IMAGE_OBJECT_HEADER_WORDS + index, value);
	return (true);
}

/*
 * The field store of an admitted STF by the resolver's heap leg alone, all
 * inline, with no call: store_resolved_field() of the shape.  Like it, it
 * refuses every store while a collection is under way; the seeded fault
 * SMLM_OBJECT_SEED_STORE_MID_COLLECTION (test/CMakeLists.txt) does not.
 */
[[gnu::always_inline]] static inline heap_field_t
heap_store_field(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, uint32_t value)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_STORE, .shape = shape };
	heap_word_t w;
	smlm_object_t o;

	if (!in_heap(objects, word, &w))
		return (HEAP_FIELD_OUTSIDE);
#ifndef SMLM_OBJECT_SEED_STORE_MID_COLLECTION
	if (changes_refused(objects))
		return (HEAP_FIELD_REFUSED);
#endif
	if (!resolve_in_heap(objects, w, &access, &o) || index >= o.size)
		return (HEAP_FIELD_REFUSED);
	put_word(writable_found(objects, o),
	    SMLM_IMAGE_OBJECT_HEADER_WORDS + index, value);
	return (HEAP_FIELD_DONE);
}

#endif /* !SMLM_OBJECT_ACCESS_H */
