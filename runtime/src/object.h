/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory of a process: its heap
 * and its scratch, each a space of words with a frontier and a start map,
 * and the constant section of its image; the region state, whose bump
 * offset is the scratch's frontier; the one allocation interface, which
 * alone writes a header and moves a frontier, ENTER's and LEAVE's included;
 * and the one resolver,
 * which turns a reference word into an object for an access, or into
 * nothing.
 *
 * The object memory and the region state are complete in object.c alone, so
 * no other code can move a frontier, write a start bit or a header, make a
 * creation under way look finished or reach a value being built.  The words
 * of the spaces and of their start maps lie
 * in the process block, which the caller lends for as long as the object
 * memory is used and leaves alone; the maps lie outside every space, so no
 * reference reaches them.
 *
 * The constant section and its start map are those of the admitted code
 * the object memory is made for, read-only: a reference with the image bit
 * reaches them for reading alone, and no store, element store or freeze
 * writes there.
 */

#ifndef SMLM_OBJECT_H
#define SMLM_OBJECT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "bit_write.h"
#include "bound.h"
#include "frame.h"
#include "message_place.h"
#include "smlm_image.h"
#include "units.h"

#include "smlm_isa.h"
#include "smlm_sched.h"

/*
 * A step of a creation writes at most SMLM_ISA_CREATION_CHUNK words, its
 * header first, the bound that
 * spec/isa states with the creation price; a chunk of no words would never
 * finish an object.
 */
static_assert(SMLM_ISA_CREATION_CHUNK > 0, "a creation step writes a word");

/*
 * The instruction that began a pending operation, its owner: the
 * operation's kind and the PC of the instruction's start.  Only the
 * instruction that began an operation continues it, so a step never
 * finishes another instruction's object or another collection point's
 * collection.  The object memory holds one pending operation, none, a
 * construction (a creation under way), a collection, a bulk write of the open
 * build with a chunk left or the walk of a message with a step left, so no two
 * are ever under way at once.
 */
typedef enum smlm_pending_kind {
	SMLM_PENDING_CREATION = 1,
	SMLM_PENDING_COLLECTION,
	SMLM_PENDING_BULK_WRITE,
	SMLM_PENDING_MESSAGE,
	SMLM_PENDING_RECEIVE,
} smlm_pending_kind_t;

typedef struct smlm_owner smlm_owner_t;

struct smlm_owner {
	smlm_pending_kind_t	kind;
	uint32_t		pc;
};

/*
 * A header (spec/layout/object.dl): the payload size in words in its low
 * bits, the shape ID above them and the top bit clear.  Only the allocation
 * interface makes one; the readers below take one apart.
 */
typedef struct smlm_header smlm_header_t;

struct smlm_header {
	uint32_t	raw;
};

static_assert(SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT ==
    SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS &&
    SMLM_IMAGE_OBJECT_HEADER_CLEAR_BIT ==
    SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS + SMLM_IMAGE_OBJECT_HEADER_SHAPE_BITS &&
    SMLM_IMAGE_OBJECT_HEADER_CLEAR_BIT == 31,
    "a header is the size, the shape above it and a clear top bit");

/*
 * Makes the header of an object of shape and payload size, or returns false
 * when either does not fit its field.
 */
bool		smlm_header_make(smlm_shape_id_t shape, uint32_t size,
    smlm_header_t *header);

static inline uint32_t
smlm_header_size(smlm_header_t header)
{
	return (header.raw &
	    ((UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SIZE_BITS) - 1));
}

static inline smlm_shape_id_t
smlm_header_shape(smlm_header_t header)
{
	return (smlm_shape_id(header.raw >>
	    SMLM_IMAGE_OBJECT_HEADER_SHAPE_SHIFT &
	    ((UINT32_C(1) << SMLM_IMAGE_OBJECT_HEADER_SHAPE_BITS) - 1)));
}

/* The spaces a reference reaches. */
typedef enum smlm_space_kind {
	SMLM_SPACE_HEAP = 1,
	SMLM_SPACE_SCRATCH,
	SMLM_SPACE_IMAGE,
} smlm_space_kind_t;

/*
 * Where the spaces and their start maps lie in the process block, in words
 * from its start: the heap and the scratch, each of a count of words, and
 * the start map of each, one bit per word of its space in
 * smlm_start_map_words() words.  Beside them lies the collector's working
 * memory: the mark bitmap, one bit per heap word, and the block table, one
 * word per block of 32 heap words, each smlm_start_map_words() of the heap
 * words; and the mark stack of mark_stack_entries entries of two words, at
 * least one entry where the heap has words.  The seven lie inside the
 * block, apart, and none holds word 0, whose offset is null.
 *
 * In a build that stresses the collector (SMLM_STRESS_COLLECT) the
 * heap_shift words past the heap are also its own: SMLM_SHIFT_ROOM() of
 * them, and each collection that makes its room ends by moving the whole
 * heap, its first word included, to another place among them; or 0, and the
 * heap stays where it is.  No object of a heap that moves comes back to an
 * address that it had after any of the SMLM_SHIFT_APART collections before
 * that made their room.  A process begins with its heap in the lowest place,
 * so an address kept from the process before it may name an object again.
 */
typedef struct smlm_block_layout smlm_block_layout_t;

struct smlm_block_layout {
	uint32_t	heap_at;
	uint32_t	heap_words;
	uint32_t	heap_map_at;
	uint32_t	scratch_at;
	uint32_t	scratch_words;
	uint32_t	scratch_map_at;
	uint32_t	mark_at;
	uint32_t	blocks_at;
	uint32_t	mark_stack_at;
	uint32_t	mark_stack_entries;
#ifdef SMLM_STRESS_COLLECT
	uint32_t	heap_shift;
#endif
};

#ifdef SMLM_STRESS_COLLECT
/*
 * Each move takes the heap 1 to SMLM_SHIFT_MOST words down, and from the
 * lowest place to the highest.  An object only ever moves down within its
 * heap, so on the way down its address falls at every collection.  The way
 * down takes more than SMLM_SHIFT_APART moves, whatever the heap.  Two
 * collections at most SMLM_SHIFT_APART apart, with one return to the top
 * between them, leave places that differ by the room less twice what as many
 * moves take, which is the whole heap: farther than an object can have
 * moved down within it.
 */
#define	SMLM_SHIFT_MOST		UINT32_C(7)
#define	SMLM_SHIFT_APART	UINT32_C(64)
#define	SMLM_SHIFT_ROOM(heap)	\
	((heap) + 2 * SMLM_SHIFT_MOST * SMLM_SHIFT_APART)
/*
 * The layouts differ from those of a build without the macro, so the function
 * that takes both has a name of its own: a mix of the two does not link.
 */
#define	smlm_objects_init	smlm_objects_init_moving
/* What the words that such a move leaves hold until they are written. */
#define	SMLM_SHIFT_POISON	UINT32_C(0xDEADF00D)
#endif

/* The words of the start map of a space of words words. */
static inline uint32_t
smlm_start_map_words(uint32_t words)
{
	return (words / 32 + (words % 32 != 0));
}

/* ------------------------------------------------------------ regions */

/*
 * A bump offset and a ceiling, in bytes from the start of the scratch: the
 * region state of a process, and what a region mark saves of it.  The bump
 * offset is the scratch's frontier, a whole number of words, and never above
 * the ceiling.
 */
typedef struct smlm_region_state smlm_region_state_t;

struct smlm_region_state {
	uint32_t	bump;
	uint32_t	ceiling;
};

/*
 * The region state of one process: the current bump offset and ceiling and
 * the marks in use, complete in object.c alone, so only its making, the
 * binding, ENTER, LEAVE and a creation in the scratch change it.  A process
 * holds it whether or not it has object memory; the object memory bound to
 * it reads its scratch's frontier and room from it, and keeps ENTER and
 * LEAVE from changing it while that memory collects (smlm_objects_t).
 */
typedef struct smlm_regions smlm_regions_t;

typedef struct smlm_regions_storage smlm_regions_storage_t;

/*
 * Its words (the state, the marks and the depth) and the object memory
 * bound to it, with room for the padding that a 64-bit pointer's alignment
 * puts after the odd count of words.
 */
struct smlm_regions_storage {
	_Alignas(void *) unsigned char
	    regions_only[(2 * SMLM_ISA_REGION_MARKS + 4) * sizeof(uint32_t) +
	    SMLM_ISA_REGION_MARKS * sizeof(uint16_t) + sizeof(void *)];
};

/*
 * Makes in *storage the region state of a process whose scratch is
 * scratch_bytes bytes: no region open, a bump offset of zero, the ceiling
 * scratch_bytes (lowered to the object memory's scratch when one is bound).
 */
smlm_regions_t	*smlm_regions_init(smlm_regions_storage_t *storage,
    uint32_t scratch_bytes);

/* What an entry or an exit of a region did; nothing changed but by DONE. */
typedef enum smlm_region_outcome {
	SMLM_REGION_DONE = 1,
	/*
	 * The object memory bound to the region state has an operation pending
	 * or a build open, under which no mark moves: Bounds.
	 */
	SMLM_REGION_REFUSED,
	/*
	 * Every mark is in use, or for an exit the innermost is not of what
	 * exits, a region or a scope, or there is none: RegionLimit.
	 */
	SMLM_REGION_LIMIT,
} smlm_region_outcome_t;

/*
 * ENTER limit: saves the state in a new mark and lowers the ceiling to the
 * bump offset plus the smaller of limit and the room left.
 */
smlm_region_outcome_t smlm_region_enter(smlm_regions_t *regions,
    uint32_t limit);

/*
 * LEAVE, of a mark that ENTER made: restores the state the mark saved and frees
 * it, so the scratch's frontier moves back and every object of the region is
 * gone.  In the debug profile (SMLM_PROFILE_DEBUG) it also writes SMLM_REGION_POISON into every word
 * the region released, so a read that passes the frontier's guard meets a
 * word no object holds; every other build touches no word.
 */
smlm_region_outcome_t smlm_region_leave(smlm_regions_t *regions);

/*
 * The word the debug profile leaves in released scratch: not a multiple of
 * the word size, so no reference names it, and no header a creation writes.
 */
#define	SMLM_REGION_POISON	UINT32_C(0xBADC0DE5)

smlm_region_state_t smlm_region_now(const smlm_regions_t *regions);
/* The count of marks in use, from 0 to SMLM_ISA_REGION_MARKS. */
uint32_t	smlm_region_depth(const smlm_regions_t *regions);
/*
 * Fills *saved with what the mark at level saved and returns true, or
 * returns false if no mark is in use at level (levels from 1, the
 * outermost, to the depth).
 */
bool		smlm_region_mark(const smlm_regions_t *regions, uint32_t level,
    smlm_region_state_t *saved);

/*
 * The object memory of one process; complete in object.c alone.
 *
 * While a collection is under way (smlm_collection_pending()) only the
 * collector changes it.  A creation in either space, a write to an object
 * and a region's entry or exit are refused then, changing nothing, as a
 * creation without room is: a creation's beginning answers BUSY, a region's
 * entry or exit SMLM_REGION_REFUSED, the rest false.  No creation is under way during a collection either: the object
 * memory holds one pending operation, so neither begins while the other
 * is under way, and a collection hands its creation over only as it ends.  So
 * nothing overwrites the words the slide has yet to read or changes a
 * word, a start map or a frontier that marking judged.  A start
 * (smlm_objects_bind()) is not such a change: it ends the collection under
 * way, whose heap the new process never reads.
 *
 * While a build is open (smlm_build_open()) every request that would move
 * a frontier or a region's mark is refused as well, changing nothing: a
 * creation, a second build, a collection, a region's entry and exit; and
 * every one that would move a writer's count or open or close a writer.  So
 * nothing writes over the unfinished value, which lies beyond its
 * frontier, or moves that frontier back.  Loads, stores and freezes of the
 * objects below the frontiers go on.
 */
typedef struct smlm_objects smlm_objects_t;

/*
 * A scope is a region that the opening of a scoped call on a device made.  Its
 * mark holds the word that names the device to the process, and its first object
 * is the loan descriptor, which holds that word too: a reference to it names the
 * bytes that the device's driver has lent, and no instruction writes one.
 *
 * smlm_scope_ready() says whether a scope can be opened: REFUSED as an ENTER,
 * LIMIT where no mark is free or the innermost region has no room for the
 * descriptor.  smlm_scope_open(), after a DONE with nothing between, opens the
 * scope of device, which names one of smlm_objects_devices(), and returns the
 * reference to its descriptor.  smlm_scope_innermost() fills *device with that
 * of the scope that a closing would close: REFUSED as a LEAVE, LIMIT where the
 * innermost mark is no scope's.  smlm_scope_close(), after a DONE, leaves its
 * region.
 */
smlm_region_outcome_t	smlm_scope_ready(const smlm_objects_t *objects);
uint32_t	smlm_scope_open(smlm_objects_t *objects, uint32_t device);
smlm_region_outcome_t	smlm_scope_innermost(const smlm_objects_t *objects,
    uint32_t *device);
void		smlm_scope_close(smlm_objects_t *objects);

typedef struct smlm_objects_storage smlm_objects_storage_t;

struct smlm_objects_storage {
#ifdef SMLM_STRESS_COLLECT
	_Alignas(uint64_t) unsigned char	objects_only[440];
#else
	_Alignas(uint64_t) unsigned char	objects_only[432];
#endif
};

/*
 * Makes the object memory of a block of block_words words at block, laid
 * out as layout says, with the shapes and the constant section of code,
 * into *storage, and returns true with both spaces empty; or returns false,
 * writing nothing, when the layout breaks its rule or the block is not
 * smaller than 2^31 bytes.
 */
bool		smlm_objects_init(smlm_objects_storage_t *storage,
    uint32_t *block, uint32_t block_words, const smlm_block_layout_t *layout,
    const smlm_code_t *code, smlm_objects_t **objects);

/*
 * Makes objects as smlm_objects_init() left it, for code: both spaces are empty,
 * nothing is pending and its collections count from zero.  Constant work: no
 * word of the block is read before it is written.
 */
void		smlm_objects_reset(smlm_objects_t *objects,
    const smlm_code_t *code);

/*
 * True when objects was made for code, the very admitted code (the same
 * smlm_code_t), whose shape table its accesses read.
 */
bool		smlm_objects_for(const smlm_objects_t *objects,
    const smlm_code_t *code);

/* The admitted code whose shapes and constants the accesses of objects read. */
const smlm_code_t *smlm_objects_code(const smlm_objects_t *objects);

/*
 * Binds objects, made for some admitted code, to copy, a copy of that code
 * (smlm_code_copy) that lives as long as objects is used: the process
 * start's, so the caller's code need not outlive the start, and a second
 * start with the same object memory, which names the caller's code, is
 * refused (smlm_objects_for).  Binds it also to regions, a region state
 * with no region open and a bump offset of zero, which lives as long: its
 * bump offset becomes the scratch's frontier, and its ceiling is lowered to
 * the end of the scratch where it lies beyond, so no creation that the
 * ceiling admits leaves the scratch.  Until it is bound, the scratch of
 * objects is empty and has no room.
 */
void		smlm_objects_bind(smlm_objects_t *objects,
    const smlm_code_t *copy, smlm_regions_t *regions);

/*
 * Gives objects, just bound, the devices of its process: the rows that the
 * words which name them count, the first at devices, or null for none.  They
 * stay as long as objects is used, and a loan descriptor's bytes are what the
 * row of its device says is lent.
 */
void		smlm_objects_devices(smlm_objects_t *objects,
    const smlm_held_t *devices);

/*
 * What the resolver or a creation found: the object's space, the word
 * offset of its header in the block or in the constant section, its shape
 * and its payload size in words.  It is a report, true when given: no
 * function reads or writes an object through one, so a report kept past a
 * freeze or made up by its holder reaches nothing.  Every read and write of
 * a payload word resolves its reference word in the same call.
 */
typedef struct smlm_object smlm_object_t;

struct smlm_object {
	smlm_space_kind_t	space;
	uint32_t		at;
	smlm_shape_id_t		shape;
	uint32_t		size;
};

/* The reference word of an object: its byte offset, bit 31 for the image. */
uint32_t	smlm_object_word(const smlm_object_t *object);

/*
 * The frontier of the space, in words from the start of the block: below
 * it lie complete objects only.
 */
uint32_t	smlm_frontier(const smlm_objects_t *objects,
    smlm_space_kind_t space);

/* ------------------------------------------------------------ allocation */

/*
 * True when words words are free beyond the frontier of the heap, before
 * its end: the test of RESERVE, in one
 * checked addition.  It writes nothing and reserves nothing; each
 * allocation tests its own room again (smlm_create_begin).
 */
bool		smlm_heap_has_room(const smlm_objects_t *objects, uint32_t words);

/* True when a creation is under way: the process's pending construction. */
bool		smlm_creation_pending(const smlm_objects_t *objects);

typedef enum smlm_create_outcome {
	/* The creation is under way: step it until it is done. */
	SMLM_CREATE_STARTED = 1,
	/*
	 * A creation or a collection is under way already, or a build is open;
	 * nothing changed.
	 */
	SMLM_CREATE_BUSY,
	/*
	 * No allocation creates this: a records-of-a-scope shape, a shape the
	 * code does not hold, the image as a space, or a source that is not
	 * one element or the whole payload of the shape.
	 */
	SMLM_CREATE_REFUSED,
	/*
	 * The count is negative, or the bits of a build are no whole count of
	 * its shape's elements: Bounds.
	 */
	SMLM_CREATE_BAD_COUNT,
	/*
	 * At a collection point (smlm_create_at_point()): the room was short
	 * or the object memory collects at every collection point, so a
	 * collection is pending that hands the creation over when it ends.
	 */
	SMLM_CREATE_COLLECTING,
	/* Above the limit of the shape: ObjectTooLarge. */
	SMLM_CREATE_TOO_LARGE,
	/*
	 * No room in the space now: HeapLimit; RegionLimit in the scratch,
	 * whose room ends at the ceiling.
	 */
	SMLM_CREATE_NO_ROOM,
} smlm_create_outcome_t;

/*
 * Begins the creation of an object of shape in space, of count elements
 * when the shape has an element description (ignored for a bitmap shape),
 * with its payload taken from a source of source_words words in every
 * step: none, for an object of zeros and nulls; the shape's payload words,
 * for a bitmap shape; one element's slots, for a run of slots; or one word
 * whose low element bits every packed element takes, for a packed object.
 * The size is derived from the count, and the room tested in one checked
 * addition, before anything is written; the outcomes are tested in the
 * order of the enumeration.
 * The creation records owner, the instruction that began it.
 */
smlm_create_outcome_t smlm_create_begin(smlm_objects_t *objects,
    smlm_owner_t owner,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words);

/*
 * smlm_create_begin() of a heap object at a collection point, the process
 * stopped there with frames *frames: where the room is short, or the
 * object memory collects at every collection point, it begins instead a
 * collection of the object's words, owned by the collection kind at
 * owner's PC, which carries the validated creation and makes it the
 * pending construction, owned by owner, in its finishing step
 * (smlm_collection_step()).  SMLM_CREATE_COLLECTING then; NO_ROOM where no
 * collection can leave the room (a request larger than the heap); else
 * as smlm_create_begin(), whose refusals come before any collection.
 */
smlm_create_outcome_t smlm_create_at_point(smlm_objects_t *objects,
    smlm_owner_t owner, const smlm_frames_t *frames, smlm_shape_id_t shape,
    int32_t count, uint32_t source_words);

/*
 * The outcome of smlm_create_begin() for a process without object memory,
 * which has no room in any space; shape is a shape of code: the refusals
 * that come before any room, in the same order, else SMLM_CREATE_NO_ROOM.  It
 * begins nothing, so it never answers STARTED, BUSY or COLLECTING.
 */
smlm_create_outcome_t smlm_create_without_objects(const smlm_code_t *code,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t count,
    uint32_t source_words);

typedef enum smlm_step_outcome {
	/* The step wrote its chunk; the object does not exist yet. */
	SMLM_CREATE_MORE = 1,
	/* The step wrote the last word and moved the frontier past it. */
	SMLM_CREATE_DONE,
	/* No creation is under way. */
	SMLM_CREATE_IDLE,
	/* The creation under way is another instruction's; nothing written. */
	SMLM_CREATE_NOT_OWNER,
} smlm_step_outcome_t;

/*
 * Writes the next chunk of the creation beyond the frontier, with the
 * start bit of every word it writes, from source (source_words words, read
 * in this step only, NULL when none), if owner began it; a creation that
 * another instruction began is left as it is.  The step that writes the
 * last word moves the frontier past the object, fills *object and ends
 * the creation.
 */
smlm_step_outcome_t smlm_create_step(smlm_objects_t *objects,
    smlm_owner_t owner, const uint32_t *source, smlm_object_t *object);

/*
 * The creation in the scratch, of shape id, that one step makes whole: that of
 * smlm_create_begin() and one smlm_create_step(), with nothing kept between
 * them.  source is an array's first element, repeated count times, or the
 * payload of any other shape, whose count is ignored.  Writes the object, moves
 * the frontier past it, writes its reference to *word, which may lie among the
 * source, and returns true.  Returns false, having changed nothing, for an
 * object of more than a chunk, a lack of room and a creation that
 * smlm_create_begin() refuses.
 */
bool		smlm_create_in_region(smlm_objects_t *objects,
    smlm_shape_id_t id, uint32_t count, const uint32_t *source,
    uint32_t *word);

/*
 * Ends the creation under way, if any, without its object: the frontier
 * has not moved, so nothing reads the words it wrote.
 */
void		smlm_create_abandon(smlm_objects_t *objects);

/* ------------------------------------------------------------ builds */

/*
 * The open build: the one value of bytes or bits that a process has begun
 * and not finished, state of the process like an open region, and no
 * pending operation.  It is written beyond the frontier of its space, from
 * its first bit to its last, so nothing resolves to it; the seal publishes
 * it.  Beginning one names the space; every later step acts on the build
 * that is open, whichever instruction began it.  A bulk write is a pending
 * operation between its chunks, and only the instruction that began it
 * goes on with it.
 */

/*
 * Opens the build of a value of bits bits in space, of the shape of a byte
 * or a bit string, with room for all of it and nothing written.  The
 * outcomes are smlm_create_begin()'s, in its order, STARTED saying that the
 * build is open; REFUSED is any other shape or space.  In the heap this is
 * a collection point, where the process is stopped with frames *frames:
 * where the room is short, or the object memory collects at every
 * collection point, it answers COLLECTING, a collection owned by the
 * collection kind at frames->pc being pending, whose finishing step opens
 * the build and leaves no operation pending.  In the scratch frames is not
 * read.
 */
smlm_create_outcome_t smlm_build_begin(smlm_objects_t *objects,
    const smlm_frames_t *frames, smlm_space_kind_t space,
    smlm_shape_id_t shape, int32_t bits);

/*
 * The outcome of smlm_build_begin() for a process without object memory,
 * as smlm_create_without_objects() of smlm_create_begin().
 */
smlm_create_outcome_t smlm_build_without_objects(const smlm_code_t *code,
    smlm_space_kind_t space, smlm_shape_id_t shape, int32_t bits);

/* True while a build is open. */
bool		smlm_build_open(const smlm_objects_t *objects);

/*
 * Writes the low width bits of value, the most significant first, as the
 * next bits of the open build.  False, writing nothing, when no build is
 * open, width is not 1 to 64 or the bits pass the end of the value.
 */
bool		smlm_build_integer(smlm_objects_t *objects, uint64_t value,
    uint32_t width);

/*
 * The bits of the byte or bit string that word names, or those lent under the
 * loan descriptor that it names, all of them, where they lie now; none for a
 * word that names neither, null and a value that is still being built among
 * them.
 */
smlm_bit_source_t smlm_string_bits(const smlm_objects_t *objects,
    uint32_t word);

/*
 * One chunk (smlm_bit_write_copy()) of a bulk write of the open build: the
 * length bits of source from bit offset, or length zeros.  The first chunk
 * begins the operation; while its answer is SMLM_BULK_MORE the operation is
 * the pending one, owned by owner, and the owner's next call writes its next
 * chunk, with the length and the offset of the first.  The source is read in
 * this call only, and its address is not kept: the caller finds it again for
 * each chunk, so it may have moved since the last.  SMLM_BULK_REFUSED,
 * nothing written and nothing changed, when no build is open, another
 * operation is pending, the length passes the end of the value or the bits
 * read lie outside the source.
 */
smlm_bulk_t	smlm_build_copy(smlm_objects_t *objects, smlm_owner_t owner,
    smlm_bit_source_t source, uint32_t offset, uint32_t length);
smlm_bulk_t	smlm_build_zeros(smlm_objects_t *objects, smlm_owner_t owner,
    uint32_t length);

/*
 * Seals the open build of an object: the value lies below its frontier,
 * *object, of *bits bits, and no build is open.  False, changing nothing, when
 * no build is open, the one that is appends to a writer or the value is not
 * complete.
 */
bool		smlm_build_seal(smlm_objects_t *objects, smlm_object_t *object,
    uint32_t *bits);

/* ------------------------------------------------------------ writers */

/*
 * A writer: a block of bytes that was lent to the process, and the count of
 * the bytes written there, which only the seal of an append raises.  An
 * append is an open build whose destination is a writer: it is begun by
 * smlm_append_begin(), filled by the writes of any build, and ended by
 * smlm_append_seal().
 *
 * The words of a program name a writer by the number its opening took.  The
 * numbers of a process start at 0 and none is taken twice, so a word kept
 * from a writer that is closed names nothing.  An append looks its writer up
 * once, as it begins, and holds its place among the open ones, which no
 * request changes while a build is open.
 */

/* The writers a process may have open at once, which bounds a look-up. */
#define	SMLM_OPEN_WRITERS	4

typedef struct smlm_writer smlm_writer_t;

struct smlm_writer {
	uint8_t		*bytes;
	uint32_t	 capacity;
	uint32_t	 count;
	uint64_t	 number;
};

/*
 * The writers of one process, in storage its host lends; the fields are the
 * object memory's own.  The first `open` are open, the last opened last.
 */
typedef struct smlm_writers smlm_writers_t;

struct smlm_writers {
	uint64_t	opened;		/* the number of the next opening */
	uint32_t	open;
	smlm_writer_t	open_writers[SMLM_OPEN_WRITERS];
};

/*
 * Gives the process of objects, just started, room for its writers, none of
 * them open.  *writers stays until the process has ended.  A process begins
 * without that room, and no word of it names a writer then.
 */
void		smlm_writers_lend(smlm_objects_t *objects,
    smlm_writers_t *writers);

/*
 * Opens a writer over the capacity bytes at bytes, which nothing else uses
 * until it is closed: nothing written, *number the word that names it.
 * False, changing nothing, while a build or another operation is under way,
 * for more bytes than an int counts and where no room or no number is left.
 */
bool		smlm_writer_open(smlm_objects_t *objects, uint8_t *bytes,
    uint32_t capacity, uint64_t *number);

/*
 * Closes the writer opened last, *count the bytes written to it.  False,
 * changing nothing, while a build or another operation is under way, and
 * where none is open.
 */
bool		smlm_writer_close(smlm_objects_t *objects, uint32_t *count);

/* The count of the open writer number; false where it names none. */
bool		smlm_writer_count(const smlm_objects_t *objects,
    uint64_t number, uint32_t *count);

/*
 * Lowers the count of the open writer number to count.  False, changing
 * nothing, for a count above it, for a number that names no writer and while
 * a build or another operation is under way.
 */
bool		smlm_writer_truncate(smlm_objects_t *objects, uint64_t number,
    uint32_t count);

typedef enum smlm_append_outcome {
	/* The append is the open build. */
	SMLM_APPEND_STARTED = 1,
	/*
	 * A build or another operation is under way, the number names no
	 * writer, or bits is negative or no whole count of bytes: Bounds.
	 */
	SMLM_APPEND_REFUSED,
	/* More bytes than the block holds. */
	SMLM_APPEND_TOO_LARGE,
	/* More bytes than the block has left. */
	SMLM_APPEND_FULL,
} smlm_append_outcome_t;

/*
 * Opens the build of bits bits behind the count of the open writer number.
 * The outcomes are tested in the order of the enumeration's refusals, and
 * all but STARTED change nothing.
 */
smlm_append_outcome_t smlm_append_begin(smlm_objects_t *objects,
    uint64_t number, int32_t bits);

/*
 * Ends the append that is open: its writer counts its bytes, and no build is
 * open.  False, changing nothing, when no append is open or its value is not
 * complete.
 */
bool		smlm_append_seal(smlm_objects_t *objects);

/* ------------------------------------------------------------ batches */

/*
 * A batch: the objects of one received message, created in one step of the
 * process or several and published by one move of the frontier, or not at all.
 * It is the one creation of objects that refer to objects no frontier has
 * passed.
 *
 * A batch takes the words from the frontier on that its beginning tested, its
 * room, and writes nowhere else.  A finished object lies at the room's low
 * end, right after the one finished before it.  A constructor's object is
 * open while its fields are written, and an open object lies at the room's
 * high end, right below the one opened before it: closing the innermost moves
 * it down to the finished ones, and only then has it a reference.  So an
 * object refers only to objects that were finished before it and lie below
 * it, which is what marking asks of a scratch object, and at the cost of
 * writing the words of each constructor's object twice.  The objects open and
 * finished at any time are objects of one value, so the room of the largest
 * value is enough for both ends.
 *
 * Until smlm_batch_publish() no frontier has moved: nothing resolves to an
 * object of the batch and no collection sees one.  There is nothing to give
 * back.  The words that a published batch did not use were never taken from
 * the space, and a batch that is dropped, the record that it was made from
 * being refused, leaves no trace but words and start bits beyond the
 * frontier, which nobody reads.
 *
 * The caller makes no other request of the object memory between the batch's
 * beginning and its end, but to keep the walk whose place holds at and top
 * where that takes another step, which goes on with a batch of the same
 * fields.  They are the object memory's own otherwise.
 */
typedef struct smlm_batch smlm_batch_t;

struct smlm_batch {
	smlm_objects_t		*objects;
	smlm_space_kind_t	 space;
	uint32_t		 at;	/* the block word after the finished */
	uint32_t		 top;	/* that of the innermost open object */
};

/*
 * Begins a batch of at most words words, headers included, in the heap or the
 * scratch: SMLM_CREATE_STARTED with *batch filled; SMLM_CREATE_BUSY while an
 * operation is pending or a build is open; SMLM_CREATE_NO_ROOM where the
 * words are not free beyond the frontier (HeapLimit, or RegionLimit in the
 * scratch, whose room ends at the ceiling), as in the image they never are.
 * It changes nothing.
 */
smlm_create_outcome_t smlm_batch_begin(smlm_objects_t *objects,
    smlm_space_kind_t space, uint32_t words, smlm_batch_t *batch);

/*
 * The elements of a byte string or a vector of a batch, whose header, count
 * word and padding are written: their words, for the caller to write every
 * one, the slots of each element and the bytes of a packed one, or 0.
 */
typedef struct smlm_batch_elements smlm_batch_elements_t;

struct smlm_batch_elements {
	uint32_t	*words;
	uint32_t	 reference;	/* of the object */
	uint32_t	 slots;
	uint32_t	 width;
};

/*
 * Adds a byte string or a vector of count elements.  It is finished, so its
 * caller writes the elements before it adds or closes another object; they
 * hold no reference to an object of the batch.  False, changing nothing, for
 * another shape, a count that is not a non-negative int or an object that does not fit in
 * what is left of the room, whatever the count.
 */
bool		smlm_batch_add(smlm_batch_t *batch, smlm_shape_id_t shape,
    uint32_t count, smlm_batch_elements_t *elements);

/*
 * Opens an object of the constructor shape, *fields its payload for the caller
 * to write every word of until it is closed.  False, changing nothing, for a
 * shape with elements or that is written after its creation, or where it does
 * not fit in what is left of the room.
 */
bool		smlm_batch_open(smlm_batch_t *batch, smlm_shape_id_t shape,
    uint32_t **fields);

/* The words of the object opened last of those still open, its header too. */
uint32_t	smlm_batch_open_words(const smlm_batch_t *batch);

/* Closes the object opened last of those still open; its reference. */
uint32_t	smlm_batch_close(smlm_batch_t *batch);

/*
 * Ends the batch, no object being open: its objects exist, and the frontier is
 * right after the last.
 */
void		smlm_batch_publish(smlm_batch_t *batch);

/* ------------------------------------------------------------ collector */

typedef enum smlm_room_outcome {
	/* The words are free beyond the frontier of the heap. */
	SMLM_ROOM_THERE = 1,
	/*
	 * No collection leaves the room, the request being larger than the
	 * heap or than what marking left: HeapLimit.  No word of the process
	 * has changed.
	 */
	SMLM_ROOM_HEAP_LIMIT,
	/*
	 * Marking met a reference word that the collector's access refuses or
	 * a frame outside its stack, or a creation is under way or a build is
	 * open: Bounds.  No word of the process has changed.
	 */
	SMLM_ROOM_BOUNDS,
} smlm_room_outcome_t;

/*
 * A collection point's request for words words of the heap, made by the
 * process whose frames are *frames, stopped at the point: the room beyond
 * the frontier, with a collection run to completion first where the room
 * is short or the object memory collects at every collection point.
 *
 * The collection is a sliding mark-compact.  Marking sets a bit of the
 * mark bitmap for every word of each heap object that the roots reach: the
 * slots that the root map at each frame's PC lists below the frame's
 * bound (its function's frame size at the top, its call's record slot
 * below), then the reference fields of the scratch objects in address
 * order; each root is traced to an empty mark stack before the next.  An
 * object reached when the stack is full is marked and owes a walk of the
 * marked objects from it upward once the roots are done.  If the request
 * does not fit in what the live words leave, the collection ends there
 * with HeapLimit.  Otherwise the block table takes the count of marked
 * words below each block, so the destination of an object is the start of
 * the heap plus the marked words below it; every reference word that names
 * a heap object (listed slot, scratch field, field of a marked heap object)
 * is replaced once by its destination; and the marked objects above the
 * live prefix slide down in address order, each with its start bits, the
 * frontier past the last.  The scratch, the image, and every word of the
 * survivors but their references keep their contents.
 *
 * It begins the collection with smlm_collection_begin(), owned by the
 * collection kind at frames->pc, and runs its steps until it ends, so its
 * result is that of a collection in steps.
 */
smlm_room_outcome_t smlm_heap_make_room(smlm_objects_t *objects,
    const smlm_frames_t *frames, uint32_t words);

/*
 * Decides a collection point's request for words words of the heap: false
 * with *decided where no collection is needed or none can begin (THERE
 * when the room is there and the object memory does not collect at every
 * collection point; HEAP_LIMIT for a request larger than the heap; BOUNDS,
 * before either, while a creation or a collection is under way or a build
 * is open), nothing changed; true
 * when a collection of the request has begun, the pending operation, owned
 * by owner, which smlm_collection_step() runs.  The collection takes
 * *frames, those of the process stopped at its collection point, and its
 * steps walk them; their stack stays the process's, unchanged, until the
 * collection ends.  Beginning writes only the collection's state.
 */
bool		smlm_collection_begin(smlm_objects_t *objects,
    smlm_owner_t owner, const smlm_frames_t *frames, uint32_t words,
    smlm_room_outcome_t *decided);

/*
 * One step of the collection under way, if owner began it: at most units
 * units, and never more than the units that the generated collector
 * figures give its phase, each of a fixed bound whatever the heap holds,
 * all of one phase, the count done in *used.  A step that ends its phase stops
 * there, so the price of its phase covers it.  The collection keeps its
 * place, so the next step resumes after the last unit done and does none
 * twice.  True when the collection ended, *ended saying how (as
 * smlm_heap_make_room() would have returned), false when it goes on.  The
 * step that ends it with THERE completes the collection point: a
 * collection begun by smlm_create_at_point() leaves its creation pending;
 * every other leaves none, and one begun by smlm_build_begin() leaves its
 * build open.
 * Between its steps the process does not run, so nothing changes its
 * stack, and the object memory refuses every change but the collector's
 * (smlm_objects_t), so the update and the slide meet only the frames,
 * scratch objects and words that marking accepted and cannot end the
 * collection with BOUNDS.  With no collection under way, or one that
 * another owner began, true with BOUNDS and nothing done or changed.
 */
bool		smlm_collection_step(smlm_objects_t *objects, smlm_owner_t owner,
    uint32_t units, uint32_t *used, smlm_room_outcome_t *ended);

/*
 * True while a collection is the pending operation of objects, an object
 * memory or NULL.
 */
bool		smlm_collection_pending(const smlm_objects_t *objects);

/*
 * The phase of the next step of the collection under way, in *phase, and
 * true; false while no collection is pending.  The price of that step is
 * its phase's fuel in the generated collector figures, read from the phase
 * alone; observers read the phase without changing anything.
 */
bool		smlm_collection_phase(const smlm_objects_t *objects,
    smlm_sched_collector_step_t *phase);

/*
 * Where the process packs a message that it sends:
 * SMLM_IMAGE_GREATEST_MESSAGE_LIMIT bytes of the mark stack, whose entries a
 * collection writes before it reads them, so that it finds nothing of what a
 * send left there.  NULL while any operation is pending but a walk that owner
 * began, since a collection under way keeps its place in them, and where the
 * mark stack is smaller, which no process's is.  The room is the owner's until
 * its walk ends: no collection begins while the walk is pending.  *place is that
 * of the pending walk, or NULL.  The seeded fault
 * SMLM_OBJECT_SEED_PACK_MID_COLLECTION gives the room during a collection too.
 */
uint8_t		*smlm_objects_packing_room(smlm_objects_t *objects,
    smlm_owner_t owner, const smlm_message_place_t **place);

/*
 * The walk of a message that takes another step.  smlm_message_walk_keep()
 * makes the walk of owner, a pending operation of the kind
 * SMLM_PENDING_MESSAGE, the one of objects, which has no other pending, with
 * its place.  smlm_message_walk_end() leaves none pending, where one is.
 */
void		smlm_message_walk_keep(smlm_objects_t *objects,
    smlm_owner_t owner, const smlm_message_place_t *place);
void		smlm_message_walk_end(smlm_objects_t *objects);

/*
 * The same for the walk that decodes a message, of the kind
 * SMLM_PENDING_RECEIVE: the place of the pending one that owner began, or NULL,
 * and the walk made pending with its place, where none is but one of owner's.
 * smlm_message_walk_end() ends it too.
 */
const smlm_decode_place_t	*smlm_decode_walk_place(
    const smlm_objects_t *objects, smlm_owner_t owner);
void		smlm_decode_walk_keep(smlm_objects_t *objects,
    smlm_owner_t owner, const smlm_decode_place_t *place);

/*
 * Makes every later collection point of objects collect, whether or not
 * its room is short: the stress mode that collects at every reservation.
 */
void		smlm_objects_collect_always(smlm_objects_t *objects);

/*
 * The counts of the collections of an object memory that reached their
 * finishing step, the one that ended the slide or the one that ended
 * marking with HeapLimit: how many, the live words they found in total and
 * the most live words that one found.  Each saturates at the top of its
 * range.  No step reads them.
 */
typedef struct smlm_collections smlm_collections_t;

struct smlm_collections {
	uint64_t	count;
	uint64_t	live_words;
	uint32_t	most_live_words;
};

smlm_collections_t smlm_objects_collections(const smlm_objects_t *objects);

/* ------------------------------------------------------------ resolver */

/* The kinds of access the resolver judges. */
typedef enum smlm_access_kind {
	/*
	 * A field, element or length: exactly the named shape, by one
	 * compare; the caller names the shape operand of an admitted
	 * instruction, a table shape.
	 */
	SMLM_ACCESS_LOAD = 1,
	/* A tag: any constructor shape. */
	SMLM_ACCESS_TAG,
	/*
	 * A store: exactly the named shape, by one compare; no image.  The
	 * caller names the shape operand of an admitted store, a writable
	 * table shape.
	 */
	SMLM_ACCESS_STORE,
	/* A closure call: any closure shape. */
	SMLM_ACCESS_CALL,
	/* The freeze: the array shape the named vector shape names; no image. */
	SMLM_ACCESS_FREEZE,
	/*
	 * An operand of a bulk kernel: an array or vector shape whose element
	 * description is exactly the access's; a mutable array, outside the
	 * image, where the access writes.
	 */
	SMLM_ACCESS_KERNEL,
	/*
	 * The owner lookup of a view: a byte or a bit string, or a loan
	 * descriptor.
	 */
	SMLM_ACCESS_OWNER,
	/* The collector: any object. */
	SMLM_ACCESS_COLLECTOR,
} smlm_access_kind_t;

/*
 * An access: its kind; the shape it names (LOAD, STORE, FREEZE); and for
 * KERNEL whether it writes and the element description it moves: the
 * packed width in bytes, or 0 and the slots of an element with their
 * reference bits (bit i of word i / 32 of references).
 */
typedef struct smlm_access smlm_access_t;

struct smlm_access {
	smlm_access_kind_t	 kind;
	smlm_shape_id_t		 shape;
	bool			 writes;
	uint32_t		 width;
	uint32_t		 slots;
	const uint32_t		*references;
};

/*
 * Resolves word for the access: fills *object and returns true when word
 * names the header of an object below the frontier of a space the access
 * reaches, as that space's start map records, under a shape the access
 * accepts; returns false for anything else (null, an offset that is not a
 * multiple of four, the frame stack, the saved state, a start map, an
 * interior word, storage beyond a frontier, another shape), and the
 * access then faults with Bounds before it has any effect.  The
 * interpreter inlines the same resolver; this is it out of line, for every
 * other caller.
 */
bool		smlm_resolve(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, smlm_object_t *object);

/*
 * Resolves word for the access and reads payload word index of the object
 * into *value; returns false, reading nothing, when the resolver refuses
 * the word or index is not below the object's size.  The interpreter's
 * field load, out of line.
 */
bool		smlm_object_load(const smlm_objects_t *objects, uint32_t word,
    const smlm_access_t *access, uint32_t index, uint32_t *value);

/*
 * Resolves word for a store to the shape and writes value to payload word
 * index of the object; returns false, writing nothing, when the resolver
 * refuses the word, the shape is not a writable table shape without a
 * count word (the shapes a field store row accepts), or index is not below
 * the object's size.  The interpreter's field store, out of line, with the
 * shape judged as admission judges an STF's operand, so no caller can
 * write a count word or an immutable object through it.
 */
bool		smlm_object_store(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, uint32_t value);

/*
 * The tag load: resolves word for SMLM_ACCESS_TAG and sets *tag to the tag
 * its constructor shape states; returns false, reading nothing, when the
 * resolver refuses the word (any object not of a constructor shape).
 */
bool		smlm_object_tag(const smlm_objects_t *objects, uint32_t word,
    uint32_t *tag);

/*
 * The length: resolves word for a load of exactly the array or vector
 * shape and sets *count to its count of elements, the count word of a
 * packed object or one whose elements occupy no slot, else its payload
 * size over the slots of one element; returns false, reading nothing, when
 * the resolver refuses the word or the shape is not a table shape with an
 * element description.
 */
bool		smlm_object_length(const smlm_objects_t *objects,
    uint32_t word, smlm_shape_id_t shape, uint32_t *count);

/*
 * The element load:
 * resolves word for a load of exactly the array or vector shape and
 * writes the element at index, read unsigned, to value: a packed
 * element's bits zero-extended into value[0], or the smlm_element_slots()
 * words of a run, nothing for an element of no slot.  Returns false,
 * writing nothing, when the resolver refuses the word, the shape is not a
 * table shape with an element description, or index is not below the
 * object's count (smlm_object_length()).  word and index are
 * read before value is written, so value may hold the slots they came
 * from.
 */
bool		smlm_object_element_load(const smlm_objects_t *objects,
    uint32_t word, smlm_shape_id_t shape, uint32_t index, uint32_t *value);

/*
 * The element store: resolves word for a store to the array shape, outside
 * the image, and writes the element in value at index: of a packed element
 * only the low bits of value[0], else the smlm_element_slots() words of a
 * run.  Returns false, writing nothing, where smlm_object_element_load()
 * would or the shape is not writable.
 */
bool		smlm_object_element_store(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, uint32_t index, const uint32_t *value);

/*
 * The whole payload of an object, for a reader of many of its words: its bytes
 * in the order of the payload's words, each little-endian, where they lie now,
 * in the block or in the constant section.  They stay there until the next
 * creation, collection or exit of a region.
 *
 * smlm_constructor_read() resolves word for SMLM_ACCESS_TAG and gives the
 * object's shape and the number of its constructor.  smlm_elements_read()
 * resolves it for a load of exactly the vector shape and gives the count of
 * its elements, the slots of each (smlm_element_slots()), the width in bytes
 * of a packed one, or 0, and the bytes from the first element on.  Each
 * returns false, filling nothing, when the resolver refuses the word.
 */
typedef struct smlm_constructor smlm_constructor_t;

struct smlm_constructor {
	const uint8_t	*bytes;
	smlm_shape_id_t	 shape;
	uint32_t	 number;
};

typedef struct smlm_elements smlm_elements_t;

struct smlm_elements {
	const uint8_t	*bytes;
	uint32_t	 count;
	uint32_t	 slots;
	uint32_t	 width;
};

bool		smlm_constructor_read(const smlm_objects_t *objects,
    uint32_t word, smlm_constructor_t *constructor);
bool		smlm_elements_read(const smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t shape, smlm_elements_t *elements);

/*
 * The freeze: resolves word as the array of the vector shape vector and
 * changes the shape in its header to vector, or returns false having
 * changed nothing.
 */
bool		smlm_freeze(smlm_objects_t *objects, uint32_t word,
    smlm_shape_id_t vector);

#endif
