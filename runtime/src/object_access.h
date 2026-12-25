/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory's own header: its layout, where smlm_objects_t is
 * complete, and its one access funnel, the resolver, with the writing
 * funnel and the field load and store built on it.  The interpreter's
 * steps inline the resolver's leg for the near spaces, the heap and the
 * constant section, which nearly every access takes; the other leg stays
 * out of line in object.c, and object.h exports the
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
#include "bound.h"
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
 * A space as the resolver reads it: used words from words on, which hold
 * whole objects one after another, and its start map, whose bit i is that
 * of word i.  first is the word offset that a reference word gives the first
 * of them, the image bit included, so one subtraction places a reference
 * word in the space.  The steps reach the near spaces inline: the heap,
 * whose used words end at its frontier, the one record of it; and the
 * constant section.
 */
typedef struct reach reach_t;

struct reach {
	const uint32_t	*words;
	const uint32_t	*map;
	uint32_t	 first;
	uint32_t	 used;
};

/* The near spaces, each by the image bit of the words that name it. */
enum { NEAR_HEAP = 0, NEAR_IMAGE = 1, NEAR_SPACES };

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
 * write, bulk, with a chunk left; the walk of a message, message for one that
 * is packed and received for one that is decoded, with a step left; or a
 * collection, collection, in the same bytes.  A collection whose hands_over is
 * not HANDS_NOTHING carries in creation the figures that its collection point
 * validated, all but their place (at), which the collection's end gives as it
 * makes that construction pending or opens that build.  Being one slot, no two
 * of them are ever under way at once.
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
	union {
		collection_t		collection;
		smlm_message_place_t	message;
		smlm_decode_place_t	received;
	};
	bulk_t		bulk;
};

static_assert(sizeof(smlm_message_place_t) <= sizeof(collection_t) &&
    sizeof(smlm_decode_place_t) <= sizeof(collection_t),
    "the walk of a message takes no memory of its own");

/* The kind of the pending operation while none is pending. */
#define	PENDING_NONE	((smlm_pending_kind_t)0)

/*
 * The destination of an append: the place of its writer's scope among the
 * marks, and the count that the writer had, behind which the value begins.
 */
typedef struct append append_t;

struct append {
	uint32_t	mark;
	uint32_t	begin;
};

/*
 * The build that is open, if one is: the figures of the object its seal
 * publishes, validated and placed as a creation's, and the write of its
 * value, whose position is the one record of how far it has come (the
 * object's written stays 0).
 */
typedef struct build build_t;

struct build {
	bool			open;
	/* An append to a writer, or else a build of object. */
	bool			appends;
	union {
		creation_t	object;
		append_t	append;
	};
	smlm_bit_write_t	write;
};

struct smlm_objects {
	/* First, where a step reads them at the least offsets. */
	reach_t			 near[NEAR_SPACES];
	/* The words of near[NEAR_HEAP], for the heap stores to write. */
	uint32_t		*heap_words;
	uint32_t		*block;
	/* The code and its shape table, set together (use_code()). */
	const smlm_code_t	*code;
	smlm_shapes_t		 shapes;
	space_t			 heap;
	space_t			 scratch;
	/* The scratch's frontier and room; NULL until bound. */
	smlm_regions_t		*regions;
	pending_t		 pending;
	build_t			 build;
	/* The rows of its devices, in the order of the words that name them. */
	const smlm_held_t	*devices;
	/* The collector's working memory (smlm_block_layout_t). */
	uint32_t		 mark_at;
	uint32_t		 blocks_at;
	uint32_t		 mark_stack_at;
	uint32_t		 mark_stack_entries;
	bool			 collect_always;
	smlm_collections_t	 collections;
	/* The number that the next writer to be opened takes. */
	uint64_t		 openings;
#ifdef SMLM_STRESS_COLLECT
	/* The lowest place of the heap, and the words it may lie above it. */
	uint32_t		 heap_lowest;
	uint32_t		 heap_shift;
#endif
};

/*
 * An object a write may change: one the resolver found below the frontier
 * of the heap or the scratch, for a writing access, as the words of the
 * block from its header on, and the report of it.  Only writable_of() and
 * the heap stores, heap_store_fields() and heap_store_element(), by
 * writable_placed(), and, for the update of a
 * collection, collected() make one, and only from the block's spaces; an
 * object of the constant section, which is the code's read-only bytes and
 * not words of the block, has no writable_t.  Every write to a published
 * object, its header included, passes through put_word() or, for a packed
 * element, put_packed() with one.
 */
typedef struct writable writable_t;

struct writable {
	uint32_t	*words;
	smlm_object_t	 object;
};

/*
 * Whether bit `bit` of the start map map is set.  The word turns right by the
 * bit's place in it, which a core takes from the low bits of `bit` itself.
 */
[[gnu::always_inline]] static inline bool
map_has(const uint32_t *map, uint32_t bit)
{
	return ((__builtin_rotateright32(map[bit / 32], bit) & 1) != 0);
}

/* The frontier of the heap, in words of the block. */
[[gnu::always_inline]] static inline uint32_t
heap_frontier(const smlm_objects_t *objects)
{
	return (objects->heap.at + objects->near[NEAR_HEAP].used);
}

/* Moves the frontier of the heap to word end of the block. */
[[gnu::always_inline]] static inline void
move_heap_frontier(smlm_objects_t *objects, uint32_t end)
{
	objects->near[NEAR_HEAP].used = end - objects->heap.at;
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
 * collection is under way.  writable_of() and the heap stores ask it for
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
 * creation, a build, a collection, ENTER and LEAVE, and every request on a
 * writer but the reading of its count, asks here first,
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
 * The resolver's legs out of line: a word outside the near spaces (one of the
 * scratch, one of a constant section at an odd address, or none), and the
 * judgment of an access that reads the object's description
 * (smlm_accepts_described(): a tag, a closure call, the freeze, a kernel's
 * operand).
 */
bool	smlm_resolve_far(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object);
bool	smlm_accepts_described(const smlm_objects_t *objects,
    const smlm_access_t *access, const smlm_object_t *object);

/*
 * The neighboring payload words that a field step moves: count of them from
 * word index on, 1 for LDF and STF and as many as its row's value operand
 * spans for the others.  Every one is moved, or none, on one judgment of the
 * object.
 */
typedef struct smlm_field_run smlm_field_run_t;

struct smlm_field_run {
	uint32_t	index;
	uint32_t	count;
};

/*
 * The field load of a word outside the near spaces and the field store of one
 * outside the heap, whole and out of line: the field steps call them,
 * from a cold leg of their own, for every word whose range test (placed_in())
 * fails, so that the path of a near object, near_load_fields() and
 * heap_store_fields() below, makes no call, passes no address of its own locals
 * and needs no frame.  For the fields of an admitted step they give the
 * answers of load_resolved_fields() and store_resolved_fields() for any word.
 */
[[gnu::cold]] bool	smlm_load_fields_far(const smlm_objects_t *objects,
    uint32_t word, smlm_shape_id_t shape, smlm_field_run_t run,
    uint32_t *values);
[[gnu::cold]] bool	smlm_store_fields_far(smlm_objects_t *objects,
    uint32_t word, smlm_shape_id_t shape, smlm_field_run_t run,
    const uint32_t *values);

/*
 * Whether the object found, in a space the access reaches, is one the
 * access accepts.  A load or a store accepts exactly the shape it names,
 * by one compare: its caller passes the shape operand of an admitted
 * instruction, which admission proved a shape of the table of a kind the
 * row accepts (the rule shape_not_accepted), every kind a store row
 * accepts writable and every kind a field row accepts without a count
 * word.  So an object of that shape is of the table, writable for a store
 * and outside the constant section, which holds no writable shape, and a
 * field store never reaches a count word.  An element access reads its
 * shape's element from the shape table and never the count word: the index is
 * bounded by the count (holds_element()).  The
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
		    object->shape.raw == SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING ||
		    object->shape.raw ==
		    SMLM_IMAGE_BUILTIN_SHAPE_LOAN_DESCRIPTOR);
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
 * Whether the access may reach the image: only those named here, which
 * write nothing there.
 */
[[gnu::always_inline]] static inline bool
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

/*
 * The place of a reference word in a space: a word of it below its end.  Only
 * placed_in() makes one, so what takes one needs no range test of its own.  It
 * holds until the next allocation or collection.
 */
typedef struct place {
	const reach_t	*in;
	uint32_t	 at;
} place_t;

/*
 * Whether word is an offset of a used word of the space in, and if so its
 * place in *found: one compare.  The division is a rotation, which takes the
 * two bits of an offset that is no multiple of four to the top, where they
 * leave a word past the end of every space, as a word before the first does by
 * wrapping: a space of the block ends below word 2^29, since the block is
 * smaller than that (smlm_objects_init()), and the constant section has fewer
 * than 2^29 words after its first, 2^29, which is the image bit.  So a word with
 * the image bit lies past the heap's end too.  used is read at every test, so
 * it holds after any allocation or collection.  The seeded fault SMLM_OBJECT_SEED_RANGE_ONE_PAST
 * takes the word at the end for one below it.
 */
[[gnu::always_inline]] static inline bool
placed_in(const reach_t *in, uint32_t word, place_t *found)
{
	static_assert(SMLM_IMAGE_WORD_BYTES == 4 &&
	    SMLM_IMAGE_IMAGE_REFERENCE_BIT == 31 &&
	    SMLM_IMAGE_MAX_CONSTANT_BYTES < UINT32_C(1) << 31,
	    "a word offset is below 2^29 and the two bits below it are free");
	const uint32_t at = (word >> 2 | word << 30) - in->first;

#ifndef SMLM_OBJECT_SEED_RANGE_ONE_PAST
	if (at >= in->used)
#else
	if (at > in->used)
#endif
		return (false);
	*found = (place_t){ .in = in, .at = at };
	return (true);
}

/* placed_in() the near space that the image bit of word selects. */
[[gnu::always_inline]] static inline bool
placed_near(const smlm_objects_t *objects, uint32_t word, place_t *found)
{
	return (placed_in(&objects->near[word >> SMLM_IMAGE_IMAGE_REFERENCE_BIT],
	    word, found));
}

/*
 * Whether an object starts at the place, by the space's start map.  Only the
 * runtime writes the map: a bit of a used word is set at a header that a
 * creation, a batch, a seal or a collection wrote, or that admission found,
 * and clear at every other word.  So the word there is a genuine header, its
 * shape one of the table or a string's, and its payload, of the size that the
 * shape and the count give, lies in the used words.  The seeded fault
 * SMLM_OBJECT_SEED_NO_START_BIT (test/CMakeLists.txt) drops this test, so an
 * interior word passes as a header.
 */
[[gnu::always_inline]] static inline bool
starts(place_t place)
{
#ifndef SMLM_OBJECT_SEED_NO_START_BIT
	return (map_has(place.in->map, place.at));
#else
	(void)place;
	return (true);
#endif
}

/* The header of the object at the place, which starts() passed. */
[[gnu::always_inline]] static inline smlm_header_t
header_at(place_t place)
{
	return ((smlm_header_t){ .raw = place.in->words[place.at] });
}

/*
 * The object of space at the place, under a shape the access accepts, in
 * *object; false, giving nothing, where none starts there.  The bound on its
 * size holds whatever the start map holds, so no word outside the space is
 * reached through the object.
 */
[[gnu::always_inline]] static inline bool
resolve_placed(const smlm_objects_t *objects, place_t place,
    smlm_space_kind_t space, const smlm_access_t *access,
    smlm_object_t *object)
{
	smlm_header_t header;
	smlm_object_t found;

	if (!starts(place))
		return (false);
	header = header_at(place);
	found = (smlm_object_t){ .space = space,
	    .at = space == SMLM_SPACE_IMAGE ? place.at :
	    place.in->first + place.at,
	    .shape = smlm_header_shape(header),
	    .size = smlm_header_size(header) };
	if (found.size > place.in->used - place.at - 1 ||
	    !accepts(objects, access, &found))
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
 * smlm_resolve() is this resolver out of line.  The leg of the near spaces is
 * inline, since nearly every access is of them.  Null, word 0, lies outside
 * the heap, which never holds word 0 (an empty heap at word 0 has its frontier
 * there too), so it takes the leg out of line, as a word of the scratch does.
 */
[[gnu::always_inline]] static inline bool
resolve_word(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	const bool image = word >> SMLM_IMAGE_IMAGE_REFERENCE_BIT != 0;
	place_t place;

	if (image && !reaches_image(access))
		return (false);
	if (!placed_near(objects, word, &place))
		return (smlm_resolve_far(objects, word, access, object));
	return (resolve_placed(objects, place, image ? SMLM_SPACE_IMAGE :
	    SMLM_SPACE_HEAP, access, object));
}

/* The write token of an object found in the block, not in the image. */
[[gnu::always_inline]] static inline writable_t
writable_found(smlm_objects_t *objects, smlm_object_t found)
{
	return ((writable_t){ .words = objects->block + found.at,
	    .object = found });
}

/*
 * writable_found() of the object of size at a place in the heap: the place gives
 * its words at once.
 */
[[gnu::always_inline]] static inline writable_t
writable_placed(const smlm_objects_t *objects, place_t place,
    smlm_shape_id_t shape, uint32_t size)
{
	return ((writable_t){ .words = objects->heap_words + place.at,
	    .object = { .space = SMLM_SPACE_HEAP,
	    .at = objects->heap.at + place.at, .shape = shape, .size = size } });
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
 * Writes values to the words of run of the object's payload, one after another.
 */
[[gnu::always_inline]] static inline void
put_words(writable_t object, smlm_field_run_t run, const uint32_t *values)
{
	for (uint32_t i = 0; i < run.count; i++)
		put_word(object, SMLM_IMAGE_OBJECT_HEADER_WORDS + run.index + i,
		    values[i]);
}

/*
 * The payload of an object: its bytes, its size in words and whether the bytes
 * lie at a word's address, as they do in the block and in the near spaces.
 */
typedef struct payload payload_t;

struct payload {
	const uint8_t	*bytes;
	uint32_t	 size;
	bool		 aligned;
};

/*
 * The payload of an object the resolver found: the resolver kept a payload of
 * the block below its space's frontier, and admission found each object of the
 * section whole in it.
 */
[[gnu::always_inline]] static inline payload_t
payload_of(const smlm_objects_t *objects, const smlm_object_t *object)
{
	const size_t at = (size_t)object->at + SMLM_IMAGE_OBJECT_HEADER_WORDS;

	if (object->space == SMLM_SPACE_IMAGE)
		return ((payload_t){ .size = object->size,
		    .bytes = smlm_code_constants(objects->code).bytes +
		    at * SMLM_IMAGE_WORD_BYTES });
	return ((payload_t){ .size = object->size, .aligned = true,
	    .bytes = (const uint8_t *)(objects->block + at) });
}

/* Word index of the payload, below its size. */
[[gnu::always_inline]] static inline uint32_t
payload_at(payload_t payload, uint32_t index)
{
	const uint8_t *at = payload.bytes +
	    (size_t)index * SMLM_IMAGE_WORD_BYTES;

	return (payload.aligned ? *(const uint32_t *)(const void *)at :
	    smlm_load_le(at, SMLM_IMAGE_WORD_BYTES));
}

/* Payload word index of an object the resolver found, below its size. */
[[gnu::always_inline]] static inline uint32_t
payload_word(const smlm_objects_t *objects, const smlm_object_t *object,
    uint32_t index)
{
	return (payload_at(payload_of(objects, object), index));
}

/*
 * The byte of a payload where what its count word counts starts: a string's
 * bytes or bits, or packed elements.
 */
enum { PACKED_AT = (SMLM_IMAGE_COUNT_WORD + 1) * SMLM_IMAGE_WORD_BYTES };

/*
 * The bytes of an owner as a window load reads them, with its extent in bits.
 * Of a byte or bit string they are its payload from the word after its count
 * word, and the extent is the count of a bit string and eight times that of a
 * byte string.  Its size is the one its count gives (creation derives it,
 * admission checks it of every constant), so every byte that holds a bit below
 * bits lies in the payload.  Of a loan they are what the driver lent, where
 * the driver keeps it, at any address.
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
 * in the block or in the constant section, or of what is lent under the loan
 * descriptor it names; returns false, giving nothing,
 * for any word the resolver refuses (null, a value still being built
 * beyond its frontier, an object of another shape, a word that names no
 * object of this object memory).  A string's payload holds its count word
 * whatever its count, so the count is read inside the object.  The place of the
 * payload is decided once, for the count and the bytes after it.  A loan
 * descriptor lies below the frontier only while its scope is open, and nothing
 * but the opening writes one: so the word in it names a device of the process,
 * whose row says what is lent now, and neither needs a test.  The seeded fault
 * SMLM_OBJECT_SEED_LENT_BY_FIRST takes the row of the first device.
 */
[[gnu::always_inline]] static inline bool
owner_extent(const smlm_objects_t *objects, uint32_t word, extent_t *extent)
{
	/* Static, so no copy of it is built in the frame for each load. */
	static const smlm_access_t access = { .kind = SMLM_ACCESS_OWNER };
	const smlm_lent_t *lent;
	smlm_object_t o;
	payload_t payload;
	uint64_t count;

	if (!resolve_word(objects, word, &access, &o))
		return (false);
	payload = payload_of(objects, &o);
	count = payload_at(payload, SMLM_IMAGE_COUNT_WORD);
	extent->bytes = payload.bytes + PACKED_AT;
	/* The strings first: most loads are of these. */
	if (o.shape.raw == SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING) {
		extent->bits = 8 * count;
		return (true);
	}
	extent->bits = count;
	if (__builtin_expect(o.shape.raw ==
	    SMLM_IMAGE_BUILTIN_SHAPE_LOAN_DESCRIPTOR, 0)) {
#ifdef SMLM_OBJECT_SEED_LENT_BY_FIRST
		count = 0;
#endif
		lent = &objects->devices[count].lent;
		*extent = (extent_t){ .bytes = lent->bytes,
		    .bits = 8 * (uint64_t)lent->length };
	}
	return (true);
}

/*
 * Whether every word of run lies in an object of size payload words.  The two
 * are compared apart, so no sum of an index wraps.
 */
[[gnu::always_inline]] static inline bool
holds_run(uint32_t size, smlm_field_run_t run)
{
	return (run.count <= size && run.index <= size - run.count);
}

/*
 * Resolves word for the access and reads the words of run of the object into
 * values; returns false, reading nothing, when the resolver refuses the word
 * or the run does not lie in the object's payload, a bound that the seeded
 * fault SMLM_OBJECT_SEED_NO_LOAD_BOUND (test/CMakeLists.txt) drops.  For a
 * LOAD the caller passes the shape operand of an admitted field load
 * (accepts()).
 * near_load_fields() and smlm_load_fields_far() are this load, each for its
 * words.
 */
[[gnu::always_inline]] static inline bool
load_resolved_fields(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_field_run_t run, uint32_t *values)
{
	smlm_object_t o;

	if (!resolve_word(objects, word, access, &o))
		return (false);
#ifndef SMLM_OBJECT_SEED_NO_LOAD_BOUND
	if (!holds_run(o.size, run))
		return (false);
#endif
	for (uint32_t i = 0; i < run.count; i++)
		values[i] = payload_word(objects, &o, run.index + i);
	return (true);
}

/*
 * What the inline leg of an access answers: done; refused, with nothing read
 * or written; or, for a word outside the spaces of the leg, far, with nothing
 * done, the access being that of the function out of line, such as
 * smlm_load_fields_far().
 */
typedef enum near_field : unsigned char {
	NEAR_DONE,
	NEAR_REFUSED,
	NEAR_FAR,
} near_field_t;

/*
 * Whether the object at the place is one of exactly shape, the shape operand
 * of an admitted field or element access: the one test that a field access
 * makes of an object.  Its words lie in the payload then, with no test of the
 * object's size: a field row accepts only kinds of a fixed payload, admission
 * refuses a step any of whose words is not below the shape's slots (the rule
 * field_outside_shape), and every object of such a shape has a payload of
 * exactly those slots, as each way to make one writes it: a creation and a
 * batch derive the size from the shape, admission refuses a constant of
 * another size, the freeze takes arrays alone, and a collection moves a header
 * as it is.  No instruction writes a header.  The top bit of every header is
 * clear, by header_of() and by admission of a constant's, so the bits above the
 * size are the shape ID with no mask.  The seeded fault
 * SMLM_OBJECT_SEED_ANY_SHAPE takes an object of any shape.
 */
[[gnu::always_inline]] static inline bool
holds_shape(place_t place, smlm_shape_id_t shape)
{
#ifdef SMLM_OBJECT_SEED_ANY_SHAPE
	(void)shape;
	return (starts(place));
#else
	static_assert(SMLM_IMAGE_OBJECT_HEADER_CLEAR_BIT == 31,
	    "only the clear bit lies above the shape ID");

	return (starts(place) && header_at(place).raw >>
	    SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT == shape.raw);
#endif
}

/*
 * The field load of an admitted step of a word at the place: one judgment of
 * the object, then the words of the run, one after another as put_words() moves
 * them.
 */
[[gnu::always_inline]] static inline bool
load_placed_fields(place_t place, smlm_shape_id_t shape, smlm_field_run_t run,
    uint32_t *values)
{
	const uint32_t *words;

	if (!holds_shape(place, shape))
		return (false);
	words = place.in->words + place.at + SMLM_IMAGE_OBJECT_HEADER_WORDS +
	    run.index;
	for (uint32_t i = 0; i < run.count; i++)
		values[i] = words[i];
	return (true);
}

/*
 * The field load of an admitted step by the resolver's near leg alone, all
 * inline, with no call: load_resolved_fields() for a LOAD of the shape, whose
 * run admission proved fields of it (holds_shape()).  values, which the step
 * points at its destination slots, is written only when the load is done.
 */
[[gnu::always_inline]] static inline near_field_t
near_load_fields(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_field_run_t run, uint32_t *values)
{
	place_t place;

	if (!placed_near(objects, word, &place))
		return (NEAR_FAR);
	return (load_placed_fields(place, shape, run, values) ? NEAR_DONE :
	    NEAR_REFUSED);
}

/*
 * Resolves word for a store to the shape and writes values to the words of run
 * of the object; returns false, writing nothing, when the resolver
 * refuses the word or the run does not lie in the object's payload.  The caller
 * passes a shape a field store row accepts, the shape operand of an
 * admitted field store: such a shape is of the table, writable and without a
 * count word (accepts()), so each word written is a field of a mutable object.
 * Given any other shape, an object of it would be written as one.
 * smlm_store_fields_far() is this store out of line and
 * heap_store_fields() the heap leg's.
 */
[[gnu::always_inline]] static inline bool
store_resolved_fields(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_field_run_t run, const uint32_t *values)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_STORE, .shape = shape };
	writable_t w;

	if (!writable_of(objects, word, &access, &w) ||
	    !holds_run(w.object.size, run))
		return (false);
	put_words(w, run, values);
	return (true);
}

/*
 * The cell of the shape that an admitted step writes, by the heap's leg alone,
 * all inline, with no call: writable_of() of the shape.  *cell is given only
 * where the answer is done.  It refuses every cell while
 * a collection is under way; the seeded fault
 * SMLM_OBJECT_SEED_STORE_MID_COLLECTION (test/CMakeLists.txt) does not.  A word
 * with the image bit lies outside the heap.
 */
[[gnu::always_inline]] static inline near_field_t
heap_cell(const smlm_objects_t *objects, uint32_t word, smlm_shape_id_t shape,
    writable_t *cell)
{
	place_t place;

	if (!placed_in(&objects->near[NEAR_HEAP], word, &place))
		return (NEAR_FAR);
#ifndef SMLM_OBJECT_SEED_STORE_MID_COLLECTION
	if (changes_refused(objects))
		return (NEAR_REFUSED);
#endif
	if (!holds_shape(place, shape))
		return (NEAR_REFUSED);
	*cell = writable_placed(objects, place, shape,
	    smlm_header_size(header_at(place)));
	return (NEAR_DONE);
}

/*
 * The field store of an admitted step by the heap's leg alone, as heap_cell()
 * is: store_resolved_fields() of the shape, whose run admission proved fields
 * of it (holds_shape()).
 */
[[gnu::always_inline]] static inline near_field_t
heap_store_fields(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_field_run_t run, const uint32_t *values)
{
	writable_t cell;
	const near_field_t found = heap_cell(objects, word, shape, &cell);

	if (found == NEAR_DONE)
		put_words(cell, run, values);
	return (found);
}

/*
 * A packed element lies inside one payload word, since its width divides a
 * word's bytes, and element 0 is at the low end of the first word: at the byte
 * its index times its width gives, on a little-endian core.
 */
static_assert(SMLM_IMAGE_MAX_PACKED_WIDTH <= 2,
    "a packed width of 3 bytes would cross a payload word");

/*
 * Whether index, read unsigned, is below the count of the elements of form
 * that the payload holds: the word of the count, which an array or vector of
 * packed elements, or of elements of no slot, has whatever its count; else the
 * size over the slots of an element.  There the index is compared with the size
 * first, so its product, of a size below 2^16 and at most
 * SMLM_IMAGE_ELEMENT_WORDS slots, does not wrap.  Below the count the element
 * lies inside the payload, since every object's size is the one its count
 * gives: a creation derives the size from the count, admission refuses a
 * constant whose size is another, no store writes a count word and the freeze
 * keeps the size.  A form that is a constant of the build has its quotient
 * compared, a shift where the slots are one or two; a form read at run time has
 * the product, since a division costs more.  The seeded fault
 * SMLM_OBJECT_SEED_NO_ELEMENT_BOUND (test/CMakeLists.txt) drops the test.
 */
[[gnu::always_inline]] static inline bool
holds_element(payload_t payload, smlm_element_form_t form, uint32_t index)
{
#ifdef SMLM_OBJECT_SEED_NO_ELEMENT_BOUND
	(void)payload;
	(void)form;
	(void)index;
	return (true);
#else
	if (form.width > 0 || form.slots == 0)
		return (index < payload_at(payload, SMLM_IMAGE_COUNT_WORD));
	if (__builtin_constant_p(form.slots))
		return (index < payload.size / form.slots);
	return (index < payload.size && (form.slots == 1 ||
	    index * form.slots + form.slots <= payload.size));
#endif
}

/*
 * Reads element index of the payload of an object whose shape's element form
 * is, into value: the words of its run, or a packed element's bytes
 * zero-extended into one, or nothing for an element of no slot.  False, reading
 * nothing, when the payload holds no such element.  The seeded faults
 * SMLM_OBJECT_SEED_NARROW_ELEMENT and SMLM_OBJECT_SEED_SIGNED_ELEMENT treat a
 * two-byte element as one byte and extend a byte's sign.
 */
[[gnu::always_inline]] static inline bool
load_element(payload_t payload, smlm_element_form_t form, uint32_t index,
    uint32_t *value)
{
	const uint8_t *packed = payload.bytes + PACKED_AT;

#ifdef SMLM_OBJECT_SEED_NARROW_ELEMENT
	form.width = form.width > 0 ? 1 : 0;
#endif
	if (!holds_element(payload, form, index))
		return (false);
	if (form.width > 0) {
#ifdef SMLM_OBJECT_SEED_SIGNED_ELEMENT
		if (form.width == 1) {
			*value = (uint32_t)(int32_t)(int8_t)packed[index];
			return (true);
		}
#endif
		*value = form.width == 1 ? packed[index] :
		    smlm_load_le(packed + (size_t)index * 2, 2);
		return (true);
	}
	/*
	 * Most runs are of one word, which needs no loop, nor do two words where
	 * the build knows that there are two: the test would cost the others.
	 */
	if (form.slots == 1) {
		*value = payload_at(payload, index);
		return (true);
	}
	if (__builtin_constant_p(form.slots) && form.slots == 2) {
		value[0] = payload_at(payload, index * 2);
		value[1] = payload_at(payload, index * 2 + 1);
		return (true);
	}
#pragma clang loop vectorize(disable) unroll(disable)
	for (uint32_t i = 0; i < form.slots; i++)
		value[i] = payload_at(payload, index * form.slots + i);
	return (true);
}

/*
 * Writes the low width bytes of value to packed element index of the object,
 * whose payload holds that element.
 */
[[gnu::always_inline]] static inline void
put_packed(writable_t object, uint32_t width, uint32_t index, uint32_t value)
{
	uint8_t *packed = (uint8_t *)(object.words +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS) + PACKED_AT;
	const uint16_t half = (uint16_t)value;

	if (width == 1)
		packed[index] = (uint8_t)value;
	else
		__builtin_memcpy(packed + (size_t)index * 2, &half,
		    sizeof(half));
}

/*
 * The store that load_element() is the load of: value's words, or of a packed
 * element the low bytes of its one word, become element index of an object of
 * a writable shape.
 */
[[gnu::always_inline]] static inline bool
store_element(writable_t object, smlm_element_form_t form, uint32_t index,
    const uint32_t *value)
{
	const payload_t payload = { .size = object.object.size, .aligned = true,
	    .bytes = (const uint8_t *)(object.words +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS) };

#ifdef SMLM_OBJECT_SEED_NARROW_ELEMENT
	form.width = form.width > 0 ? 1 : 0;
#endif
	if (!holds_element(payload, form, index))
		return (false);
	if (form.width > 0) {
		put_packed(object, form.width, index, *value);
		return (true);
	}
	if (form.slots == 1) {
		put_word(object, SMLM_IMAGE_OBJECT_HEADER_WORDS + index, *value);
		return (true);
	}
	if (__builtin_constant_p(form.slots) && form.slots == 2) {
		put_word(object, SMLM_IMAGE_OBJECT_HEADER_WORDS + index * 2,
		    value[0]);
		put_word(object, SMLM_IMAGE_OBJECT_HEADER_WORDS + index * 2 + 1,
		    value[1]);
		return (true);
	}
#pragma clang loop vectorize(disable) unroll(disable)
	for (uint32_t i = 0; i < form.slots; i++)
		put_word(object, SMLM_IMAGE_OBJECT_HEADER_WORDS +
		    index * form.slots + i, value[i]);
	return (true);
}

/*
 * The element load of an admitted LDE by the resolver's near leg alone, all
 * inline, with no call, form being the element of the shape.  The place holds
 * an object of exactly the shape, whose size its header gives (starts()).
 * value may hold the slots that word and index came from.  The seeded fault
 * SMLM_OBJECT_SEED_ELEMENT_ANY_SHAPE takes an object of any shape.
 */
[[gnu::always_inline]] static inline near_field_t
near_load_element(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_element_form_t form, uint32_t index,
    uint32_t *value)
{
	place_t place;

	if (!placed_near(objects, word, &place))
		return (NEAR_FAR);
#ifdef SMLM_OBJECT_SEED_ELEMENT_ANY_SHAPE
	shape = smlm_header_shape(header_at(place));
#endif
	if (!holds_shape(place, shape))
		return (NEAR_REFUSED);
	return (load_element((payload_t){ .aligned = true,
	    .size = smlm_header_size(header_at(place)),
	    .bytes = (const uint8_t *)(place.in->words + place.at +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS) }, form, index, value) ?
	    NEAR_DONE : NEAR_REFUSED);
}

/*
 * The element store of an admitted STE by the heap's leg alone, likewise.  Its
 * shape is an array's, the one kind the row accepts, so it is writable; like
 * every store it is refused while a collection is under way, which the seeded
 * fault SMLM_OBJECT_SEED_STORE_MID_COLLECTION drops here too.
 */
[[gnu::always_inline]] static inline near_field_t
heap_store_element(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_element_form_t form, uint32_t index,
    const uint32_t *value)
{
	place_t place;

	if (!placed_in(&objects->near[NEAR_HEAP], word, &place))
		return (NEAR_FAR);
#ifndef SMLM_OBJECT_SEED_STORE_MID_COLLECTION
	if (changes_refused(objects))
		return (NEAR_REFUSED);
#endif
	if (!holds_shape(place, shape))
		return (NEAR_REFUSED);
	return (store_element(writable_placed(objects, place, shape,
	    smlm_header_size(header_at(place))), form, index, value) ?
	    NEAR_DONE : NEAR_REFUSED);
}

/*
 * The integer in count bytes, at most four, the first most significant.  It
 * is written byte by byte, so it assumes neither an alignment nor the core's
 * byte order.  Each caller gives count as a constant, for which the compiler
 * makes one load and a byte reversal on a core that loads an unaligned word.
 */
[[gnu::always_inline]] static inline uint32_t
whole_bytes(const uint8_t *bytes, uint32_t count)
{
	uint32_t value = 0;

	for (uint32_t i = 0; i < count; i++)
		value = value << 8 | bytes[i];
	return (value);
}

/*
 * The count bytes (1, 2 or 4) from byte first on of the byte string that word
 * names, as the integer whose most significant byte is the first, by the
 * resolver's near leg alone, all inline, with no call.  True when *value holds
 * it; false, writing nothing, for a word of another space or of no byte string
 * and for bytes past its end.  It reads only bytes that owner_extent() gives
 * for word, and gives their value; a change to what that may read is one to
 * this too.  The count word needs no test against the object's size: creation
 * and admission both take the size from the count, so the count word and the
 * bytes below the count lie in the payload.  first is below 2^30, so the sum of
 * the one range test does not wrap.  The seeded
 * faults SMLM_STEPS_SEED_START_ONLY, SMLM_STEPS_SEED_BYTES_ONE_PAST and
 * SMLM_STEPS_SEED_BYTES_OF_ANY (test/CMakeLists.txt) test only that the bytes
 * start inside the string, let them end one past it, and take an object of any
 * shape for a byte string.
 */
[[gnu::always_inline]] static inline bool
near_load_bytes(const smlm_objects_t *objects, uint32_t word, uint32_t first,
    uint32_t count, uint32_t *value)
{
	const uint32_t *payload;
	const uint8_t *bytes;
	place_t place;

	if (!placed_near(objects, word, &place))
		return (false);
#ifndef SMLM_STEPS_SEED_BYTES_OF_ANY
	if (!holds_shape(place, (smlm_shape_id_t){
	    .raw = SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING }))
#else
	if (!starts(place))
#endif
		return (false);
	payload = place.in->words + place.at + SMLM_IMAGE_OBJECT_HEADER_WORDS;
#if defined(SMLM_STEPS_SEED_START_ONLY)
	if (first >= payload[SMLM_IMAGE_COUNT_WORD])
#elif defined(SMLM_STEPS_SEED_BYTES_ONE_PAST)
	if (first + count > payload[SMLM_IMAGE_COUNT_WORD] + 1)
#else
	if (first + count > payload[SMLM_IMAGE_COUNT_WORD])
#endif
		return (false);
	bytes = (const uint8_t *)payload + PACKED_AT + first;
	/* Not a switch over the count, which compiles to a table jump. */
	if (count == 2)
		*value = whole_bytes(bytes, 2);
	else if (count == 1)
		*value = whole_bytes(bytes, 1);
	else
		*value = whole_bytes(bytes, 4);
	return (true);
}

/*
 * The tag of the constructor object that word names, by the resolver's near
 * leg alone, all inline, with no call: smlm_object_tag().  *tag, which the
 * step points at its destination slot, is written only when it is done.  The
 * object's shape is read from the table once, for its kind and for its tag.
 */
[[gnu::always_inline]] static inline near_field_t
near_load_tag(const smlm_objects_t *objects, uint32_t word, uint32_t *tag)
{
	smlm_shape_t shape;
	place_t place;

	if (!placed_near(objects, word, &place))
		return (NEAR_FAR);
	/* A string has no entry in the table, and so no tag. */
	if (!starts(place) || !smlm_shapes_find(objects->shapes,
	    smlm_header_shape(header_at(place)), &shape))
		return (NEAR_REFUSED);
#ifndef SMLM_OBJECT_SEED_TAG_ANY_KIND
	if (shape.kind != SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR)
		return (NEAR_REFUSED);
#endif
	*tag = shape.link;
	return (NEAR_DONE);
}

/* The header of an object of shape and size, each of which fits its field. */
[[gnu::always_inline]] static inline smlm_header_t
header_of(smlm_shape_id_t shape, uint32_t size)
{
	return ((smlm_header_t){ .raw =
	    shape.raw << SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT | size });
}

static_assert(SMLM_ISA_CREATION_CHUNK <= 32,
    "map_words() writes the bits of a chunk");

/*
 * Writes the bits of words words, at least one and at most 32, from bit on in
 * the start map map: the first as header says, every other clear, whatever
 * the storage held, for it can hold the bit of a dead object.  The seeded fault
 * SMLM_OBJECT_SEED_STARTS_KEPT leaves each bit but a header's as it was, and
 * SMLM_OBJECT_SEED_NEXT_STARTS_KEPT those in the map's next word.
 */
[[gnu::always_inline]] static inline void
map_words(uint32_t *map, uint32_t bit, uint32_t words, bool header)
{
	uint32_t span = UINT32_MAX >> (32 - words);
	const uint32_t low = bit % 32;

	map += bit / 32;
#ifdef SMLM_OBJECT_SEED_STARTS_KEPT
	span = 0;
#endif
	map[0] &= ~(span << low);
#ifndef SMLM_OBJECT_SEED_NEXT_STARTS_KEPT
	if (low + words > 32)
		map[1] &= ~(span >> (32 - low));
#endif
	map[0] |= (header ? UINT32_C(1) : 0) << low;
}

/*
 * Whether words words of the heap are free beyond its frontier for a step to
 * take at once: no operation is pending, whose own steps alone go on, no build
 * is open, and the words end at the heap's end or before it.  The seeded
 * faults SMLM_OBJECT_SEED_ROOM_WHILE_PENDING and SMLM_OBJECT_SEED_NO_ROOM_TEST
 * each leave out one test.
 */
[[gnu::always_inline]] static inline bool
room_at_once(const smlm_objects_t *objects, uint32_t words)
{
#ifndef SMLM_OBJECT_SEED_ROOM_WHILE_PENDING
	if (moves_refused(objects))
		return (false);
#endif
#ifndef SMLM_OBJECT_SEED_NO_ROOM_TEST
	if (words > objects->heap.words - objects->near[NEAR_HEAP].used)
		return (false);
#else
	(void)words;
#endif
	return (true);
}

/*
 * Whether a RESERVE of words words commits with nothing changed: they are free
 * at once, and the object memory does not collect at every collection point,
 * which the seeded fault SMLM_OBJECT_SEED_NEVER_ALWAYS does not ask.
 */
[[gnu::always_inline]] static inline bool
reserved_at_once(const smlm_objects_t *objects, uint32_t words)
{
#ifndef SMLM_OBJECT_SEED_NEVER_ALWAYS
	if (objects->collect_always)
		return (false);
#endif
	return (room_at_once(objects, words));
}

/*
 * Writes words words of a payload at to: the run of slots words at source over
 * and over, its word slot first.
 */
[[gnu::always_inline]] static inline void
put_run(uint32_t *to, uint32_t words, const uint32_t *source, uint32_t slots,
    uint32_t slot)
{
	uint32_t i;

	/* A few words: unrolling them costs more than it saves. */
#pragma clang loop unroll(disable) vectorize(disable)
	for (i = 0; i < words; i++) {
		to[i] = source[slot];
		slot = slot + 1 < slots ? slot + 1 : 0;
	}
}

/*
 * A payload word of packed elements each equal to the low element_bits bits of
 * value: the high bits of a hand-built slot reach no element.  element_bits
 * divides 32.
 */
[[gnu::always_inline]] static inline uint32_t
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
 * The bits of a packed object's last payload word that hold its count elements
 * of element_bits bits: every bit when they fill whole words; else the bytes
 * they reach from the word's low end, and of a bit string's last byte only the
 * bits of its length, from bit 7 down.  Elements of 8 or 16 bits end on a byte,
 * so only a bit string has a partial byte.
 */
[[gnu::always_inline]] static inline uint32_t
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

/* The payload words of the largest object that one step makes whole. */
enum { WHOLE_PAYLOAD = SMLM_ISA_CREATION_CHUNK - SMLM_IMAGE_OBJECT_HEADER_WORDS };

/*
 * Whether one step makes whole an array of the shape *array of count elements:
 * *size, the words of its payload, is then at most WHOLE_PAYLOAD.  A negative
 * count reads as one past every chunk.  The seeded fault
 * SMLM_OBJECT_SEED_WHOLE_ANY_COUNT bounds the count alone and not the words.
 */
[[gnu::always_inline]] static inline bool
whole_array(const smlm_shape_t *array, uint32_t count, uint32_t *size)
{
	/* No chunk holds more elements than bytes, but those of no slot. */
	if (count > WHOLE_PAYLOAD * SMLM_IMAGE_WORD_BYTES)
		return (false);
	/* At most 44 elements of fewer than 2^16 slots or bytes: no wrap. */
	if (array->width > 0)
		*size = 1 + (count * array->width + SMLM_IMAGE_WORD_BYTES - 1) /
		    SMLM_IMAGE_WORD_BYTES;
	else
		*size = array->slots > 0 ? count * array->slots : 1;
#ifdef SMLM_OBJECT_SEED_WHOLE_ANY_COUNT
	return (true);
#else
	return (*size <= WHOLE_PAYLOAD);
#endif
}

/*
 * Writes at payload the size words of such an array, each element what source
 * holds: runs of slots, or the count and then the packed elements.
 */
[[gnu::always_inline]] static inline void
put_array(uint32_t *payload, const smlm_shape_t *array, uint32_t count,
    uint32_t size, const uint32_t *source)
{
	uint32_t fill;

	if (array->width == 0 && array->slots > 0) {
		put_run(payload, size, source, array->slots, 0);
		return;
	}
	payload[SMLM_IMAGE_COUNT_WORD] = count;
	if (array->width == 0)
		return;
	fill = packed_fill(source[0], 8 * array->width);
	put_run(payload + 1, size - 1, &fill, 1, 0);
	if (size > 1)
		payload[size - 1] &= packed_tail_mask(count, 8 * array->width);
}

/*
 * The creation in the heap of an object of shape id, the shape operand of an
 * admitted ALLOC, that one step makes whole, its payload the shape's slots
 * from source on: writes the object, moves the frontier past it, writes its
 * reference to *word, which may lie among the source, and returns true.  It
 * is the creation that smlm_create_begin() and one smlm_create_step() make,
 * with nothing kept between them.  Returns false, having changed nothing,
 * for a creation that takes more than a chunk, that has no room or that is
 * refused, which are theirs.  The seeded fault SMLM_OBJECT_SEED_WHOLE_ANY_SIZE
 * makes an object of any size in the one step.
 *
 * It copies by a loop of its own: put_run(), which begins its source again,
 * costs this step, the most frequent creation, a test a word.
 */
[[gnu::always_inline]] static inline bool
create_whole(smlm_objects_t *objects, smlm_shape_id_t id,
    const uint32_t *source, uint32_t *word)
{
	const uint32_t used = objects->near[NEAR_HEAP].used;
	const uint32_t at = objects->heap.at + used;
	smlm_shape_t shape;
	uint32_t *payload;
	uint32_t i;

	if (!smlm_shapes_find(objects->shapes, id, &shape) ||
	    !room_at_once(objects, shape.slots +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS))
		return (false);
#ifndef SMLM_OBJECT_SEED_WHOLE_ANY_SIZE
	if (shape.slots > WHOLE_PAYLOAD)
		return (false);
#endif
	objects->block[at] = header_of(id, shape.slots).raw;
	payload = objects->block + at + SMLM_IMAGE_OBJECT_HEADER_WORDS;
	/* A few words: unrolling them costs more than it saves. */
#pragma clang loop unroll(disable) vectorize(disable)
	for (i = 0; i < shape.slots; i++)
		payload[i] = source[i];
	map_words(objects->block + objects->heap.map_at, used,
	    shape.slots + SMLM_IMAGE_OBJECT_HEADER_WORDS, true);
	move_heap_frontier(objects, at + shape.slots +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS);
	*word = at * SMLM_IMAGE_WORD_BYTES;
	return (true);
}

/*
 * The creation in the heap of an array of shape id, the shape operand of an
 * admitted ALLOCN, that one step makes whole: count elements, each the run of
 * slots at source.  As create_whole(), but at a collection point, so false too
 * where the object memory collects at every one; and false where
 * whole_array() is.
 */
[[gnu::always_inline]] static inline bool
create_array_whole(smlm_objects_t *objects, smlm_shape_id_t id, uint32_t count,
    const uint32_t *source, uint32_t *word)
{
	const uint32_t used = objects->near[NEAR_HEAP].used;
	const uint32_t at = objects->heap.at + used;
	smlm_shape_t shape;
	uint32_t size;

	if (!smlm_shapes_find(objects->shapes, id, &shape) ||
	    !whole_array(&shape, count, &size) || !reserved_at_once(objects,
	    size + SMLM_IMAGE_OBJECT_HEADER_WORDS))
		return (false);
	objects->block[at] = header_of(id, size).raw;
	put_array(objects->block + at + SMLM_IMAGE_OBJECT_HEADER_WORDS, &shape,
	    count, size, source);
	map_words(objects->block + objects->heap.map_at, used,
	    size + SMLM_IMAGE_OBJECT_HEADER_WORDS, true);
	move_heap_frontier(objects, at + size + SMLM_IMAGE_OBJECT_HEADER_WORDS);
	*word = at * SMLM_IMAGE_WORD_BYTES;
	return (true);
}

#endif /* !SMLM_OBJECT_ACCESS_H */
