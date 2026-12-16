/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Admission of code.  Admission takes a role, the bytes of a function table
 * and of a code section, and scratch memory for the instruction-start map,
 * and gives admitted code or one refusal: the rule and the place it is
 * about.  Admitted code is the only thing the interpreter runs, and only
 * admission makes it: its type is complete in admission.c alone, so no
 * other code can declare one, fill one in or name a field of one.
 *
 * Admitted code borrows its storage.  The bytes of the two sections are not
 * written from the call of smlm_admit until the last use of the admitted
 * code.  The storage that admitted code is written into is the caller's,
 * as a process's storage is: the caller lends it for as long and leaves its
 * bytes alone, and nothing checks that.  The scratch memory is lent for one
 * call.
 */

#ifndef SMLM_ADMISSION_H
#define SMLM_ADMISSION_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_image.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * How the caller will use the code.  Test-only instructions (HALT) are
 * admitted in the test role alone; nothing in the code states the role.
 */
typedef enum smlm_role {
	SMLM_ROLE_TEST = 1,
	SMLM_ROLE_APP,
} smlm_role_t;

/* Admitted code: a role, a function table and a code section. */
typedef struct smlm_code smlm_code_t;

/*
 * Storage for one admitted code, of a size and alignment that hold it on
 * every host.  The caller provides it and leaves its bytes alone;
 * smlm_admit or smlm_code_copy writes it once, and the admitted code it
 * returns points into it.
 */
typedef struct smlm_code_storage smlm_code_storage_t;

struct smlm_code_storage {
	_Alignas(uint64_t) unsigned char	admission_only[32];
};

/*
 * The input of admission: the function table and the code section, each a
 * run of little-endian bytes at any address.
 */
typedef struct smlm_sections smlm_sections_t;

struct smlm_sections {
	const uint8_t	*table;
	const uint8_t	*code;
	size_t		 table_bytes;
	size_t		 code_bytes;
};

typedef enum smlm_admission_outcome {
	/* The code is admitted; *code points to it. */
	SMLM_ADMITTED = 1,
	/* The code is refused; *refusal names the rule and its place. */
	SMLM_REFUSED,
	/*
	 * The scratch memory is smaller than smlm_admission_scratch_bytes
	 * asks for.  This is an error of the call, not a verdict on the code:
	 * no byte of the sections was read.  The need is bounded: a code
	 * section too large for any map is refused by its size alone.
	 */
	SMLM_SCRATCH_TOO_SMALL,
} smlm_admission_outcome_t;

/*
 * A refusal names a rule and the place the rule is about, and the kind of
 * rule fixes the kind of place: a rule on the form of the two sections
 * names a function only where it concerns one; an instruction rule names
 * the function and the PC of the instruction, which is its prefix when it
 * has one, counted from the start of the code section.
 */
typedef enum smlm_refusal_kind {
	SMLM_REFUSAL_FORM = 1,
	SMLM_REFUSAL_INSTRUCTION,
} smlm_refusal_kind_t;

typedef struct smlm_refusal smlm_refusal_t;

struct smlm_refusal {
	smlm_refusal_kind_t	 kind;
	union {
		/* kind SMLM_REFUSAL_FORM */
		struct {
			smlm_image_form_rule_t	 rule;
			bool			 names_function;
			smlm_function_id_t	 function;
		} form;
		/* kind SMLM_REFUSAL_INSTRUCTION */
		struct {
			smlm_isa_reason_t	 rule;
			smlm_function_id_t	 function;
			smlm_code_units_t	 pc;
		} instruction;
	};
};

/*
 * A function of admitted code, from its word in the function table: the PC
 * of its first code unit, the PC just past its last code unit, and its last
 * slot (its frame is slots 0 to last_slot).
 */
typedef struct smlm_function smlm_function_t;

struct smlm_function {
	smlm_code_units_t	entry;
	smlm_code_units_t	end;
	smlm_words_t		last_slot;
};

/*
 * An instruction in its normal form: the opcode, the operands A and B from
 * 0 to 255 with a prefix's nibbles included, the trailing unit (zero
 * extended for k, signed for s, 0 without one) and the length in code
 * units, which counts the prefix.
 */
typedef struct smlm_instr smlm_instr_t;

struct smlm_instr {
	smlm_isa_opcode_t	 op;
	int32_t			 imm;
	uint32_t		 a;
	uint32_t		 b;
	smlm_code_units_t	 units;
};

/*
 * The bytes of scratch memory that admission of a code section of
 * code_bytes bytes needs: one bit for each whole code unit, and none for a
 * section of more units than any code section may hold.
 */
size_t		smlm_admission_scratch_bytes(size_t code_bytes);

/*
 * Admits the sections in the role.  Returns SMLM_ADMITTED with *code set
 * to the admitted code, written into *storage; SMLM_REFUSED with *refusal
 * set to the first rule the input breaks: the rules on form by rank, then
 * the functions in table order, the first pass before the second, the
 * lowest PC and the instruction rule of lowest rank; or
 * SMLM_SCRATCH_TOO_SMALL.  Nothing else is written, and a
 * refusal leaves nothing behind.
 */
smlm_admission_outcome_t smlm_admit(smlm_role_t role,
    const smlm_sections_t *sections, void *scratch, size_t scratch_bytes,
    smlm_code_storage_t *storage, const smlm_code_t **code,
    smlm_refusal_t *refusal);

/*
 * Copies admitted code into *storage and returns the copy, which is the
 * same admitted code: it borrows the same sections under the same loan.
 * The start of a process keeps its code this way, so that the storage of
 * the admitted code it was given need not outlive the start.  Only admitted code can be
 * copied, so the copy, like the original, is made by admission alone.
 */
const smlm_code_t *smlm_code_copy(const smlm_code_t *code,
    smlm_code_storage_t *storage);

smlm_role_t	smlm_code_role(const smlm_code_t *code);
smlm_code_units_t smlm_code_length(const smlm_code_t *code);

/*
 * The bytes of the code section, for the interpreter, which reads a code
 * unit from them with smlm_code_unit_at (load.h) only where admission
 * found an instruction, and the trailing unit within it.
 */
const uint8_t	*smlm_code_bytes(const smlm_code_t *code);
uint32_t	smlm_code_function_count(const smlm_code_t *code);

/*
 * Fills *function with function id and returns true, or returns false if
 * the code has no function id.
 */
bool		smlm_code_function(const smlm_code_t *code,
    smlm_function_id_t id, smlm_function_t *function);

/*
 * Fills *instr with the instruction that starts at pc and returns true.
 * Admission guarantees that the instruction at every instruction start
 * decodes; for a pc past the code, or one whose instruction would run past
 * it, the result is false.  At a pc that is no instruction start the result
 * is whatever the units there decode to.
 */
bool		smlm_code_instr(const smlm_code_t *code, smlm_code_units_t pc,
    smlm_instr_t *instr);

#endif
