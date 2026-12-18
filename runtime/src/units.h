/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The units that the runtime's interfaces keep apart.  Each is a struct of
 * one integer, so a value of one unit passed or stored where another is
 * expected fails to compile, and a bare integer becomes one only by an
 * explicit wrap: the function named after its type, or braces in generated
 * data.  In an initializer C would let a bare integer fill the struct's one
 * member without braces; the warning set's -Wmissing-braces makes that an
 * error.  clang does not warn when the unit's struct is the only member of
 * the struct being initialized, so no struct holds a unit type alone.
 *
 * A type serves a position and a count alike: a PC and the length of an
 * instruction are both counted in code units, and comparing or adding them
 * is ordinary arithmetic on raw.  The values convert to and from plain
 * integers at the edges of these interfaces: in the public interface
 * (smlmicro.h), in the tables generated from the specifications and in the
 * arithmetic inside a function.
 *
 * Sizes and counts of bytes stay plain integers.  So do counts that name
 * what they count (smlm_code_function_count, smlm_process_depth), which
 * no interface passes beside a value they could be mistaken for, and the
 * operands of an instruction, whose unit depends on its opcode.  Offsets
 * into distinct spaces of bytes (heap, scratch, image) get a type for each
 * space when an interface first carries one.
 */

#ifndef SMLM_UNITS_H
#define SMLM_UNITS_H

#include <stdint.h>

/*
 * Code units, counted from the start of a code section: a PC, the length
 * of an instruction, the units of a code section.
 */
typedef struct smlm_code_units smlm_code_units_t;

struct smlm_code_units {
	uint32_t	raw;
};

/*
 * 32-bit words: the length of a stack, or a slot of a frame, counted from
 * the frame's first word.
 */
typedef struct smlm_words smlm_words_t;

struct smlm_words {
	uint32_t	raw;
};

/* A function ID: the index of a function's word in the function table. */
typedef struct smlm_function_id smlm_function_id_t;

struct smlm_function_id {
	uint32_t	raw;
};

/*
 * A shape ID: a built-in shape (below SMLM_IMAGE_BUILTIN_SHAPES), or the
 * index of a shape in an image's shape table plus that count.
 */
typedef struct smlm_shape_id smlm_shape_id_t;

struct smlm_shape_id {
	uint32_t	raw;
};

/*
 * Fuel: a quantum given to the interpreter, the fuel a call leaves and the
 * fuel a step needs.  A quantum is any value from 0 to 2^32 - 1 (design
 * section 9, "Execution contract").
 */
typedef struct smlm_fuel smlm_fuel_t;

struct smlm_fuel {
	uint32_t	raw;
};

static inline smlm_code_units_t
smlm_code_units(uint32_t raw)
{
	return ((smlm_code_units_t){ .raw = raw });
}

static inline smlm_words_t
smlm_words(uint32_t raw)
{
	return ((smlm_words_t){ .raw = raw });
}

static inline smlm_function_id_t
smlm_function_id(uint32_t raw)
{
	return ((smlm_function_id_t){ .raw = raw });
}

static inline smlm_shape_id_t
smlm_shape_id(uint32_t raw)
{
	return ((smlm_shape_id_t){ .raw = raw });
}

static inline smlm_fuel_t
smlm_fuel(uint32_t raw)
{
	return ((smlm_fuel_t){ .raw = raw });
}

#endif
