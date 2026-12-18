/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The verifier's checks at build (design section 10, "Verification") over
 * code that admission has admitted whole.  One rule is checked:
 * allocation_exceeds_reservation (design section 6, "The balance";
 * spec/isa `verifier_breach`), which refuses an instruction that takes
 * more words from the reservation than the balance there holds.
 *
 * Admission does not run it, and no step relies on it: every allocation
 * tests its room before it writes, so code the verifier did not pass
 * faults with HeapLimit where a reservation falls short.  The check is a
 * pure function of the admitted code and the scratch memory lent for the
 * one call, which holds one bit per code unit: whether an edge reaches it.
 */

#ifndef SMLM_VERIFIER_H
#define SMLM_VERIFIER_H

#include <stddef.h>

#include "admission.h"
#include "smlm_isa.h"
#include "units.h"

/* The first instruction a verifier rule refuses: the rule and its place. */
typedef struct smlm_breach smlm_breach_t;

struct smlm_breach {
	smlm_isa_verifier_rule_t rule;
	smlm_function_id_t	 function;
	smlm_code_units_t	 pc;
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
 * *breach set to the first instruction a rule refuses, the first function
 * in the order of the table and in it the lowest PC; or
 * SMLM_VERIFIER_SCRATCH_TOO_SMALL, having read nothing, when scratch_bytes
 * is below smlm_verifier_scratch_bytes(code).
 */
smlm_verifier_outcome_t smlm_verify_code(const smlm_code_t *code,
    void *scratch, size_t scratch_bytes, smlm_breach_t *breach);

#endif /* !SMLM_VERIFIER_H */
