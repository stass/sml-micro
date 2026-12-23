/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The shape table of admitted code as a by-value view, and its inline
 * decoder, for the element steps and the object memory, which read a shape
 * without a call into admission.  The decoder trusts the view's count to
 * bound its section, so a view is made by admission alone, from admitted
 * code (smlm_code_shapes).  Only admission (admission.c), the object memory
 * (object.c) and the interpreter (interp.c, which sees the view held in the
 * object memory's layout) define SMLM_ADMISSION, SMLM_OBJECT_ACCESS or
 * SMLM_INTERPRETER first and include this header: the compile seed
 * shapes_outside_owners proves that another includer fails, and the
 * build checks shape_table_chokepoint and object_access_chokepoint refuse
 * any other source that defines one of them.  Every other caller reads a
 * shape through smlm_code_shape and smlm_code_describe (admission.h).
 */

#ifndef SMLM_SHAPE_TABLE_H
#define SMLM_SHAPE_TABLE_H

#if !defined(SMLM_ADMISSION) && !defined(SMLM_OBJECT_ACCESS) && \
    !defined(SMLM_INTERPRETER)
#error "shape_table.h is admission's and the object memory's own header"
#endif

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "load.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * The shape table of admitted code: the shape section's bytes and the
 * count of its entries, each one admitted.
 */
typedef struct smlm_shapes smlm_shapes_t;

struct smlm_shapes {
	const uint8_t	*section;
	uint32_t	 count;
};

smlm_shapes_t	smlm_code_shapes(const smlm_code_t *code);

/* The bytes of the shape word word, a constant for a constant word. */
static inline uint32_t
smlm_shape_word_bytes(smlm_image_word_t word)
{
	smlm_image_word_info_t info = { .bytes = 0 };

	(void)smlm_image_word_lookup(word, &info);
	return (info.bytes);
}

/* The bytes of an entry of the table: its form word and its names word. */
static inline uint32_t
smlm_shape_entry_bytes(void)
{
	return (smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_FORM) +
	    smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_NAMES));
}

/* The field field of the shape word word. */
static inline uint32_t
smlm_shape_field(uint32_t word, smlm_image_word_field_t field)
{
	smlm_image_word_field_info_t info = { .width = 0 };

	(void)smlm_image_word_field_lookup(field, &info);
	return (smlm_bits(word, info.shift, info.width));
}

/*
 * Fills *shape with the shape of ID id of the table and returns true, or
 * returns false when the table holds no such shape: a built-in shape,
 * which no table holds, or an ID past the table.  The one reader of an
 * entry: no entry is read before its ID is bounded by the count.
 */
static inline bool
smlm_shapes_find(smlm_shapes_t table, smlm_shape_id_t id,
    smlm_shape_t *shape)
{
	const uint8_t *entry;
	uint32_t form, form_bytes, names;

	/* One compare: the difference of a built-in ID wraps past every count. */
	if (id.raw - SMLM_IMAGE_BUILTIN_SHAPES >= table.count)
		return (false);
	form_bytes = smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_FORM);
	entry = table.section + SMLM_IMAGE_SHAPE_HEAD_SIZE +
	    (size_t)(id.raw - SMLM_IMAGE_BUILTIN_SHAPES) *
	    smlm_shape_entry_bytes();
	form = smlm_load_le(entry, form_bytes);
	names = smlm_load_le(entry + form_bytes,
	    smlm_shape_word_bytes(SMLM_IMAGE_WORD_SHAPE_NAMES));
	*shape = (smlm_shape_t){
		.kind = (smlm_image_shape_kind_t)smlm_shape_field(form,
		    SMLM_IMAGE_WORD_FIELD_KIND),
		.width = smlm_shape_field(form, SMLM_IMAGE_WORD_FIELD_WIDTH),
		.bitmap_index = smlm_shape_field(form,
		    SMLM_IMAGE_WORD_FIELD_BITMAP_INDEX),
		.slots = smlm_shape_field(names, SMLM_IMAGE_WORD_FIELD_SLOTS),
		.link = smlm_shape_field(names, SMLM_IMAGE_WORD_FIELD_LINK),
	};
	return (true);
}

/*
 * Fills *form with the form of the elements of shape id, an array of the table
 * or a vector of it, whose array the vector names; false, giving nothing, for
 * every other ID.
 */
static inline bool
smlm_shapes_find_element(smlm_shapes_t table, smlm_shape_id_t id,
    smlm_element_form_t *form)
{
	smlm_shape_t shape;

	if (!smlm_shapes_find(table, id, &shape))
		return (false);
	/* Admission: a vector names an array shape of the table. */
	if (shape.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR &&
	    !smlm_shapes_find(table, smlm_shape_id(shape.link), &shape))
		return (false);
	if (shape.kind != SMLM_IMAGE_SHAPE_KIND_ARRAY)
		return (false);
	*form = smlm_element_form(&shape);
	return (true);
}

/*
 * The form that smlm_shapes_find_element() finds for the shape operand of an
 * element instruction.  An ID that names no array or vector, which admission
 * refuses, gives the largest run, so a price never falls short of the words a
 * step moves.
 */
static inline smlm_element_form_t
smlm_shapes_element(smlm_shapes_t table, smlm_shape_id_t id)
{
	smlm_element_form_t form;

	if (!smlm_shapes_find_element(table, id, &form))
		return ((smlm_element_form_t){
		    .slots = SMLM_IMAGE_ELEMENT_WORDS });
	return (form);
}

/*
 * Fills *d with the description of shape id: a built-in byte or bit string,
 * or a shape of the table; false for the records of a scope and an ID past
 * the table.
 */
static inline bool
smlm_shapes_describe(smlm_shapes_t table, smlm_shape_id_t id,
    smlm_description_t *d)
{
	smlm_image_shape_kind_info_t kind = { .writable = false };
	smlm_shape_t shape;
	smlm_shape_id_t stated_by = id;

	if (id.raw == SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING ||
	    id.raw == SMLM_IMAGE_BUILTIN_SHAPE_BIT_STRING) {
		*d = (smlm_description_t){ .element = true, .count_word = true,
		    .element_bits = id.raw ==
		    SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING ? 8 : 1 };
		return (true);
	}
	if (!smlm_shapes_find(table, id, &shape))
		return (false);
	(void)smlm_image_shape_kind_lookup((uint8_t)shape.kind, &kind);
	/* Admission: a vector names an array shape of the table. */
	if (shape.kind == SMLM_IMAGE_SHAPE_KIND_VECTOR) {
		stated_by = smlm_shape_id(shape.link);
		if (!smlm_shapes_find(table, stated_by, &shape))
			return (false);
	}
	*d = (smlm_description_t){
		.shape = shape,
		.stated_by = stated_by,
		.table = true,
		.element = shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY,
		.writable = kind.writable,
		.slots = shape.slots,
	};
	if (d->element) {
		d->element_bits = 8 * shape.width;
		/* A packed array, or one whose elements occupy no slot. */
		d->count_word = shape.width > 0 || shape.slots == 0;
	}
	return (true);
}

/*
 * The words that a step of a creation of shape id writes at most: the object
 * of a fixed payload, its header included, up to a chunk, and a whole chunk
 * of an array, whose length is a slot's value.  A fixed payload is at most the
 * header's size field, so the sum with the header does not wrap.
 */
static inline uint32_t
smlm_shapes_creation_words(smlm_shapes_t table, smlm_shape_id_t id)
{
	smlm_shape_t shape;
	uint32_t words;

	if (!smlm_shapes_find(table, id, &shape) ||
	    shape.kind == SMLM_IMAGE_SHAPE_KIND_ARRAY)
		return (SMLM_ISA_CREATION_CHUNK);
	words = shape.slots + SMLM_IMAGE_OBJECT_HEADER_WORDS;
	return (words < SMLM_ISA_CREATION_CHUNK ? words :
	    SMLM_ISA_CREATION_CHUNK);
}

#endif /* !SMLM_SHAPE_TABLE_H */
