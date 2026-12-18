/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A vector of the trace reader (tools/gen/trace_vectors.rb): a case of
 * spec/trace encoded as bytes, what the replaying engine has, the reader's
 * limits, the memory init's configuration requires, and the reading the
 * spec's model gives, with the refusal's rule and sequence number.
 */

#ifndef SMLM_TEST_TRACE_VECTORS_H
#define SMLM_TEST_TRACE_VECTORS_H

#include <stddef.h>
#include <stdint.h>

#include "trace_reader.h"

typedef struct smlm_trace_vector smlm_trace_vector_t;

struct smlm_trace_vector {
	const char		*name;
	smlm_trace_mode_t	 mode;
	const uint8_t		*bytes;
	size_t			 size;
	smlm_trace_limits_t	 limits;
	uint32_t		 cost_profile;
	uint32_t		 event_bytes;
	uint64_t		 requires;
	smlm_trace_status_t	 reading;
	smlm_trace_refusal_rule_t rule;
	uint32_t		 sequence;
	uint64_t		 line;		/* the line limit, text only */
};

#endif /* !SMLM_TEST_TRACE_VECTORS_H */
