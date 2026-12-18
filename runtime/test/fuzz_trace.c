/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The trace reader's fuzz target (fuzz_trace.h) and its libFuzzer entry.
 * The engine matches the cases of spec/trace (cost profile 1, records of
 * 16 bytes), so the corpus of their vectors reaches past init.
 */

#include "fuzz_trace.h"

#include <stdlib.h>

#include "trace_reader.h"

static uint64_t
required(void *ctx, const uint8_t *init)
{
	(void)ctx;
	(void)init;
	return (4096);
}

static void
read_as(smlm_trace_mode_t mode, const uint8_t *data, size_t size)
{
	static const smlm_trace_limits_t limits = {
		.bytes = 1u << 20, .records = 4096, .memory = 65536,
		.fuel = 1000000,
	};
	static const smlm_trace_engine_t engine = {
		.cost_profile = 1, .event_bytes = 16, .required = required,
	};
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	smlm_trace_status_t status;
	smlm_trace_kind_info_t info;
	const uint8_t *end = data + size;
	uint64_t n = 0;

	smlm_trace_reader_init(&r, mode, data, size, &limits, &engine);
	while ((status = smlm_trace_next(&r, &rec)) ==
	    SMLM_TRACE_STATUS_RECORD) {
		if (rec.index != n++ || rec.payload < data ||
		    rec.length > (size_t)(end - rec.payload) ||
		    !smlm_trace_kind_lookup((uint8_t)rec.kind, &info) ||
		    info.open_layout ||
		    rec.length != info.fixed_bytes +
		    (info.carries ? engine.event_bytes : 0) ||
		    n > limits.records)
			abort();
	}
	if (smlm_trace_next(&r, &rec) != status)
		abort();
	if (status == SMLM_TRACE_STATUS_REFUSED) {
		uint32_t sequence;
		smlm_trace_refusal_rule_t rule = smlm_trace_refusal(&r,
		    &sequence);

		if (rule < 1 || rule > SMLM_TRACE_REFUSAL_RULE_COUNT ||
		    sequence != (uint32_t)n)
			abort();
	}
}

void
smlm_fuzz_trace(const uint8_t *data, size_t size)
{
	read_as(SMLM_TRACE_MODE_TRACE, data, size);
	read_as(SMLM_TRACE_MODE_SCHEDULE, data, size);
}

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_fuzz_trace(data, size);
	return (0);
}
