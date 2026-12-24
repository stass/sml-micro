/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The verifier's verdict on an image, as the host tools give it: the runtime's
 * container reader judges the
 * header and directory, then admission judges the function table, the
 * code section and the shape section in a role, then the verifier's
 * checks at build judge the admitted code (verifier.h), and nothing else
 * judges.  smlm-verify prints the verdict; smlm refuses an image by it
 * before smlm_load.  Hosted C over
 * the runtime's interfaces in src/; nothing here is part of the runtime.
 */

#ifndef SMLM_VERDICT_H
#define SMLM_VERDICT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "admission.h"
#include "container.h"
#include "smlm_isa.h"
#include "verifier.h"

typedef enum image_verdict_kind {
	IMAGE_ADMITTED,
	IMAGE_REFUSED,
	/* No verdict: the tool could not lend admission its memory. */
	IMAGE_UNJUDGED,
} image_verdict_kind_t;

/*
 * A verdict.  A refusal is the container reader's rule, when it refused
 * the container; admission's refusal; or, when unverified, the verifier's
 * first breach in code that admission admitted.  An admitted image has
 * passed the verifier too, and has its sections, ranges of the bytes judged,
 * which a host needs to size the load (engine.h, smlm_load_demand).
 */
typedef struct image_verdict {
	image_verdict_kind_t	 kind;
	smlm_container_rule_t	 container;
	smlm_refusal_t		 refusal;
	bool			 unverified;
	smlm_breach_t		 breach;
	smlm_sections_t		 sections;
	const char		*unjudged;	/* why, for IMAGE_UNJUDGED */
} image_verdict_t;

/*
 * Judges the size bytes at bytes in role, by the count kinds of device at kinds;
 * the bytes are untrusted.
 */
image_verdict_t	image_judge(smlm_isa_role_t role, const smlm_kind_t kinds[],
    uint32_t count, const uint8_t *bytes, size_t size);

/*
 * Writes the verdict's words to stream, without a newline: "admitted";
 * "refused: RULE", then ", function F" where the rule names a function and
 * ", pc P" for an instruction rule; or "no verdict: WHY".  RULE is the
 * rule's name in spec/image or spec/isa, from the generated tables, or for
 * a rule of the container reader its name in container.h in lower case
 * without the prefix (tracker image_spec_container_refusals).  Nothing of
 * the image's bytes is written.
 */
void	image_verdict_put(FILE *stream, const image_verdict_t *v);

#endif /* !SMLM_VERDICT_H */
