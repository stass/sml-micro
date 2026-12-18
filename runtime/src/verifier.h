/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The verifier's checks at build (design section 10, "Verification") over
 * code that admission has admitted whole.  Two rules are checked, in this
 * order: constant_reference_not_start, which refuses a constant holding a
 * reference that is neither null nor an image reference to the header of a
 * constant, and allocation_exceeds_reservation, which refuses an
 * instruction that takes more words from the reservation than the balance
 * there holds.
 *
 * Admission runs neither, and no step relies on either: every access
 * resolves its reference and refuses one that names no object, and every
 * allocation tests its room before it writes, so code the verifier did not
 * pass faults with Bounds or HeapLimit.  The checks are a pure function of
 * the admitted code and the scratch memory lent for the one call, which
 * holds one bit per code unit: whether an edge reaches it.
 */

#ifndef SMLM_VERIFIER_H
#define SMLM_VERIFIER_H

#include <stddef.h>

#include "admission.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * The first place a verifier rule refuses: a constant, by the byte offset
 * of its header in the constant section, or an instruction, by its
 * function and PC; the kind of breach fixes the kind of place.
 */
typedef enum smlm_breach_kind {
	SMLM_BREACH_CONSTANT = 1,
	SMLM_BREACH_INSTRUCTION,
} smlm_breach_kind_t;

typedef struct smlm_breach smlm_breach_t;

struct smlm_breach {
	smlm_breach_kind_t	 kind;
	union {
		/* kind SMLM_BREACH_CONSTANT */
		struct {
			smlm_image_constant_rule_t rule;
			uint32_t		 offset;
		} constant;
		/* kind SMLM_BREACH_INSTRUCTION */
		struct {
			smlm_isa_verifier_rule_t rule;
			smlm_function_id_t	 function;
			smlm_code_units_t	 pc;
		} instruction;
	};
};

typedef enum smlm_verifier_outcome {
	SMLM_VERIFIED = 1,
	SMLM_BREACHED,
	SMLM_VERIFIER_SCRATCH_TOO_SMALL,
} smlm_verifier_outcome_t;

/* The bytes of scratch memory that verifying code needs. */
size_t		smlm_verifier_scratch_bytes(const smlm_code_t *code);

/*
 * Verifies admitted code.  Returns SMLM_VERIFIED, or SMLM_BREACHED with
 * *breach set to the first place a rule refuses: the constant of least
 * offset that constant_reference_not_start refuses, else the first function
 * in the order of the table and in it the lowest PC; or
 * SMLM_VERIFIER_SCRATCH_TOO_SMALL, having read nothing, when scratch_bytes
 * is below smlm_verifier_scratch_bytes(code).
 */
smlm_verifier_outcome_t smlm_verify_code(const smlm_code_t *code,
    void *scratch, size_t scratch_bytes, smlm_breach_t *breach);

#endif /* !SMLM_VERIFIER_H */
