/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory of a process: the allocation interface (object.h) and
 * the resolver's legs out of line; the resolver's near leg and the field
 * load and store are inline in object_access.h, which object.c and the
 * interpreter share, and object.h exports them out of line.
 *
 * A space is a run of words of the block with a frontier: below it lie
 * complete objects, each a header and its payload, and the start map of the
 * space has a bit set exactly at each header.  A creation writes its object
 * beyond the frontier, at most SMLM_ISA_CREATION_CHUNK words a step, each word
 * with its start bit, and the step that writes the last word moves the
 * frontier past it; a build writes a byte or bit string there, over as many
 * steps as its writer takes, and its seal moves the frontier.  Nothing else
 * moves a frontier forward, and no other request moves one while either is
 * unfinished (moves_refused()).  The scratch's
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
 * through a writable_t, made only from an object of the heap or the scratch,
 * so no write reaches the section.
 */

#define SMLM_OBJECT_ACCESS

#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "bit_write.h"
#include "load.h"
#include "object.h"
#include "object_access.h"
#include "shape_table.h"
#include "smlm_image.h"
#include "smlm_sched.h"
#include "units.h"

/*
 * The region state (object.h): the current bump offset and ceiling, and the
 * marks in use, marks[0] the outermost and marks[depth - 1] the innermost,
 * and the object memory bound to it, whose pending operation or open build
 * refuses ENTER and LEAVE.
 */
struct smlm_regions {
	const smlm_objects_t	*bound;		/* NULL until bound */
	smlm_region_state_t	now;
	smlm_region_state_t	marks[SMLM_ISA_REGION_MARKS];
	uint32_t		depth;
	/* Of each mark, one more than the word of the device whose scope made
	   it, or 0 for a region's. */
	uint16_t		scopes[SMLM_ISA_REGION_MARKS];
};

static_assert(sizeof(smlm_regions_t) <= sizeof(smlm_regions_storage_t),
    "the region state fits its storage");
static_assert(_Alignof(smlm_regions_t) <= _Alignof(smlm_regions_storage_t),
    "the region state is aligned in its storage");


/*
 * One step of the collection under way, the view its units work through:
 * the object memory, its collection's state (s), the frames of its
 * process, and the collector's working memory, the mark bitmap (bit h for
 * heap word h), the block table and the mark stack.  Built afresh by each
 * step; nothing of it outlives the step but what it wrote through s.
 */
typedef struct collector collector_t;

/*
 * What a collection asks of a shape: which words of a payload hold references,
 * those whose bits are set in a run of slots slots, which each element of an
 * array repeats, with slots 0 where no word is one; and whether its objects
 * are written after their creation.  bits is the first word of the run's
 * bitmap.  id is NONE before the first shape is asked for.
 */
typedef struct references references_t;

struct references {
	uint32_t	id;
	uint32_t	slots;
	uint32_t	bits;
	smlm_shape_id_t	stated_by;
	bool		writable;
};

struct collector {
	smlm_objects_t		*objects;
	collection_t		*s;
	const smlm_frames_t	*frames;
	uint32_t		*bits;
	uint32_t		*blocks;
	uint32_t		*stack;
	/* Of the two shapes asked for last, the last at recent (references_of()). */
	references_t		 shapes[2];
	uint32_t		 recent;
};

#define	NONE	UINT32_MAX

/*
 * The most payload words without a reference that one unit crosses, and
 * the most words of a move that one unit writes: the collector's figures.
 * The seeded faults SMLM_OBJECT_SEED_STRETCH_ONE and _CHUNK_ONE cross and
 * move one word per unit instead; SMLM_OBJECT_SEED_WHOLE_PAYLOAD drops the
 * stretch, so one unit crosses a payload without references of any length.
 */
#if defined(SMLM_OBJECT_SEED_STRETCH_ONE)
#define	STRETCH	UINT32_C(1)
#elif defined(SMLM_OBJECT_SEED_WHOLE_PAYLOAD)
#define	STRETCH	UINT32_MAX
#else
#define	STRETCH	SMLM_SCHED_PAYLOAD_STRETCH
#endif
#ifdef SMLM_OBJECT_SEED_CHUNK_ONE
#define	CHUNK	UINT32_C(1)
#else
#define	CHUNK	SMLM_SCHED_MOVE_CHUNK
#endif
/*
 * The most words of the bitmap that one unit clears, or crosses without a
 * mark.  The seeded fault SMLM_OBJECT_SEED_WHOLE_BITMAP sets no bound.
 */
#ifdef SMLM_OBJECT_SEED_WHOLE_BITMAP
#define	RUN	UINT32_MAX
#else
#define	RUN	SMLM_SCHED_BITMAP_STRETCH
#endif
static_assert(STRETCH >= 1 && CHUNK >= 1 && RUN >= 1,
    "every unit advances its cursor");
static_assert(CHUNK <= 32, "map_words() writes the bits of a move's chunk");
static_assert(SMLM_ISA_CREATION_CHUNK >= SMLM_IMAGE_OBJECT_HEADER_WORDS + 1,
    "the first chunk of a creation holds the header and the count");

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
static_assert(SMLM_IMAGE_ELEMENT_PAYLOAD_WORDS <=
    UINT32_MAX / SMLM_ISA_SLOT_BITS, "the bits of a string fit 32 bits");
static_assert(SMLM_IMAGE_ELEMENT_PAYLOAD_WORDS <
    (UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS) &&
    SMLM_IMAGE_MAX_SHAPES <=
    (UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SHAPE_BITS),
    "every size and shape a creation writes fits its header field");

static bool	disjoint(uint32_t a, uint32_t a_words, uint32_t b,
    uint32_t b_words);
static bool	element_count(const smlm_objects_t *objects,
    const smlm_object_t *object, const smlm_description_t *d, uint32_t *count);
static bool	inside(uint32_t at, uint32_t words, uint32_t block_words);
static void	map_put(uint32_t *map, uint32_t bit, bool set);
static void	map_object(smlm_batch_t *batch, uint32_t words);
static bool	batch_measure(const smlm_batch_t *batch, smlm_shape_id_t shape,
		    bool element, uint32_t count, smlm_description_t *d,
		    smlm_header_t *header);
static void	put_start(smlm_objects_t *objects, const creation_t *c,
    uint32_t w, bool set);
static void	poison_released(const smlm_objects_t *objects, uint32_t from,
    uint32_t to);
static void	unmark(smlm_regions_t *regions);
static space_t	*space_of(smlm_objects_t *objects, smlm_space_kind_t space);
static uint32_t	frontier(const smlm_objects_t *objects, smlm_space_kind_t space);
static uint32_t	room_end(const smlm_objects_t *objects, smlm_space_kind_t space);
static void	publish(smlm_objects_t *objects, smlm_space_kind_t space,
    uint32_t end);
static bool	same_description(const smlm_objects_t *objects,
    const smlm_description_t *d, const smlm_access_t *access);
static smlm_create_outcome_t validate(const smlm_objects_t *objects,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words, creation_t *c);
static bool	placed(const smlm_objects_t *objects, creation_t *c);
static smlm_create_outcome_t build_count(smlm_shape_id_t shape, int32_t bits,
    int32_t *count);
static void	open_build(smlm_objects_t *objects, const creation_t *object);
static uint8_t	*build_bytes(const smlm_objects_t *objects);
static void	clear_starts(smlm_objects_t *objects, uint32_t from,
    uint32_t to);
static smlm_sched_collector_step_t phase_of(stage_t stage);
static smlm_create_outcome_t measure(smlm_shapes_t shapes,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words, smlm_description_t *d, uint32_t *size);
static void	count_collection(smlm_objects_t *objects, uint32_t live);
static const references_t	*references_of(collector_t *c, smlm_header_t header);
static smlm_header_t	object_header(const collector_t *c, uint32_t at);
static bool	next_reference(collector_t *c, uint32_t at, uint32_t *index);
static uint32_t	marked_from(const collector_t *c, uint32_t *at);
static void	next_stage(collection_t *s);
static bool	updating(const collection_t *s);
static unit_outcome_t collect_unit(collector_t *c);
static unit_outcome_t mark_unit(collector_t *c);
static void	fill_unit(collector_t *c);
static unit_outcome_t trace_unit(collector_t *c);
static unit_outcome_t frame_unit(collector_t *c);
static void	begin_scratch(collector_t *c);
static unit_outcome_t scratch_unit(collector_t *c);
static unit_outcome_t field_unit(collector_t *c, uint32_t at);
static unit_outcome_t walk_unit(collector_t *c);
static unit_outcome_t top_frame(collector_t *c);
static unit_outcome_t end_marking(collector_t *c);
static void	compute_unit(collector_t *c);
static unit_outcome_t update_heap_unit(collector_t *c);
static unit_outcome_t slide_unit(collector_t *c);
static bool	mark(collector_t *c, uint32_t word, uint32_t below);
static void	push(collector_t *c, uint32_t at);
static uint32_t	destination(const collector_t *c, uint32_t word);
static writable_t collected(const collector_t *c, uint32_t at);
static void	update_field(collector_t *c, uint32_t at, uint32_t index);
#ifdef SMLM_STRESS_COLLECT
static uint32_t	next_place(const smlm_objects_t *objects);
static void	shift_heap(collector_t *c);
#endif
static void	use_code(smlm_objects_t *objects, const smlm_code_t *code);

bool
smlm_header_make(smlm_shape_id_t shape, uint32_t size, smlm_header_t *header)
{
	if (size >= UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS ||
	    shape.raw >= UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SHAPE_BITS)
		return (false);
	*header = header_of(shape, size);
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
smlm_region_outcome_t
smlm_region_enter(smlm_regions_t *regions, uint32_t limit)
{
	uint32_t room;

	if (regions->bound != NULL && moves_refused(regions->bound))
		return (SMLM_REGION_REFUSED);
	if (regions->depth >= SMLM_ISA_REGION_MARKS)
		return (SMLM_REGION_LIMIT);
	regions->marks[regions->depth] = regions->now;
#ifndef SMLM_OBJECT_SEED_SCOPE_REMEMBERED
	/* Seeded fault: without this, the mark is still a closed scope's. */
	regions->scopes[regions->depth] = 0;
#endif
	regions->depth++;
	room = regions->now.ceiling - regions->now.bump;
	regions->now.ceiling = regions->now.bump + (limit < room ? limit : room);
	return (SMLM_REGION_DONE);
}

smlm_region_outcome_t
smlm_region_leave(smlm_regions_t *regions)
{
	if (regions->bound != NULL && moves_refused(regions->bound))
		return (SMLM_REGION_REFUSED);
	if (regions->depth == 0)
		return (SMLM_REGION_LIMIT);
#ifndef SMLM_OBJECT_SEED_LEAVE_OF_SCOPE
	/* Seeded fault: without this, a LEAVE closes a scope. */
	if (regions->scopes[regions->depth - 1] != 0)
		return (SMLM_REGION_LIMIT);
#endif
	unmark(regions);
	return (SMLM_REGION_DONE);
}

/* Restores the state that the innermost mark saved and frees the mark. */
static void
unmark(smlm_regions_t *regions)
{
	uint32_t released_end = regions->now.bump;

	regions->depth--;
	regions->now = regions->marks[regions->depth];
	poison_released(regions->bound, regions->now.bump, released_end);
}

/*
 * The words of the two records of a scope.  Behind its header a loan
 * descriptor has the word of the device, and a writer record its count and its
 * number, the low word first.
 */
enum {
	LOAN_DEVICE = SMLM_IMAGE_OBJECT_HEADER_WORDS,
	LOAN_WORDS,
	WRITER_COUNT = SMLM_IMAGE_OBJECT_HEADER_WORDS,
	WRITER_NUMBER,
	WRITER_NUMBER_HIGH,
	WRITER_WORDS,
};

smlm_region_outcome_t
smlm_scope_ready(const smlm_objects_t *objects, smlm_scope_kind_t kind)
{
	const smlm_regions_t *regions = objects->regions;
	const uint32_t words = kind == SMLM_SCOPE_WRITER ? WRITER_WORDS :
	    LOAN_WORDS;

	if (moves_refused(objects))
		return (SMLM_REGION_REFUSED);
	if (regions->depth >= SMLM_ISA_REGION_MARKS ||
	    regions->now.ceiling - regions->now.bump <
	    words * SMLM_IMAGE_WORD_BYTES)
		return (SMLM_REGION_LIMIT);
	return (SMLM_REGION_DONE);
}

bool
smlm_scope_holds(const smlm_objects_t *objects, uint32_t device)
{
	const smlm_regions_t *regions = objects->regions;

	for (uint32_t i = 0; i < regions->depth; i++)
		if (regions->scopes[i] == device + 1)
			return (true);
	return (false);
}

/*
 * Opens a scope of device, whose record is the words words at record, the
 * header first, and returns the block word where the record lies.  The region
 * has the ceiling of the one it lies in.  The record is written whole before
 * the frontier passes it, as a creation's object is, with the bits of its words
 * in the map of starts.
 */
static uint32_t
place_scope(smlm_objects_t *objects, uint32_t device, const uint32_t *record,
    uint32_t words)
{
	smlm_regions_t *regions = objects->regions;
	const creation_t c = { .space = SMLM_SPACE_SCRATCH,
	    .at = frontier(objects, SMLM_SPACE_SCRATCH) };

	regions->marks[regions->depth] = regions->now;
	regions->scopes[regions->depth] = (uint16_t)(device + 1);
	regions->depth++;
	for (uint32_t w = 0; w < words; w++) {
		objects->block[c.at + w] = record[w];
		put_start(objects, &c, w, w == 0);
	}
	publish(objects, SMLM_SPACE_SCRATCH, c.at + words);
	return (c.at);
}

uint32_t
smlm_loan_open(smlm_objects_t *objects, uint32_t device)
{
	static const smlm_shape_id_t shape = {
	    .raw = SMLM_IMAGE_BUILTIN_SHAPE_LOAN_DESCRIPTOR };
	const uint32_t record[LOAN_WORDS] = {
	    header_of(shape, LOAN_WORDS - SMLM_IMAGE_OBJECT_HEADER_WORDS).raw,
	    [LOAN_DEVICE] = device };

	return (place_scope(objects, device, record, LOAN_WORDS) *
	    SMLM_IMAGE_WORD_BYTES);
}

/*
 * The writer record at the start of the region of the scope at level mark, in
 * use, or NULL where that is another scope or a region's.
 */
static uint32_t *
writer_record(const smlm_objects_t *objects, uint32_t mark)
{
	const smlm_regions_t *regions = objects->regions;
	uint32_t *record = objects->block + objects->scratch.at +
	    regions->marks[mark].bump / SMLM_IMAGE_WORD_BYTES;

	if (regions->scopes[mark] == 0 || smlm_header_shape((smlm_header_t){
	    .raw = record[0] }).raw != SMLM_IMAGE_BUILTIN_SHAPE_WRITER_RECORD)
		return (NULL);
	return (record);
}

smlm_region_outcome_t
smlm_scope_innermost(const smlm_objects_t *objects, smlm_innermost_t *scope)
{
	const smlm_regions_t *regions = objects->regions;
	const uint32_t *record;

	if (moves_refused(objects))
		return (SMLM_REGION_REFUSED);
	if (regions->depth == 0 || regions->scopes[regions->depth - 1] == 0)
		return (SMLM_REGION_LIMIT);
	record = writer_record(objects, regions->depth - 1);
	*scope = (smlm_innermost_t){
	    .device = regions->scopes[regions->depth - 1] - 1u,
	    .written = record == NULL ? 0 : record[WRITER_COUNT] };
	return (SMLM_REGION_DONE);
}

void
smlm_scope_close(smlm_objects_t *objects)
{
#ifndef SMLM_OBJECT_SEED_LOAN_OUTLIVES
	unmark(objects->regions);
#else
	/* Seeded fault: the descriptor stays below the frontier. */
	objects->regions->depth--;
#endif
}

/*
 * The debug profile's poisoning of the scratch a LEAVE released, the bytes
 * [from, to), whole words: only a published object moves the bump offset, by
 * its whole words.  Both lie under the ceiling, which the binding keeps
 * within the scratch, so every word written is the scratch's.  The object
 * memory's block is the process's, lent to it, which a const view of the
 * object memory does not make read-only.  Every other build writes nothing.
 * The seeded fault SMLM_OBJECT_SEED_POISON_SHORT
 * leaves the last released word as it was.
 */
static void
poison_released(const smlm_objects_t *objects, uint32_t from, uint32_t to)
{
#ifdef SMLM_PROFILE_DEBUG
	uint32_t end = to / SMLM_IMAGE_WORD_BYTES;

	if (objects == NULL)
		return;
#ifdef SMLM_OBJECT_SEED_POISON_SHORT
	end -= end > from / SMLM_IMAGE_WORD_BYTES ? 1 : 0;
#endif
	for (uint32_t w = from / SMLM_IMAGE_WORD_BYTES; w < end; w++)
		objects->block[objects->scratch.at + w] = SMLM_REGION_POISON;
#else
	(void)objects;
	(void)from;
	(void)to;
#endif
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

const smlm_code_t *
smlm_objects_code(const smlm_objects_t *objects)
{
	return (objects->code);
}

void
smlm_objects_bind(smlm_objects_t *objects, const smlm_code_t *copy,
    smlm_regions_t *regions)
{
	/* Below 2^31: the block is (smlm_objects_init). */
	uint32_t scratch_bytes = objects->scratch.words * SMLM_IMAGE_WORD_BYTES;

	use_code(objects, copy);
	/* A region state names the one object memory bound to it, if any. */
	if (objects->regions != NULL)
		objects->regions->bound = NULL;
	objects->regions = regions;
	regions->bound = objects;
	if (regions->now.ceiling > scratch_bytes)
		regions->now.ceiling = scratch_bytes;
	/*
	 * The process's pending operation is the one under way, so none begun
	 * before its start may be taken for it; a collection so dropped counts
	 * nothing.  Nor is a build open that the process did not begin.
	 */
#ifndef SMLM_OBJECT_SEED_PENDING_OUTLIVES
	/* Seeded fault: without this, a start goes on with another's walk. */
	objects->pending.owner.kind = PENDING_NONE;
#endif
	objects->build.open = false;
	objects->openings = 0;
	objects->devices = NULL;
}

void
smlm_objects_devices(smlm_objects_t *objects, const smlm_held_t *devices)
{
	objects->devices = devices;
}

/*
 * Makes code the code of objects, with its shape table, which every
 * description of an object reads, and its constant section, the near space of
 * the image.  A section at an address that is no word's is no near space:
 * resolve_image() reads it by bytes.
 */
static void
use_code(smlm_objects_t *objects, const smlm_code_t *code)
{
	const smlm_constants_t k = smlm_code_constants(code);

	objects->code = code;
	objects->shapes = smlm_code_shapes(code);
	objects->near[NEAR_IMAGE] = (reach_t){
		.words = (const uint32_t *)(const void *)k.bytes,
		.map = k.starts,
		.first = (UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT) /
		    SMLM_IMAGE_WORD_BYTES,
		.used = (uintptr_t)k.bytes % alignof(uint32_t) == 0 ? k.words : 0,
	};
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
#ifdef SMLM_STRESS_COLLECT
	if (l.heap_shift != 0 && (l.heap_shift != SMLM_SHIFT_ROOM(l.heap_words) ||
	    ckd_add(&words[0], l.heap_words, l.heap_shift)))
		return (false);
#endif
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
		.heap = { .at = l.heap_at, .words = l.heap_words,
		    .map_at = l.heap_map_at },
		.scratch = { .at = l.scratch_at, .words = l.scratch_words,
		    .map_at = l.scratch_map_at },
		.mark_at = l.mark_at,
		.blocks_at = l.blocks_at,
		.mark_stack_at = l.mark_stack_at,
		.mark_stack_entries = l.mark_stack_entries,
#ifdef SMLM_STRESS_COLLECT
		.heap_lowest = l.heap_at,
		.heap_shift = l.heap_shift,
#endif
	};
	smlm_objects_reset(o, code);
	*objects = o;
	return (true);
}

void
smlm_objects_reset(smlm_objects_t *objects, const smlm_code_t *code)
{
	smlm_objects_t was = *objects;

#ifdef SMLM_STRESS_COLLECT
	/* Every process begins with its heap in the same place. */
	was.heap.at = was.heap_lowest;
#endif
	*objects = (smlm_objects_t){
		.near[NEAR_HEAP] = { .words = was.block + was.heap.at,
		    .map = was.block + was.heap.map_at, .first = was.heap.at },
		.heap_words = was.block + was.heap.at,
		.block = was.block,
		.heap = { .at = was.heap.at, .words = was.heap.words,
		    .map_at = was.heap.map_at },
		.scratch = { .at = was.scratch.at, .words = was.scratch.words,
		    .map_at = was.scratch.map_at },
		.mark_at = was.mark_at,
		.blocks_at = was.blocks_at,
		.mark_stack_at = was.mark_stack_at,
		.mark_stack_entries = was.mark_stack_entries,
		.collect_always = was.collect_always,
#ifdef SMLM_STRESS_COLLECT
		.heap_lowest = was.heap_lowest,
		.heap_shift = was.heap_shift,
#endif
	};
	use_code(objects, code);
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

	return (!ckd_add(&end, heap_frontier(objects), words) &&
	    end <= room_end(objects, SMLM_SPACE_HEAP));
}

bool
smlm_creation_pending(const smlm_objects_t *objects)
{
	return (objects->pending.owner.kind == SMLM_PENDING_CREATION);
}

smlm_create_outcome_t
smlm_create_begin(smlm_objects_t *objects, smlm_owner_t owner,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words)
{
	creation_t c;
	smlm_create_outcome_t validated;

	/*
	 * The seeded fault SMLM_OBJECT_SEED_CREATE_UNDER_BUILD
	 * (test/CMakeLists.txt) leaves the open build out of this one test, so
	 * a creation writes over the value being built.
	 */
#ifdef SMLM_OBJECT_SEED_CREATE_UNDER_BUILD
	if (objects->pending.owner.kind != PENDING_NONE)
#else
	if (moves_refused(objects))
#endif
		return (SMLM_CREATE_BUSY);
	validated = validate(objects, space, shape, count, source_words, &c);
	if (validated != SMLM_CREATE_STARTED)
		return (validated);
	if (!placed(objects, &c))
		return (SMLM_CREATE_NO_ROOM);
	objects->pending.creation = c;
	objects->pending.owner = owner;
	return (SMLM_CREATE_STARTED);
}

smlm_create_outcome_t
smlm_create_at_point(smlm_objects_t *objects, smlm_owner_t owner,
    const smlm_frames_t *frames, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words)
{
	smlm_owner_t collector = { .kind = SMLM_PENDING_COLLECTION,
	    .pc = owner.pc };
	smlm_room_outcome_t decided;
	creation_t c;
	smlm_create_outcome_t validated;

	if (moves_refused(objects))
		return (SMLM_CREATE_BUSY);
	validated = validate(objects, SMLM_SPACE_HEAP, shape, count,
	    source_words, &c);
	if (validated != SMLM_CREATE_STARTED)
		return (validated);
	/* Below the element payload limit, so the sum does not wrap. */
	if (smlm_collection_begin(objects, collector, frames,
	    c.size + SMLM_IMAGE_OBJECT_HEADER_WORDS, &decided)) {
		objects->pending.creation = c;
		objects->pending.hands_over = HANDS_CREATION;
		return (SMLM_CREATE_COLLECTING);
	}
	if (decided != SMLM_ROOM_THERE || !placed(objects, &c))
		return (SMLM_CREATE_NO_ROOM);
	objects->pending.creation = c;
	objects->pending.owner = owner;
	return (SMLM_CREATE_STARTED);
}

smlm_create_outcome_t
smlm_create_without_objects(const smlm_code_t *code,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words)
{
	smlm_create_outcome_t measured;
	smlm_description_t d;
	uint32_t size;

	measured = measure(smlm_code_shapes(code), space, shape, count,
	    source_words, &d, &size);
	return (measured != SMLM_CREATE_STARTED ? measured :
	    SMLM_CREATE_NO_ROOM);
}

/*
 * The figures of a creation of shape in space, of count elements and its
 * source of source_words words, validated before anything is written, in
 * *c with no place yet: SMLM_CREATE_STARTED, or the refusal that comes
 * before any room is tested.
 */
static smlm_create_outcome_t
validate(const smlm_objects_t *objects, smlm_space_kind_t space,
    smlm_shape_id_t shape, int32_t count, uint32_t source_words,
    creation_t *c)
{
	smlm_create_outcome_t measured;
	smlm_description_t d;
	smlm_header_t header;
	uint32_t size;

	measured = measure(objects->shapes, space, shape, count, source_words,
	    &d, &size);
	if (measured != SMLM_CREATE_STARTED)
		return (measured);
	/* Both fields fit (the assertions above): never refused here. */
	if (!smlm_header_make(shape, size, &header))
		return (SMLM_CREATE_REFUSED);
	*c = (creation_t){
		.count_word = d.count_word,
		.space = space,
		.shape = shape,
		.header = header,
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
 * Places the creation *c at the frontier of its space and returns true, or
 * returns false when its words do not fit before the end of the room,
 * tested in one checked addition.
 */
static bool
placed(const smlm_objects_t *objects, creation_t *c)
{
	uint32_t end;

	c->at = frontier(objects, c->space);
	return (!ckd_add(&end, c->at,
	    c->size + SMLM_IMAGE_OBJECT_HEADER_WORDS) &&
	    end <= room_end(objects, c->space));
}

/*
 * The description and payload size of the object a creation of shape of
 * the shape table shapes in space would make, for smlm_create_begin() and
 * smlm_create_without_objects(): SMLM_CREATE_STARTED with both filled, or
 * the refusal that comes before any room is tested.
 */
static smlm_create_outcome_t
measure(smlm_shapes_t shapes, smlm_space_kind_t space,
    smlm_shape_id_t shape, int32_t count, uint32_t source_words,
    smlm_description_t *d, uint32_t *size)
{
	uint32_t unit;

	if ((space != SMLM_SPACE_HEAP && space != SMLM_SPACE_SCRATCH) ||
	    !smlm_shapes_describe(shapes, shape, d))
		return (SMLM_CREATE_REFUSED);
	/* What one read of the source gives: an element, or the payload. */
	unit = d->element && d->element_bits > 0 ? 1 : d->slots;
	if (source_words != 0 && source_words != unit)
		return (SMLM_CREATE_REFUSED);
	*size = d->slots;
	if (d->element) {
		if (count < 0)
			return (SMLM_CREATE_BAD_COUNT);
		if (!smlm_element_size(d, (uint32_t)count, size))
			return (SMLM_CREATE_TOO_LARGE);
	}
	return (SMLM_CREATE_STARTED);
}

smlm_step_outcome_t
smlm_create_step(smlm_objects_t *objects, smlm_owner_t owner,
    const uint32_t *source, smlm_object_t *object)
{
	creation_t *c;
	space_t *s;
	uint32_t *word;
	uint32_t n, slot, total;

	c = &objects->pending.creation;
	if (objects->pending.owner.kind != SMLM_PENDING_CREATION)
		return (SMLM_CREATE_IDLE);
	/*
	 * The seeded fault SMLM_OBJECT_SEED_ANY_OWNER (test/CMakeLists.txt)
	 * drops the comparison, so a step continues any creation under way.
	 */
#ifndef SMLM_OBJECT_SEED_ANY_OWNER
	if (objects->pending.owner.kind != owner.kind ||
	    objects->pending.owner.pc != owner.pc)
		return (SMLM_CREATE_NOT_OWNER);
#else
	(void)owner;
#endif
	s = space_of(objects, c->space);
	total = c->size + SMLM_IMAGE_OBJECT_HEADER_WORDS;
	n = total - c->written;
	if (n > SMLM_ISA_CREATION_CHUNK)
		n = SMLM_ISA_CREATION_CHUNK;
	map_words(objects->block + s->map_at, c->at + c->written - s->at, n,
	    c->written == 0);
	word = objects->block + c->at + c->written;
	c->written += n;
	/* The header and the count lie in the first chunk. */
	if (c->written == n) {
		*word++ = c->header.raw;
		n -= SMLM_IMAGE_OBJECT_HEADER_WORDS;
		if (c->count_word) {
			*word++ = c->count;
			n--;
		}
		slot = 0;
	} else
		slot = c->written - n - SMLM_IMAGE_OBJECT_HEADER_WORDS -
		    (c->count_word ? 1 : 0);
	if (source == NULL || c->source_words == 0)
		put_run(word, n, &(uint32_t){ 0 }, 1, 0);
	else if (c->element_bits > 0)
		put_run(word, n, &(uint32_t){ packed_fill(source[0],
		    c->element_bits) }, 1, 0);
	else
		put_run(word, n, source, c->source_words,
		    slot % c->source_words);
	if (c->written < total)
		return (SMLM_CREATE_MORE);

	/* Padding is zero, whatever the source holds there. */
	objects->block[c->at + total - 1] &= c->tail_mask;
	publish(objects, c->space, c->at + total);
	*object = (smlm_object_t){ .space = c->space, .at = c->at,
	    .shape = c->shape, .size = c->size };
	objects->pending.owner.kind = PENDING_NONE;
	return (SMLM_CREATE_DONE);
}

bool
smlm_create_in_region(smlm_objects_t *objects, smlm_shape_id_t id,
    uint32_t count, const uint32_t *source, uint32_t *word)
{
	const uint32_t at = frontier(objects, SMLM_SPACE_SCRATCH);
	smlm_shape_t shape;
	uint32_t size;

	if (moves_refused(objects) ||
	    !smlm_shapes_find(objects->shapes, id, &shape))
		return (false);
	size = shape.slots;
	if (shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY ?
	    !whole_array(&shape, count, &size) : size > WHOLE_PAYLOAD)
		return (false);
	if (size + SMLM_IMAGE_OBJECT_HEADER_WORDS >
	    room_end(objects, SMLM_SPACE_SCRATCH) - at)
		return (false);
	if (shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY)
		put_array(objects->block + at + SMLM_IMAGE_OBJECT_HEADER_WORDS,
		    &shape, count, size, source);
	else
		put_run(objects->block + at + SMLM_IMAGE_OBJECT_HEADER_WORDS,
		    size, source, size, 0);
	objects->block[at] = header_of(id, size).raw;
	map_words(objects->block + objects->scratch.map_at,
	    at - objects->scratch.at, size + SMLM_IMAGE_OBJECT_HEADER_WORDS,
	    true);
	publish(objects, SMLM_SPACE_SCRATCH,
	    at + size + SMLM_IMAGE_OBJECT_HEADER_WORDS);
	*word = at * SMLM_IMAGE_WORD_BYTES;
	return (true);
}

void
smlm_create_abandon(smlm_objects_t *objects)
{
	if (objects->pending.owner.kind == SMLM_PENDING_CREATION)
		objects->pending.owner.kind = PENDING_NONE;
}

/* ------------------------------------------------------------ builds */

smlm_create_outcome_t
smlm_build_begin(smlm_objects_t *objects, const smlm_frames_t *frames,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t bits)
{
	smlm_room_outcome_t decided;
	smlm_create_outcome_t validated;
	creation_t object;
	int32_t count;

	if (moves_refused(objects))
		return (SMLM_CREATE_BUSY);
	validated = build_count(shape, bits, &count);
	if (validated == SMLM_CREATE_STARTED)
		validated = validate(objects, space, shape, count, 0, &object);
	if (validated != SMLM_CREATE_STARTED)
		return (validated);
	/* Below the element payload limit, so the sum does not wrap. */
	if (space == SMLM_SPACE_HEAP && smlm_collection_begin(objects,
	    (smlm_owner_t){ .kind = SMLM_PENDING_COLLECTION, .pc = frames->pc },
	    frames, object.size + SMLM_IMAGE_OBJECT_HEADER_WORDS, &decided)) {
		objects->pending.creation = object;
		objects->pending.hands_over = HANDS_BUILD;
		return (SMLM_CREATE_COLLECTING);
	}
	/* The heap's other answers are the room there and none to be had. */
	if (!placed(objects, &object))
		return (SMLM_CREATE_NO_ROOM);
	open_build(objects, &object);
	return (SMLM_CREATE_STARTED);
}

smlm_create_outcome_t
smlm_build_without_objects(const smlm_code_t *code, smlm_space_kind_t space,
    smlm_shape_id_t shape, int32_t bits)
{
	smlm_create_outcome_t counted;
	int32_t count;

	counted = build_count(shape, bits, &count);
	return (counted != SMLM_CREATE_STARTED ? counted :
	    smlm_create_without_objects(code, space, shape, count, 0));
}

bool
smlm_build_open(const smlm_objects_t *objects)
{
	return (objects->build.open);
}

bool
smlm_build_integer(smlm_objects_t *objects, uint64_t value, uint32_t width)
{
	build_t *b = &objects->build;
	uint32_t from = b->write.position;

	if (!b->open || !smlm_bit_write_integer(&b->write, build_bytes(objects),
	    value, width))
		return (false);
	clear_starts(objects, from, b->write.position);
	return (true);
}

smlm_bit_source_t
smlm_string_bits(const smlm_objects_t *objects, uint32_t word)
{
	extent_t extent;

	if (!owner_extent(objects, word, &extent))
		return ((smlm_bit_source_t){ .bytes = NULL, .extent = 0 });
	/* It fits: a string's does, and the engine keeps no longer loan. */
	return ((smlm_bit_source_t){ .bytes = extent.bytes,
	    .extent = (uint32_t)extent.bits });
}

/*
 * Whether owner may write a chunk of a bulk write of the open build, *bulk
 * its figures: those given for a first chunk, and those the first took for a
 * later one.
 */
static bool
bulk_continues(const smlm_objects_t *objects, smlm_owner_t owner, bulk_t *bulk)
{
	const pending_t *p = &objects->pending;

	if (!objects->build.open)
		return (false);
	if (p->owner.kind == PENDING_NONE)
		return (true);
	if (p->owner.kind != SMLM_PENDING_BULK_WRITE ||
	    p->owner.kind != owner.kind || p->owner.pc != owner.pc)
		return (false);
	*bulk = p->bulk;
	return (true);
}

/*
 * The end of a chunk of bulk, begun at position from, that answered did: the
 * operation is pending exactly while it has a chunk left.  A refused chunk
 * changes nothing.
 */
static smlm_bulk_t
bulk_chunk_end(smlm_objects_t *objects, smlm_owner_t owner, bulk_t bulk,
    uint32_t from, smlm_bulk_t did)
{
	if (did == SMLM_BULK_REFUSED)
		return (did);
	clear_starts(objects, from, objects->build.write.position);
	if (did == SMLM_BULK_MORE) {
		objects->pending.owner = owner;
		objects->pending.bulk = bulk;
	} else {
		objects->pending.owner.kind = PENDING_NONE;
	}
	return (did);
}

/*
 * The seeded fault SMLM_OBJECT_SEED_SOURCE_KEPT (test/CMakeLists.txt) reads
 * every chunk of a copy where the first found its source, kept outside the
 * object memory, whose storage has no room for it.
 */
#ifdef SMLM_OBJECT_SEED_SOURCE_KEPT
static smlm_bit_source_t kept_source;
#endif

smlm_bulk_t
smlm_build_copy(smlm_objects_t *objects, smlm_owner_t owner,
    smlm_bit_source_t source, uint32_t offset, uint32_t length)
{
	bulk_t bulk = { .offset = offset, .length = length };
	uint32_t from = objects->build.write.position;

	if (!bulk_continues(objects, owner, &bulk))
		return (SMLM_BULK_REFUSED);
#ifdef SMLM_OBJECT_SEED_SOURCE_KEPT
	if (objects->pending.owner.kind == PENDING_NONE)
		kept_source = source;
	source = kept_source;
#endif
	return (bulk_chunk_end(objects, owner, bulk, from,
	    smlm_bit_write_copy(&objects->build.write, build_bytes(objects),
	    source, bulk.offset, bulk.length)));
}

smlm_bulk_t
smlm_build_zeros(smlm_objects_t *objects, smlm_owner_t owner, uint32_t length)
{
	bulk_t bulk = { .offset = 0, .length = length };
	uint32_t from = objects->build.write.position;

	if (!bulk_continues(objects, owner, &bulk))
		return (SMLM_BULK_REFUSED);
	return (bulk_chunk_end(objects, owner, bulk, from,
	    smlm_bit_write_zeros(&objects->build.write, build_bytes(objects),
	    bulk.length)));
}

/*
 * What the value lacks when its last bit is given: a last byte that it
 * ends inside, zeros to the end of its last word, its count and its header.
 * The last payload word is the count word when the value has no bit, and
 * its tail mask then keeps every bit of it.  The seeded fault
 * SMLM_OBJECT_SEED_SEAL_SHORT publishes a value that is not complete.
 */
bool
smlm_build_seal(smlm_objects_t *objects, smlm_object_t *object,
    uint32_t *bits)
{
	build_t *b = &objects->build;
	const creation_t *c;
	uint32_t *words;

	if (!b->open || b->appends)
		return (false);
	c = &b->object;
	words = objects->block + c->at;
#ifndef SMLM_OBJECT_SEED_SEAL_SHORT
	if (!smlm_bit_write_end(&b->write, build_bytes(objects)))
		return (false);
#endif
	words[c->size] &= c->tail_mask;
	words[SMLM_IMAGE_OBJECT_HEADER_WORDS + SMLM_IMAGE_COUNT_WORD] =
	    c->count;
	words[0] = c->header.raw;
	put_start(objects, c, c->size, false);
	put_start(objects, c,
	    SMLM_IMAGE_OBJECT_HEADER_WORDS + SMLM_IMAGE_COUNT_WORD, false);
	put_start(objects, c, 0, true);
	publish(objects, c->space, c->at + c->size +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS);
	b->open = false;
	*object = (smlm_object_t){ .space = c->space, .at = c->at,
	    .shape = c->shape, .size = c->size };
	*bits = b->write.size;
	return (true);
}

/* ------------------------------------------------------------ writers */

/*
 * The seeded fault SMLM_OBJECT_SEED_WRITER_RENAMED (test/CMakeLists.txt) names
 * each writer as the first was.
 */
uint64_t
smlm_writer_open(smlm_objects_t *objects, uint32_t device)
{
	static const smlm_shape_id_t shape = {
	    .raw = SMLM_IMAGE_BUILTIN_SHAPE_WRITER_RECORD };
#ifndef SMLM_OBJECT_SEED_WRITER_RENAMED
	const uint64_t number = objects->openings++;
#else
	const uint64_t number = objects->openings;
#endif
	const uint32_t record[WRITER_WORDS] = {
	    header_of(shape, WRITER_WORDS - SMLM_IMAGE_OBJECT_HEADER_WORDS).raw,
	    [WRITER_COUNT] = 0,
	    [WRITER_NUMBER] = (uint32_t)number,
	    [WRITER_NUMBER_HIGH] = (uint32_t)(number >> 32) };

	(void)place_scope(objects, device, record, WRITER_WORDS);
	return (number);
}

/* No open writer has the number asked for. */
#define	NO_MARK		UINT32_MAX

/*
 * The place among the marks of the scope of the open writer that number names,
 * or NO_MARK: the one look-up of a writer.  The seeded fault
 * SMLM_OBJECT_SEED_WRITER_OUTLIVES finds the one closed last too.
 */
static uint32_t
mark_of_writer(const smlm_objects_t *objects, uint64_t number)
{
	const uint32_t *record;
	uint32_t open;

	if (objects->regions == NULL)
		return (NO_MARK);
	open = objects->regions->depth;
#ifdef SMLM_OBJECT_SEED_WRITER_OUTLIVES
	open += open < SMLM_ISA_REGION_MARKS ? 1 : 0;
#endif
	for (uint32_t i = open; i > 0; i--) {
		record = writer_record(objects, i - 1);
		if (record != NULL && record[WRITER_NUMBER] ==
		    (uint32_t)number && record[WRITER_NUMBER_HIGH] ==
		    (uint32_t)(number >> 32))
			return (i - 1);
	}
	return (NO_MARK);
}

bool
smlm_writer_count(const smlm_objects_t *objects, uint64_t number,
    uint32_t *count)
{
	const uint32_t mark = mark_of_writer(objects, number);

	if (mark == NO_MARK)
		return (false);
	*count = writer_record(objects, mark)[WRITER_COUNT];
	return (true);
}

bool
smlm_writer_truncate(smlm_objects_t *objects, uint64_t number, uint32_t count)
{
	uint32_t mark;
	uint32_t *record;

	if (moves_refused(objects))
		return (false);
	mark = mark_of_writer(objects, number);
	if (mark == NO_MARK)
		return (false);
	record = writer_record(objects, mark);
	if (count > record[WRITER_COUNT])
		return (false);
	record[WRITER_COUNT] = count;
	return (true);
}

/* What the driver has lent the scope at level mark, in use. */
static const smlm_lent_t *
lent_to(const smlm_objects_t *objects, uint32_t mark)
{
#ifdef SMLM_OBJECT_SEED_ROOM_OF_FIRST
	/* Seeded fault: every writer writes the first device's room. */
	return (&objects->devices[0 * mark].lent);
#else
	return (&objects->devices[objects->regions->scopes[mark] - 1u].lent);
#endif
}

/*
 * The seeded faults (test/CMakeLists.txt): SMLM_OBJECT_SEED_APPEND_PAST gives
 * room for one byte more than the block has, _APPEND_SWAPPED answers each
 * refusal of room with the other, _APPEND_COUNTED counts the bytes before
 * they are written and _APPEND_LEFT_OPEN opens the build it refuses.
 */
smlm_append_outcome_t
smlm_append_begin(smlm_objects_t *objects, uint64_t number, int32_t bits)
{
	smlm_append_outcome_t answer = SMLM_APPEND_STARTED;
	uint32_t mark, bytes, capacity, count, room;

	if (moves_refused(objects))
		return (SMLM_APPEND_REFUSED);
	mark = mark_of_writer(objects, number);
	if (mark == NO_MARK || bits < 0 || bits % 8 != 0)
		return (SMLM_APPEND_REFUSED);
	bytes = (uint32_t)bits / 8;
	capacity = lent_to(objects, mark)->length;
	count = writer_record(objects, mark)[WRITER_COUNT];
	room = capacity - count;
#ifdef SMLM_OBJECT_SEED_APPEND_PAST
	room++;
#endif
	if (bytes > capacity)
		answer = SMLM_APPEND_TOO_LARGE;
	else if (bytes > room)
		answer = SMLM_APPEND_FULL;
#ifdef SMLM_OBJECT_SEED_APPEND_SWAPPED
	if (answer != SMLM_APPEND_STARTED)
		answer = answer == SMLM_APPEND_FULL ? SMLM_APPEND_TOO_LARGE :
		    SMLM_APPEND_FULL;
#endif
#ifndef SMLM_OBJECT_SEED_APPEND_LEFT_OPEN
	if (answer != SMLM_APPEND_STARTED)
		return (answer);
#endif
	objects->build = (build_t){
		.open = true,
		.appends = true,
		.append = { .mark = mark, .begin = count },
		.write = smlm_bit_write_begin((uint32_t)bits),
	};
#ifdef SMLM_OBJECT_SEED_APPEND_COUNTED
	writer_record(objects, mark)[WRITER_COUNT] += bytes;
#endif
	return (answer);
}

bool
smlm_append_seal(smlm_objects_t *objects)
{
	build_t *b = &objects->build;

	if (!b->open || !b->appends)
		return (false);
#ifndef SMLM_OBJECT_SEED_SEAL_SHORT
	if (!smlm_bit_write_end(&b->write, build_bytes(objects)))
		return (false);
#endif
#ifndef SMLM_OBJECT_SEED_APPEND_COUNTED
	writer_record(objects, b->append.mark)[WRITER_COUNT] =
	    b->append.begin + b->write.size / 8;
#endif
	b->open = false;
	return (true);
}

/* ------------------------------------------------------------ batches */

smlm_create_outcome_t
smlm_batch_begin(smlm_objects_t *objects, smlm_space_kind_t space,
    uint32_t words, smlm_batch_t *batch)
{
	uint32_t at, end;

	if (moves_refused(objects))
		return (SMLM_CREATE_BUSY);
	if (space != SMLM_SPACE_HEAP && space != SMLM_SPACE_SCRATCH)
		return (SMLM_CREATE_NO_ROOM);
	at = frontier(objects, space);
	if (ckd_add(&end, at, words) || end > room_end(objects, space))
		return (SMLM_CREATE_NO_ROOM);
	*batch = (smlm_batch_t){ .objects = objects, .space = space, .at = at,
	    .top = end };
	return (SMLM_CREATE_STARTED);
}

/*
 * The description of shape, which has elements or not as element says and is
 * not writable, and the header of its object of count elements;
 * false where there is no such object or it does not fit between the finished
 * objects and the open ones.  The seeded fault SMLM_OBJECT_SEED_BATCH_SHORT
 * leaves the header out of what must fit, and SMLM_OBJECT_SEED_BATCH_WRAPS
 * multiplies the count in 32 bits.
 */
static bool
batch_measure(const smlm_batch_t *batch, smlm_shape_id_t shape,
    bool element, uint32_t count, smlm_description_t *d,
    smlm_header_t *header)
{
	uint32_t size, words;

#ifdef SMLM_OBJECT_SEED_BATCH_WRAPS
	if ((int32_t)count < 0 ||
	    !smlm_shapes_describe(batch->objects->shapes, shape, d))
		return (false);
	size = !d->element ? d->slots : d->count_word ?
	    1 + (count * d->element_bits + 31) / 32 : count * d->slots;
#else
	if (measure(batch->objects->shapes, batch->space, shape,
	    (int32_t)count, 0, d, &size) != SMLM_CREATE_STARTED)
		return (false);
#endif
	/* Below the element payload limit, so the sum does not wrap. */
	words = size + SMLM_IMAGE_OBJECT_HEADER_WORDS;
#ifdef SMLM_OBJECT_SEED_BATCH_SHORT
	words--;
#endif
	return (d->element == element && !d->writable &&
	    words <= batch->top - batch->at &&
	    smlm_header_make(shape, size, header));
}

bool
smlm_batch_add(smlm_batch_t *batch, smlm_shape_id_t shape, uint32_t count,
    smlm_batch_elements_t *elements)
{
	uint32_t *words = batch->objects->block + batch->at;
	smlm_header_t header;
	smlm_description_t d;
	uint32_t size;

	if (!batch_measure(batch, shape, true, count, &d, &header))
		return (false);
	size = smlm_header_size(header);
	words[0] = header.raw;
	if (d.count_word) {
		/* What the last bytes leave of their word is zero. */
		words[size] = 0;
		words[SMLM_IMAGE_OBJECT_HEADER_WORDS + SMLM_IMAGE_COUNT_WORD] =
		    count;
	}
	*elements = (smlm_batch_elements_t){
		.words = words + SMLM_IMAGE_OBJECT_HEADER_WORDS +
		    (d.count_word ? SMLM_IMAGE_COUNT_WORD + 1 : 0),
		.reference = batch->at * SMLM_IMAGE_WORD_BYTES,
		.slots = d.element_bits > 0 ? 1 : d.slots,
		.width = d.element_bits / 8,
	};
	map_object(batch, SMLM_IMAGE_OBJECT_HEADER_WORDS + size);
	return (true);
}

bool
smlm_batch_open(smlm_batch_t *batch, smlm_shape_id_t shape, uint32_t **fields)
{
	smlm_header_t header;
	smlm_description_t d;

	if (!batch_measure(batch, shape, false, 0, &d, &header))
		return (false);
	batch->top -= smlm_header_size(header) + SMLM_IMAGE_OBJECT_HEADER_WORDS;
	/* The header stays with the fields, so closing needs no shape. */
	batch->objects->block[batch->top] = header.raw;
	*fields = batch->objects->block + batch->top +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS;
	return (true);
}

uint32_t
smlm_batch_open_words(const smlm_batch_t *batch)
{
	return (SMLM_IMAGE_OBJECT_HEADER_WORDS + smlm_header_size(
	    (smlm_header_t){ .raw = batch->objects->block[batch->top] }));
}

/* The object's two places overlap where it nearly fills the room. */
uint32_t
smlm_batch_close(smlm_batch_t *batch)
{
	uint32_t *block = batch->objects->block;
	const uint32_t reference = batch->at * SMLM_IMAGE_WORD_BYTES;
	const uint32_t words = smlm_batch_open_words(batch);

	__builtin_memmove(block + batch->at, block + batch->top,
	    (size_t)words * SMLM_IMAGE_WORD_BYTES);
	batch->top += words;
	map_object(batch, words);
	return (reference);
}

void
smlm_batch_publish(smlm_batch_t *batch)
{
	publish(batch->objects, batch->space, batch->at);
}

/*
 * Counts the object of words words at the end of the finished ones among them:
 * sets the start bit of its header and clears that of every other word, which
 * can carry the bit of a dead object.
 */
static void
map_object(smlm_batch_t *batch, uint32_t words)
{
	const space_t *s = space_of(batch->objects, batch->space);
	uint32_t *map = batch->objects->block + s->map_at;
	const uint32_t header = batch->at - s->at;
	uint32_t mapped = words;

	/*
	 * The seeded fault SMLM_OBJECT_SEED_BATCH_STARTS_KEPT leaves each bit
	 * but the header's as the storage had it.
	 */
#ifdef SMLM_OBJECT_SEED_BATCH_STARTS_KEPT
	mapped = SMLM_IMAGE_OBJECT_HEADER_WORDS;
#endif
	for (uint32_t at = 0, n; at < mapped; at += n) {
		n = mapped - at < 32 ? mapped - at : 32;
		map_words(map, header + at, n, at == 0);
	}
	batch->at += words;
}

/*
 * The elements that bits bits are in a value of shape, bytes for a byte
 * string and bits for a bit string, in *count, and SMLM_CREATE_STARTED, or
 * the refusal of another shape or of bits that are no count of elements.
 */
static smlm_create_outcome_t
build_count(smlm_shape_id_t shape, int32_t bits, int32_t *count)
{
	if (shape.raw == SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING) {
		*count = bits;
		return (SMLM_CREATE_STARTED);
	}
	if (shape.raw != SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING)
		return (SMLM_CREATE_REFUSED);
	if (bits % 8 != 0)
		return (SMLM_CREATE_BAD_COUNT);
	*count = bits / 8;
	return (SMLM_CREATE_STARTED);
}

/*
 * Opens the build of the byte or bit string object, validated and placed.
 * Its bits are below the limit of its shape, so the product does not wrap.
 */
static void
open_build(smlm_objects_t *objects, const creation_t *object)
{
	objects->build = (build_t){
		.open = true,
		.object = *object,
		.write = smlm_bit_write_begin(object->count *
		    object->element_bits),
	};
}

/*
 * Where the open build's first byte lies: behind what its writer counts, or
 * after the header and the count of its object.
 */
static uint8_t *
build_bytes(const smlm_objects_t *objects)
{
	const build_t *b = &objects->build;

	if (b->appends)
		return (lent_to(objects, b->append.mark)->room +
		    b->append.begin);
	return ((uint8_t *)(objects->block + objects->build.object.at +
	    SMLM_IMAGE_OBJECT_HEADER_WORDS + SMLM_IMAGE_COUNT_WORD + 1));
}

/*
 * Clears the start bit of every word that holds a byte which a write from
 * bit from to bit to of the open build stored: the bytes whose last bit it
 * gave.  A word beyond the frontier can carry the bit of a dead object, and
 * once the build is sealed a bit left there would let a reference word
 * name bytes of the program's choosing as a header.  The seeded fault
 * SMLM_OBJECT_SEED_BUILD_STARTS_KEPT (test/CMakeLists.txt) leaves each bit
 * as the storage had it.  The words of a block that was lent have none.
 */
static void
clear_starts(smlm_objects_t *objects, uint32_t from, uint32_t to)
{
	const uint32_t first = SMLM_IMAGE_OBJECT_HEADER_WORDS +
	    SMLM_IMAGE_COUNT_WORD + 1;
	uint32_t byte = from / 8;
	uint32_t end = to / 8;

#ifdef SMLM_OBJECT_SEED_BUILD_STARTS_KEPT
	end = byte;
#endif
	if (byte == end || objects->build.appends)
		return;
	for (uint32_t w = byte / SMLM_IMAGE_WORD_BYTES;
	    w <= (end - 1) / SMLM_IMAGE_WORD_BYTES; w++)
		put_start(objects, &objects->build.object, first + w, false);
}

/*
 * The resolver's leg for an object of a constant section at an odd address, by
 * the rule resolve_word() states: a word with the image bit names the object
 * whose header is at that offset of the section, as the section's start map
 * records.  resolve_word() asked whether the access may reach the image.
 */
static bool
resolve_image(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	const smlm_constants_t k = smlm_code_constants(objects->code);
	smlm_header_t header;
	smlm_object_t found;
	uint32_t w;

	w = (word & ~(UINT32_C(1) << SMLM_IMAGE_IMAGE_REFERENCE_BIT)) /
	    SMLM_IMAGE_WORD_BYTES;
	if (word % SMLM_IMAGE_WORD_BYTES != 0 || w >= k.words ||
	    !map_has(k.starts, w))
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

/* The scratch as the resolver reads it, up to its frontier. */
static reach_t
scratch_reach(const smlm_objects_t *objects)
{
	const space_t *s = &objects->scratch;

	return ((reach_t){ .words = objects->block + s->at,
	    .map = objects->block + s->map_at, .first = s->at,
	    .used = frontier(objects, SMLM_SPACE_SCRATCH) - s->at });
}

bool
smlm_resolve_far(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	const reach_t scratch = scratch_reach(objects);
	place_t place;

	if (word >> SMLM_IMAGE_IMAGE_REFERENCE_BIT != 0)
		return (resolve_image(objects, word, access, object));
	return (word != 0 && placed_in(&scratch, word, &place) &&
	    resolve_placed(objects, place, SMLM_SPACE_SCRATCH, access, object));
}

bool
smlm_load_fields_far(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_field_run_t run, uint32_t *values)
{
	const smlm_access_t access = { .kind = SMLM_ACCESS_LOAD, .shape = shape };
	const reach_t scratch = scratch_reach(objects);
	place_t place;

	if (!placed_in(&scratch, word, &place))
		return (load_resolved_fields(objects, word, &access, run,
		    values));
	return (load_placed_fields(place, shape, run, values));
}

bool
smlm_store_fields_far(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_field_run_t run, const uint32_t *values)
{
	return (store_resolved_fields(objects, word, shape, run, values));
}

bool
smlm_resolve(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object)
{
	return (resolve_word(objects, word, access, object));
}

bool
smlm_object_load(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, uint32_t index, uint32_t *value)
{
	return (load_resolved_fields(objects, word, access,
	    (smlm_field_run_t){ .index = index, .count = 1 }, value));
}

bool
smlm_object_store(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, uint32_t value)
{
	smlm_description_t d;

	/* Off the interpreter, the shape is no admitted operand: judge it. */
	if (!smlm_shapes_describe(objects->shapes, shape, &d) || !d.table ||
	    !d.writable || d.count_word)
		return (false);
	return (store_resolved_fields(objects, word, shape,
	    (smlm_field_run_t){ .index = index, .count = 1 }, &value));
}

bool
smlm_object_tag(const smlm_objects_t *objects, uint32_t word, uint32_t *tag)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_TAG };
	smlm_description_t d;
	smlm_object_t o;

	/* The resolver passes a constructor shape of the table only. */
	if (!resolve_word(objects, word, &access, &o) ||
	    !smlm_shapes_describe(objects->shapes, o.shape, &d))
		return (false);
	*tag = d.shape.link;
	return (true);
}

bool
smlm_constructor_read(const smlm_objects_t *objects, uint32_t word,
    smlm_constructor_t *constructor)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_TAG };
	smlm_description_t d;
	smlm_object_t o;

	/* The resolver passes a constructor shape of the table only. */
	if (!resolve_word(objects, word, &access, &o) ||
	    !smlm_shapes_describe(objects->shapes, o.shape, &d))
		return (false);
	*constructor = (smlm_constructor_t){ .shape = o.shape,
	    .number = d.shape.link, .bytes = payload_of(objects, &o).bytes };
	return (true);
}

bool
smlm_elements_read(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_elements_t *elements)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD, .shape = shape };
	smlm_description_t d;
	smlm_object_t o;
	uint32_t count;

	if (!resolve_word(objects, word, &access, &o) ||
	    !smlm_shapes_describe(objects->shapes, o.shape, &d) || !d.table ||
	    !d.element || !element_count(objects, &o, &d, &count))
		return (false);
	*elements = (smlm_elements_t){ .count = count,
	    .slots = smlm_element_slots(&d.shape), .width = d.shape.width,
	    .bytes = payload_of(objects, &o).bytes +
	    (d.count_word ? PACKED_AT : 0) };
	return (true);
}

bool
smlm_object_length(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t *count)
{
	smlm_access_t access = { .kind = SMLM_ACCESS_LOAD, .shape = shape };
	smlm_description_t d;
	smlm_object_t o;

	return (resolve_word(objects, word, &access, &o) &&
	    smlm_shapes_describe(objects->shapes, o.shape, &d) && d.table &&
	    d.element && element_count(objects, &o, &d, count));
}

bool
smlm_object_element_load(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, uint32_t *value)
{
	const smlm_access_t access = { .kind = SMLM_ACCESS_LOAD, .shape = shape };
	smlm_element_form_t form;
	smlm_object_t o;

	return (resolve_word(objects, word, &access, &o) &&
	    smlm_shapes_find_element(objects->shapes, shape, &form) &&
	    load_element(payload_of(objects, &o), form, index, value));
}

bool
smlm_object_element_store(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, const uint32_t *value)
{
	const smlm_access_t access = { .kind = SMLM_ACCESS_STORE,
	    .shape = shape };
	smlm_shape_t array;
	writable_t w;

	/* A vector has an element too, and takes no store. */
	return (writable_of(objects, word, &access, &w) &&
	    smlm_shapes_find(objects->shapes, shape, &array) &&
	    array.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY &&
	    store_element(w, smlm_element_form(&array), index, value));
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
 * that creations wrote, so their visitors have no refusal to make.  The
 * update walks the frames and the scratch by marking's own walks, whose
 * refusals it meets only when a step is given frames other than its
 * collection's.
 */
smlm_room_outcome_t
smlm_heap_make_room(smlm_objects_t *objects, const smlm_frames_t *frames,
    uint32_t words)
{
	smlm_owner_t owner = { .kind = SMLM_PENDING_COLLECTION,
	    .pc = frames->pc };
	smlm_room_outcome_t outcome;
	uint32_t used;

	if (!smlm_collection_begin(objects, owner, frames, words, &outcome))
		return (outcome);
	while (!smlm_collection_step(objects, owner, UINT32_MAX, &used,
	    &outcome))
		continue;
	return (outcome);
}

bool
smlm_collection_begin(smlm_objects_t *objects, smlm_owner_t owner,
    const smlm_frames_t *frames, uint32_t words, smlm_room_outcome_t *decided)
{
	/*
	 * A creation and a build write beyond the frontier that the slide moves
	 * back.
	 */
	if (moves_refused(objects)) {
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
	objects->pending.owner = owner;
	objects->pending.hands_over = HANDS_NOTHING;
	objects->pending.collection = (collection_t){
		.stage = STAGE_CLEAR,
		.frames = *frames,
		.request = words,
		.original = objects->near[NEAR_HEAP].used,
		.owed = NONE,
		.walk = NONE,
	};
	return (true);
}

/*
 * The units of a step are its phase's and at most the caller's.  A step
 * stops after the unit that ends its phase, which has done the phase's
 * ending, so every step does units of one phase only.  The seeded fault
 * SMLM_OBJECT_SEED_CROSS_PHASE lets a step run on into the next phase.
 */
bool
smlm_collection_step(smlm_objects_t *objects, smlm_owner_t owner,
    uint32_t units, uint32_t *used, smlm_room_outcome_t *ended)
{
	collector_t c;
	smlm_sched_collector_step_info_t figures = { .units = 1 };
	smlm_sched_collector_step_t phase;
	unit_outcome_t outcome = UNIT_MORE;
	pending_t *p = &objects->pending;

	*used = 0;
	if (p->owner.kind != SMLM_PENDING_COLLECTION ||
	    owner.kind != SMLM_PENDING_COLLECTION || p->owner.pc != owner.pc) {
		*ended = SMLM_ROOM_BOUNDS;
		return (true);
	}
	/* Field by field: clearing the shapes costs a small core half a step. */
	c.objects = objects;
	c.s = &p->collection;
	c.frames = &p->collection.frames;
	c.bits = objects->block + objects->mark_at;
	c.blocks = objects->block + objects->blocks_at;
	c.stack = objects->block + objects->mark_stack_at;
	c.shapes[0].id = NONE;
	c.shapes[1].id = NONE;
	c.recent = 0;
	phase = phase_of(c.s->stage);
	/* Every phase has its row: the generated enumeration is its rows. */
	(void)smlm_sched_collector_step_lookup(phase, &figures);
	if (units > figures.units)
		units = figures.units;
	/*
	 * The seeded faults SMLM_OBJECT_SEED_FILL_DROPPED and _MOVE_DROPPED
	 * lose what the step before saved: the pending fill of an object's bits,
	 * the position of the move in progress.
	 */
#ifdef SMLM_OBJECT_SEED_FILL_DROPPED
	c.s->fill = c.s->fill_end;
#endif
#ifdef SMLM_OBJECT_SEED_MOVE_DROPPED
	c.s->moved = 0;
#endif
	while (outcome == UNIT_MORE && *used < units) {
		outcome = collect_unit(&c);
		(*used)++;
#ifndef SMLM_OBJECT_SEED_CROSS_PHASE
		if (phase_of(c.s->stage) != phase)
			break;
#endif
	}
	switch (outcome) {
	case UNIT_MORE:
		return (false);
	case UNIT_THERE:
#ifdef SMLM_STRESS_COLLECT
		if (objects->heap_shift != 0)
			shift_heap(&c);
#endif
		*ended = SMLM_ROOM_THERE;
		break;
	case UNIT_HEAP_LIMIT:
		*ended = SMLM_ROOM_HEAP_LIMIT;
		break;
	case UNIT_BOUNDS:
		*ended = SMLM_ROOM_BOUNDS;
		break;
	}
	/*
	 * The finishing step completes the collection point.  The object a
	 * collection hands over fits: its words were the request, which the
	 * end of marking tested against the room the slide leaves.  placed()
	 * still tests it, as it gives the place: an object that did not fit
	 * could come only from a wrong collector, and then faults with
	 * HeapLimit, writing nothing, rather than write past the room.
	 */
	p->owner.kind = PENDING_NONE;
	if (outcome == UNIT_THERE && p->hands_over != HANDS_NOTHING) {
		if (!placed(objects, &p->creation))
			*ended = SMLM_ROOM_HEAP_LIMIT;
		else if (p->hands_over == HANDS_CREATION)
			p->owner.kind = SMLM_PENDING_CREATION;
		else
			open_build(objects, &p->creation);
	}
	p->hands_over = HANDS_NOTHING;
	return (true);
}

bool
smlm_collection_pending(const smlm_objects_t *objects)
{
	return (collection_pending(objects));
}

uint8_t *
smlm_objects_packing_room(smlm_objects_t *objects, smlm_owner_t owner,
    const smlm_message_place_t **place)
{
	const pending_t *p = &objects->pending;

	*place = NULL;
	if (p->owner.kind == SMLM_PENDING_MESSAGE && p->owner.kind == owner.kind &&
	    p->owner.pc == owner.pc)
		*place = &p->message;
#ifndef SMLM_OBJECT_SEED_PACK_MID_COLLECTION
	else if (p->owner.kind != PENDING_NONE)
		return (NULL);
#endif
	if (objects->mark_stack_entries < SMLM_IMAGE_GREATEST_MESSAGE_LIMIT /
	    (2 * SMLM_IMAGE_WORD_BYTES))
		return (NULL);
	return ((uint8_t *)(objects->block + objects->mark_stack_at));
}

void
smlm_message_walk_keep(smlm_objects_t *objects, smlm_owner_t owner,
    const smlm_message_place_t *place)
{
	objects->pending.owner = owner;
	objects->pending.message = *place;
}

const smlm_decode_place_t *
smlm_decode_walk_place(const smlm_objects_t *objects, smlm_owner_t owner)
{
	const pending_t *p = &objects->pending;

	return (p->owner.kind == SMLM_PENDING_RECEIVE &&
	    p->owner.kind == owner.kind && p->owner.pc == owner.pc ?
	    &p->received : NULL);
}

void
smlm_decode_walk_keep(smlm_objects_t *objects, smlm_owner_t owner,
    const smlm_decode_place_t *place)
{
	objects->pending.owner = owner;
	objects->pending.received = *place;
}

void
smlm_message_walk_end(smlm_objects_t *objects)
{
	const smlm_pending_kind_t kind = objects->pending.owner.kind;

	if (kind == SMLM_PENDING_MESSAGE || kind == SMLM_PENDING_RECEIVE)
		objects->pending.owner.kind = PENDING_NONE;
}

bool
smlm_collection_phase(const smlm_objects_t *objects,
    smlm_sched_collector_step_t *phase)
{
	if (!collection_pending(objects))
		return (false);
	*phase = phase_of(objects->pending.collection.stage);
	return (true);
}

/*
 * The phase of the collector figures that stage belongs to: marking clears
 * the bitmap, takes the roots and pays the walks; computing fills the block
 * table; updating takes the roots again and the marked heap objects; the
 * slide moves.  STAGE_NONE, at which no collection is pending, is given
 * marking's.
 */
static smlm_sched_collector_step_t
phase_of(stage_t stage)
{
	switch (stage) {
	case STAGE_NONE:
	case STAGE_CLEAR:
	case STAGE_TOP:
	case STAGE_FRAMES:
	case STAGE_SCRATCH:
	case STAGE_WALK:
		break;
	case STAGE_COMPUTE:
		return (SMLM_SCHED_COLLECTOR_STEP_COMPUTE);
	case STAGE_UPDATE_TOP:
	case STAGE_UPDATE_FRAMES:
	case STAGE_UPDATE_SCRATCH:
	case STAGE_UPDATE_HEAP:
		return (SMLM_SCHED_COLLECTOR_STEP_UPDATE);
	case STAGE_SLIDE:
		return (SMLM_SCHED_COLLECTOR_STEP_SLIDE);
	}
	return (SMLM_SCHED_COLLECTOR_STEP_MARK);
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

/* The header that a creation wrote at block word at. */
static smlm_header_t
object_header(const collector_t *c, uint32_t at)
{
	return ((smlm_header_t){ .raw = c->objects->block[at] });
}

/*
 * Where the objects of the shape of header hold references.  Packed elements,
 * an array of elements of no slot and the records of a scope hold none.  The
 * step keeps the answers for the two shapes asked for last, since a heap has
 * many objects of few shapes; so the next call may overwrite what this one
 * gave.
 */
static const references_t *
references_of(collector_t *c, smlm_header_t header)
{
	const smlm_shape_id_t shape = smlm_header_shape(header);
	references_t *r = &c->shapes[c->recent];
	smlm_description_t d;

	if (r->id == shape.raw)
		return (r);
	c->recent ^= 1;
	r = &c->shapes[c->recent];
	if (r->id == shape.raw)
		return (r);
	*r = (references_t){ .id = shape.raw };
	if (smlm_shapes_describe(c->objects->shapes, shape, &d) &&
	    !(d.element && d.element_bits > 0) && d.slots != 0) {
		r->bits = smlm_code_shape_bitmap(c->objects->code, d.stated_by,
		    0);
		r->stated_by = d.stated_by;
		r->writable = d.writable;
		/* The usual bitmap is one word, which tells at once. */
		r->slots = d.slots <= 32 && r->bits == 0 ? 0 : d.slots;
	}
	return (r);
}

/*
 * Moves *index, a payload index of the object whose header is at block word
 * at, to the first word from there on that holds a reference, and returns
 * true; or, where none of the next STRETCH words does, past them or to the
 * payload's end, and returns false.  It reads a word of the bitmap for the
 * words it covers and not each word's bit.
 */
static bool
next_reference(collector_t *c, uint32_t at, uint32_t *index)
{
	const smlm_header_t header = object_header(c, at);
	const uint32_t size = smlm_header_size(header);
	const references_t *r = references_of(c, header);
	uint32_t i = *index, slot, word, left;
	uint32_t end = size - i > STRETCH ? i + STRETCH : size;

	while (r->slots != 0 && i < end) {
		slot = i < r->slots ? i : r->slots == 1 ? 0 : i % r->slots;
		word = (slot < 32 ? r->bits : smlm_code_shape_bitmap(
		    c->objects->code, r->stated_by, slot / 32)) >> slot % 32;
		if (word != 0) {
			i += (uint32_t)__builtin_ctz(word);
			if (i >= end)
				break;
			*index = i;
			return (true);
		}
		left = 32 - slot % 32;
		i += left < r->slots - slot ? left : r->slots - slot;
	}
	*index = end;
	return (false);
}

/*
 * Goes through the bitmap from the bit of block word *at, a heap word below
 * the original frontier, over at most RUN of its words:
 * the block word of the first marked word there, or NONE with *at moved to
 * the first word not looked at, which may lie at or above the original
 * frontier.  Bits at and above the original frontier are clear, and marking
 * marks objects whole, so from the end of an object or of the live prefix the
 * first marked word found is a header.  The seeded fault
 * SMLM_OBJECT_SEED_RUN_SKIPS leaves out the word after a run without a mark.
 */
static uint32_t
marked_from(const collector_t *c, uint32_t *at)
{
	const uint32_t first = c->objects->heap.at;
	const uint32_t words = smlm_start_map_words(c->s->original);
	uint32_t h = *at - first, w = h / 32;
	uint32_t word = c->bits[w] >> h % 32 << h % 32;
	uint32_t end = words - w > RUN ? w + RUN : words;

	while (word == 0) {
		if (++w == end) {
#ifdef SMLM_OBJECT_SEED_RUN_SKIPS
			w += w < words ? 1 : 0;
#endif
			*at = first + w * 32;
			return (NONE);
		}
		word = c->bits[w];
	}
	return (first + w * 32 + (uint32_t)__builtin_ctz(word));
}

/* Moves the collection to the stage declared after its own. */
static void
next_stage(collection_t *s)
{
	s->stage = (stage_t)(s->stage + 1);
}

/*
 * Whether the collection updates: the stages that share marking's walks of
 * the frames and the scratch then replace each word they visit by its
 * destination instead of marking from it.
 */
static bool
updating(const collection_t *s)
{
	return (s->stage >= STAGE_UPDATE_TOP);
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
		for (uint32_t n = 0; n < RUN &&
		    s->cursor < smlm_start_map_words(s->original); n++)
			c->bits[s->cursor++] = 0;
		if (s->cursor >= smlm_start_map_words(s->original))
			s->stage = STAGE_TOP;
		return (UNIT_MORE);
	case STAGE_TOP:
	case STAGE_UPDATE_TOP:
		return (top_frame(c));
	case STAGE_FRAMES:
	case STAGE_SCRATCH:
	case STAGE_WALK:
		return (mark_unit(c));
	case STAGE_COMPUTE:
		compute_unit(c);
		return (UNIT_MORE);
	case STAGE_UPDATE_FRAMES:
		return (frame_unit(c));
	case STAGE_UPDATE_SCRATCH:
		return (scratch_unit(c));
	case STAGE_UPDATE_HEAP:
		return (update_heap_unit(c));
	case STAGE_SLIDE:
		return (slide_unit(c));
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
 * the bitmap holds.  Only a walk and the stages after marking read payload
 * bits, and none of them runs before every fill is done.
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
 * Goes on in the payload of the top entry's object from index seek, to the
 * next reference or past the payload's end.  There the reference that the
 * entry found before is followed, after the entry has taken the new one or,
 * past the end, been given up: so an entry is given up before its last
 * reference is followed, and a list holds one entry and a tree as many as its
 * depth.  The first reference of an object has none before it, so that unit
 * goes on to the next; a unit crosses two stretches and follows one reference
 * at most.
 */
static unit_outcome_t
trace_unit(collector_t *c)
{
	collection_t *s = c->s;
	uint32_t *top = c->stack + 2 * (s->depth - 1);
	const uint32_t at = top[0], size = smlm_header_size(object_header(c, at));
	uint32_t follow;
	bool found;

	do {
		found = next_reference(c, at, &s->seek);
		if (!found && s->seek < size)
			return (UNIT_MORE);
		follow = top[1];
		if (found)
			top[1] = s->seek++;
		else if (--s->depth > 0)
			/* The new top resumes after the one it has not followed. */
			s->seek = top[-1] + 1;
	} while (found && follow == NONE);
	if (follow == NONE)
		return (UNIT_MORE);
	return (mark(c, c->objects->block[at + 1 + follow], 0) ? UNIT_MORE :
	    UNIT_BOUNDS);
}

/*
 * Takes the top frame, whose function's frame size bounds its slots, for
 * marking or for the update.  Bounds for a PC that names no function or a
 * frame that leaves the stack.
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
	next_stage(c->s);
	return (UNIT_MORE);
}

/*
 * One unit of the frames' roots: visits the next slot listed in the
 * root-map word read last, marking from it or, in the update, replacing
 * it by its destination; reads the next word of the frame's root map; or
 * moves to the frame below by its call's record, which bounds that frame's
 * slots at the record slot, so no frame's visit reads the record, the
 * arguments or the results of the frame above it and each slot is visited
 * once.  No listed slot is a record, so the update leaves the records as
 * marking read them.  Past the bottom frame come the scratch's roots.
 * Bounds for a record whose slot reaches below the stack.  The seeded
 * fault SMLM_OBJECT_SEED_TOP_FRAME_ONLY visits the top frame alone, and
 * SMLM_OBJECT_SEED_SLOT_KEPT marks from the last slot of a word of a map but
 * leaves it as it is in the update.
 */
static unit_outcome_t
frame_unit(collector_t *c)
{
	collection_t *s = c->s;
	smlm_frame_record_t record;
	uint32_t slot, *word;

	if (s->slots != 0) {
		slot = (s->map_word - 1) * 32 + (uint32_t)__builtin_ctz(s->slots);
		s->slots &= s->slots - 1;
		word = c->frames->stack + s->base + slot;
		if (!updating(s))
			return (mark(c, *word, NONE) ? UNIT_MORE : UNIT_BOUNDS);
#ifdef SMLM_OBJECT_SEED_SLOT_KEPT
		if (s->slots == 0)
			return (UNIT_MORE);
#endif
		*word = destination(c, *word);
		return (UNIT_MORE);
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
		begin_scratch(c);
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
 * Ends a frames stage and begins its scratch stage at the scratch's
 * start, so that the walk visits the objects of every open region,
 * outermost first.  The seeded fault SMLM_OBJECT_SEED_INNERMOST_ONLY
 * begins it at the innermost region's mark instead.
 */
static void
begin_scratch(collector_t *c)
{
	collection_t *s = c->s;

	next_stage(s);
	s->cursor = c->objects->scratch.at;
#ifdef SMLM_OBJECT_SEED_INNERMOST_ONLY
	if (c->objects->regions != NULL && c->objects->regions->depth > 0)
		s->cursor += c->objects->regions->marks[
		    c->objects->regions->depth - 1].bump / SMLM_IMAGE_WORD_BYTES;
#endif
	s->field = NONE;
}

/*
 * One unit of the scratch's roots, which are the reference words of the
 * scratch objects, for marking or for the update: reads the header of the
 * next scratch object, or does one unit of that object's fields.  A
 * scratch object takes no stack entry, so marking from the scratch needs
 * none even where there is no heap and no stack.  After the last object
 * come the walks owed, or after the update's, the heap's objects.
 *
 * The walk ends at the scratch's frontier, the innermost region's bump
 * offset, so it visits no object that a region already left held.  Below
 * the frontier the scratch is a run of whole objects from its start;
 * Bounds for a size that leaves it or an object the collector's access
 * refuses, so the update, which changes no header, finds the objects that
 * marking found.  Reading a header sets the limit below which lie the
 * scratch objects its fields may name (mark()).
 *
 * The seeded fault SMLM_OBJECT_SEED_NO_SCRATCH_WALK visits no scratch
 * object.
 */
static unit_outcome_t
scratch_unit(collector_t *c)
{
	const smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	collection_t *s = c->s;
	uint32_t end = frontier(c->objects, SMLM_SPACE_SCRATCH), at = s->cursor;
	uint32_t size;
	const references_t *r;
	smlm_object_t o;

#ifdef SMLM_OBJECT_SEED_NO_SCRATCH_WALK
	at = end;
#endif
	if (s->field != NONE)
		return (field_unit(c, at));
	if (at >= end) {
		next_stage(s);
		/* The update's heap stage reads the bitmap from the heap's start. */
		s->cursor = c->objects->heap.at;
		return (UNIT_MORE);
	}
	size = smlm_header_size(object_header(c, at));
	if (size > end - at - 1 || !resolve_word(c->objects,
	    at * SMLM_IMAGE_WORD_BYTES, &any, &o))
		return (UNIT_BOUNDS);
	r = references_of(c, object_header(c, at));
	if (r->slots == 0) {
		s->cursor = at + 1 + size;
		return (UNIT_MORE);
	}
	s->field = 0;
	s->below = r->writable ? 0 : at;
	return (UNIT_MORE);
}

/*
 * One unit of the fields of the object whose header is at block word at, a
 * scratch object or a marked heap object, field its payload index examined
 * next: crosses the stretch without a reference from there and, at a
 * reference that ends it, marks from it or, in the update, replaces it by
 * its destination.  The unit that comes to the payload's end moves cursor
 * past the object.
 */
static unit_outcome_t
field_unit(collector_t *c, uint32_t at)
{
	collection_t *s = c->s;
	const uint32_t size = smlm_header_size(object_header(c, at));
	bool kept = true;
	uint32_t index;

	if (next_reference(c, at, &s->field)) {
		index = s->field++;
		if (updating(s))
			update_field(c, at, index);
		else
			kept = mark(c, c->objects->block[at + 1 + index],
			    s->below);
	}
	if (s->field == size) {
		s->cursor = at + 1 + size;
		s->field = NONE;
	}
	return (kept ? UNIT_MORE : UNIT_BOUNDS);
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
	uint32_t end = c->objects->heap.at + s->original, at;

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
	at = marked_from(c, &s->walk);
	if (at == NONE)
		return (UNIT_MORE);
	s->walk = at + 1 + smlm_header_size(object_header(c, at));
	/*
	 * The stack is empty, and holds one entry at least: a walk is owed only
	 * by a heap object, and an object memory with a heap has a stack.
	 */
	if (references_of(c, object_header(c, at))->slots != 0)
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
	next_stage(c->s);
	c->s->cursor = 0;
	c->s->prefix = c->s->original;
	return (UNIT_MORE);
}

/*
 * One unit of computing: the count of bitmap word cursor's block, the
 * marked words below it, from the block before; and the end of the live
 * prefix if it lies in this word, the first unmarked word.  The unit that
 * finds every word below the original frontier counted ends computing.
 */
static void
compute_unit(collector_t *c)
{
	collection_t *s = c->s;
	uint32_t b = s->cursor, gap;

	if (b < smlm_start_map_words(s->original)) {
		c->blocks[b] = b == 0 ? 0 : c->blocks[b - 1] +
		    (uint32_t)__builtin_popcount(c->bits[b - 1]);
		if (s->prefix == s->original && c->bits[b] != UINT32_MAX) {
			gap = b * 32 + (uint32_t)__builtin_ctz(~c->bits[b]);
			if (gap < s->prefix)
				s->prefix = gap;
		}
		s->cursor = b + 1;
	}
	if (s->cursor >= smlm_start_map_words(s->original))
		next_stage(s);
}

/*
 * One unit of the update of the marked heap objects: goes through a run of
 * the bitmap for the next object's header and does one unit of its fields, if
 * it has any, or does the next unit of its fields.
 * The unit that finds none below the original frontier ends the update and
 * begins the slide, moving the heap's frontier back to the end of the live
 * prefix, where the first object that moves goes.
 */
static unit_outcome_t
update_heap_unit(collector_t *c)
{
	collection_t *s = c->s;
	smlm_objects_t *objects = c->objects;
	smlm_header_t header;
	uint32_t at;

	if (s->field != NONE)
		return (field_unit(c, s->cursor));
	if (s->cursor >= objects->heap.at + s->original) {
		next_stage(s);
		publish(objects, SMLM_SPACE_HEAP, objects->heap.at + s->prefix);
		s->cursor = heap_frontier(objects);
		s->move = 0;
		return (UNIT_MORE);
	}
	at = marked_from(c, &s->cursor);
	if (at == NONE)
		return (UNIT_MORE);
	header = object_header(c, at);
	if (references_of(c, header)->slots == 0) {
		s->cursor = at + 1 + smlm_header_size(header);
		return (UNIT_MORE);
	}
	s->cursor = at;
	s->field = 0;
	return (field_unit(c, at));
}

/*
 * One unit of the slide: unless an object is in progress, goes through a run
 * of the bitmap for the next above the live prefix and takes its words from
 * its header; and moves the next chunk of the object, up to CHUNK words in
 * ascending order, to the frontier with their start bits.  Its destination is
 * at or below its source, so word k of the object is written at or below
 * where word k was read: a word written was read already, by this chunk or
 * one before it, of its own object or of one before it, and the header of the
 * next object is intact when the slide reads it.  The unit that moves an
 * object's last chunk publishes it; the unit that finds no object left ends
 * the collection and counts it.
 * The seeded fault SMLM_OBJECT_SEED_HEADER_REREAD takes the object's words
 * from its source header again at every chunk, which a word moved before
 * may have overwritten; it keeps the move below the original frontier.
 */
static unit_outcome_t
slide_unit(collector_t *c)
{
	collection_t *s = c->s;
	smlm_objects_t *objects = c->objects;
	uint32_t end = objects->heap.at + s->original, at, to, last;
	uint32_t *from, *into;

	if (s->move == 0) {
		if (s->cursor >= end) {
			count_collection(objects, s->live);
			return (UNIT_THERE);
		}
		at = marked_from(c, &s->cursor);
		if (at == NONE)
			return (UNIT_MORE);
		s->cursor = at;
		s->move = 1 + smlm_header_size(object_header(c, at));
		s->moved = 0;
	}
#ifdef SMLM_OBJECT_SEED_HEADER_REREAD
	s->move = 1 + smlm_header_size(object_header(c, s->cursor));
	if (s->move > end - s->cursor)
		s->move = end - s->cursor;
	if (s->move <= s->moved)
		s->move = s->moved + 1;
#endif
	to = heap_frontier(objects);
	last = s->move - s->moved > CHUNK ? s->moved + CHUNK : s->move;
	map_words(objects->block + objects->heap.map_at,
	    to + s->moved - objects->heap.at, last - s->moved, s->moved == 0);
	from = objects->block + s->cursor;
	into = objects->block + to;
	/* A few words: unrolling them costs more than it saves. */
#pragma clang loop unroll(disable) vectorize(disable)
	for (uint32_t w = s->moved; w < last; w++)
		into[w] = from[w];
	s->moved = last;
	if (s->moved == s->move) {
		publish(objects, SMLM_SPACE_HEAP, to + s->move);
		s->cursor += s->move;
		s->move = 0;
	}
	return (UNIT_MORE);
}

/*
 * Marks the heap object that the reference word names, if it is one not
 * yet marked: its words counted live, the bits of its words set that lie in
 * the header's word of the bitmap and the others owed to the fill units that
 * come next, and if it may hold a reference a stack entry for it, or where
 * the stack is full the walk it owes, unless the walk under way reaches it:
 * an object at or above the end of the object that walk took.  Null and the
 * image need nothing.
 *
 * A scratch object needs nothing but the invariant Older, which marking
 * asserts in every build: the word may name only a scratch object whose
 * header lies below block word below.  A frame slot may name any (below
 * NONE); a heap object and an object of a writable kind none (below 0); a
 * scratch object of another kind only one allocated before it (below its
 * own header), which lies below it, since the scratch is allocated upward
 * from its start and only the innermost region allocates.  So the check is
 * one comparison, on a word that names a scratch object.  The seeded fault
 * SMLM_OBJECT_SEED_NO_OLDER lets every word name any scratch object.
 *
 * False for a word the collector's access refuses or one that breaks
 * Older; either faults the collecting process with Bounds.
 */
static bool
mark(collector_t *c, uint32_t word, uint32_t below)
{
	const smlm_access_t any = { .kind = SMLM_ACCESS_COLLECTOR };
	collection_t *s = c->s;
	smlm_object_t o;
	uint32_t h, words, n;

#ifdef SMLM_OBJECT_SEED_NO_OLDER
	below = NONE;
#endif
	if (word == 0)
		return (true);
	if (!resolve_word(c->objects, word, &any, &o))
		return (false);
	if (o.space != SMLM_SPACE_HEAP)
		return (o.space != SMLM_SPACE_SCRATCH || o.at < below);
	h = o.at - c->objects->heap.at;
	/* The header's bit, set here, marks the object once whatever follows. */
	if (map_has(c->bits, h))
		return (true);
	words = 1 + o.size;
	n = 32 - h % 32 < words ? 32 - h % 32 : words;
	c->bits[h / 32] |= UINT32_MAX >> (32 - n) << h % 32;
	s->fill = h + n;
	s->fill_end = h + words;
	s->live += words;
	if (references_of(c, object_header(c, o.at))->slots == 0)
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
 * The word that names, once the slide has moved it, the object that word
 * names: for a word of the heap below the original frontier, the start of
 * the heap plus the marked words below it, its block's count and the marked
 * bits below it in its word; any other word, null and a reference to the
 * scratch or the image, as it is.  The update passes only words that
 * marking resolved, so a word of the heap names the header of a marked
 * object.  Defined for every word, it reads only the working memory below
 * the original frontier, and has nothing to refuse.  The seeded fault
 * SMLM_OBJECT_SEED_DESTINATION_PAST puts every destination a word higher.
 */
static uint32_t
destination(const collector_t *c, uint32_t word)
{
	uint32_t w = word / SMLM_IMAGE_WORD_BYTES, h, to;

	if (word >> SMLM_IMAGE_IMAGE_REFERENCE_BIT != 0 ||
	    w < c->objects->heap.at || w - c->objects->heap.at >= c->s->original)
		return (word);
	h = w - c->objects->heap.at;
	to = (c->objects->heap.at + c->blocks[h / 32] +
	    (uint32_t)__builtin_popcount(c->bits[h / 32] &
	    ((UINT32_C(1) << h % 32) - 1))) * SMLM_IMAGE_WORD_BYTES;
#ifdef SMLM_OBJECT_SEED_DESTINATION_PAST
	to += SMLM_IMAGE_WORD_BYTES;
#endif
	return (to);
}

/*
 * The object whose header is at block word at, for the update to write: a
 * scratch object that the scratch walk found whole below the scratch's
 * frontier, or a heap object that the bitmap marks, whole below the
 * original frontier.  Either is in the block's spaces, so the update needs
 * no resolver to write it.
 */
static writable_t
collected(const collector_t *c, uint32_t at)
{
	smlm_header_t header = { .raw = c->objects->block[at] };

	return ((writable_t){ .words = c->objects->block + at,
	    .object = { .space = at >= c->objects->heap.at &&
	    at < c->objects->heap.at + c->objects->heap.words ?
	    SMLM_SPACE_HEAP : SMLM_SPACE_SCRATCH, .at = at,
	    .shape = smlm_header_shape(header),
	    .size = smlm_header_size(header) } });
}

/*
 * Replaces reference field index of the object whose header is at block
 * word at, as collected() takes it, by its destination, through the writing
 * funnel.  The field's word is one that marking resolved, and nothing here
 * can refuse it.  The seeded fault SMLM_OBJECT_SEED_FIELD_KEPT leaves the
 * fields of the heap as they are, and SMLM_OBJECT_SEED_SCRATCH_KEPT those of
 * the scratch.
 */
static void
update_field(collector_t *c, uint32_t at, uint32_t index)
{
	writable_t object = collected(c, at);

#ifdef SMLM_OBJECT_SEED_FIELD_KEPT
	if (object.object.space == SMLM_SPACE_HEAP)
		return;
#endif
#ifdef SMLM_OBJECT_SEED_SCRATCH_KEPT
	if (object.object.space == SMLM_SPACE_SCRATCH)
		return;
#endif
	put_word(object, 1 + index, destination(c, object.words[1 + index]));
}

#ifdef SMLM_STRESS_COLLECT
/*
 * Where the next move takes the heap: a changing number of words down, or
 * from too near its lowest place to its highest (SMLM_SHIFT_ROOM()).
 */
static uint32_t
next_place(const smlm_objects_t *objects)
{
	uint32_t down = 1 + (uint32_t)(objects->collections.count %
	    SMLM_SHIFT_MOST);

	if (objects->heap.at - objects->heap_lowest < down)
		return (objects->heap_lowest + objects->heap_shift);
	return (objects->heap.at - down);
}

/*
 * Moves the whole heap, just collected, to its next place, so that no
 * address from before the collection names the object it named, whether the
 * collection moved the object or not, and poisons the words left.  The start
 * map, whose bits are of words of the heap, stays as it is.
 *
 * The reference words are the collection's own, and its update rewrites
 * them: over a bitmap in which every word is marked, and a block table whose
 * counts are too high by the distance, destination() gives each word of the
 * heap the word that far on.  A root that the collection misses, this misses
 * too, and leaves an address that is wrong.  The units are no step's: the
 * process pays nothing for them, and nothing counts them.
 */
static void
shift_heap(collector_t *c)
{
	smlm_objects_t *objects = c->objects;
	collection_t *s = c->s;
	uint32_t from = objects->heap.at, to = next_place(objects);
	uint32_t used = objects->near[NEAR_HEAP].used, h;

	for (h = 0; h < smlm_start_map_words(used); h++) {
		c->bits[h] = UINT32_MAX;
		c->blocks[h] = to - from + h * 32;
	}
	h = s->original;
	s->original = used;
	s->prefix = used;
	s->stage = STAGE_UPDATE_TOP;
	/* Marking took these frames, so no unit refuses one. */
	while (s->stage != STAGE_SLIDE)
		if (collect_unit(c) != UNIT_MORE)
			__builtin_trap();
	__builtin_memmove(objects->block + to, objects->block + from,
	    (size_t)used * SMLM_IMAGE_WORD_BYTES);
	for (uint32_t w = from; w < from + h; w++)
		if (w < to || w - to >= used)
			objects->block[w] = SMLM_SHIFT_POISON;
	objects->heap.at = to;
	objects->near[NEAR_HEAP].first = to;
	objects->near[NEAR_HEAP].words = objects->block + to;
	objects->heap_words = objects->block + to;
}
#endif

/*
 * Whether the object found is one the access accepts, for an access that
 * reads the object's description (accepts() names them); the spaces were
 * judged already.
 */
bool
smlm_accepts_described(const smlm_objects_t *objects,
    const smlm_access_t *access, const smlm_object_t *object)
{
	smlm_description_t d;
	smlm_shape_t named;

	if (!smlm_shapes_describe(objects->shapes, object->shape, &d) || !d.table)
		return (false);
	switch (access->kind) {
	case SMLM_ACCESS_TAG:
#ifdef SMLM_OBJECT_SEED_TAG_ANY_KIND
		/* The seeded fault of test/CMakeLists.txt: every kind. */
		return (true);
#else
		return (d.shape.kind == SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR);
#endif
	case SMLM_ACCESS_CALL:
#ifdef SMLM_OBJECT_SEED_CALL_ANY_OBJECT
		/* A seeded fault: any table object. */
		return (true);
#else
		return (d.shape.kind == SMLM_IMAGE_SHAPE_KIND_CLOSURE);
#endif
	case SMLM_ACCESS_FREEZE:
#ifdef SMLM_OBJECT_SEED_FREEZE_ANY_OBJECT
		/* The seeded fault of test/CMakeLists.txt: any table object. */
		(void)named;
		return (true);
#else
		return (smlm_shapes_find(objects->shapes, access->shape, &named) &&
		    named.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR &&
		    object->shape.raw == named.link);
#endif
	case SMLM_ACCESS_KERNEL:
		return (d.element && (!access->writes || d.writable) &&
		    same_description(objects, &d, access));
	case SMLM_ACCESS_LOAD:
	case SMLM_ACCESS_STORE:
	case SMLM_ACCESS_OWNER:
	case SMLM_ACCESS_COLLECTOR:
		break;
	}
	return (false);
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
 * scratch's is the bump offset of the region state, a whole number of words; an
 * unbound scratch is empty.
 */
static uint32_t
frontier(const smlm_objects_t *objects, smlm_space_kind_t space)
{
	if (space == SMLM_SPACE_HEAP)
		return (heap_frontier(objects));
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
		move_heap_frontier(objects, end);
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

/* Sets or clears the start bit of word w of the object c, its header 0. */
static void
put_start(smlm_objects_t *objects, const creation_t *c, uint32_t w, bool set)
{
	const space_t *s = space_of(objects, c->space);

	map_put(objects->block + s->map_at, c->at + w - s->at, set);
}

static void
map_put(uint32_t *map, uint32_t bit, bool set)
{
	uint32_t mask;

	mask = UINT32_C(1) << bit % 32;
	map[bit / 32] = set ? map[bit / 32] | mask : map[bit / 32] & ~mask;
}
