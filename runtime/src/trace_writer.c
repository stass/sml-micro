/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The writer of the replay trace: trace_writer.h states its contract.
 *
 * Each record is built in a buffer of exactly its size on the stack: the
 * header's SMLM_TRACE_HEADER_SIZE bytes, then the payload's fixed bytes the
 * kind's encoder stores, then, for a record, the event.  emit() stores the
 * header, whose length is the rest of the buffer.  Each function pairs its
 * kind with its kind's size; the asserts below tie the kinds written by
 * hand to their layouts, and test_trace_writer reads every kind back.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_trace.h"
#include "smlmicro.h"
#include "trace_writer.h"

/*
 * The sequence number wraps at the width of its field (spec/trace, wrap),
 * which the writer's counter has; the length field holds the longest
 * payload, an event record with its queue.
 */
static_assert(sizeof(((smlm_trace_header_fields_t *)0)->sequence) ==
    sizeof(((smlm_trace_writer_t *)0)->sequence), "sequence wraps alike");
static_assert(sizeof(smlm_event_t) <= SMLM_TRACE_RECORD_MAX_CARRY,
    "an event record fits a record's length");
/* The reserve smlmicro.h states for a port's sink holds an overflow record. */
static_assert(SMLM_TRACE_SINK_RESERVE ==
    SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_OVERFLOW_SIZE,
    "the sink's reserve is the overflow record's size");

/*
 * dst->member = src->member, a member of a host structure copied into the
 * field of the same name, after asserting that the two have one width:
 * smlmicro.h and spec/trace cannot drift apart without failing the build.
 */
#define	COPY_MEMBER(dst, src, member) do {				\
	static_assert(sizeof((dst)->member) == sizeof((src)->member),	\
	    #member " has the width spec/trace gives it");		\
	(dst)->member = (src)->member;					\
} while (0)

/*
 * rec holds count bytes, the header's and then the payload's, which the
 * caller has filled, and the trace has a reader (smlm_trace_has_reader()).
 * Stores the header and hands the record to the sink.  When the sink refuses
 * it, hands it an overflow record in its place, unless it took none before
 * (spec/trace refuses overflow as the first record), and the trace has no
 * reader from then on.
 */
static void
emit(smlm_trace_writer_t *w, smlm_trace_kind_t kind, uint64_t fuel,
    uint8_t *rec, size_t count)
{
	uint8_t overflow[SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_OVERFLOW_SIZE];

#if defined(SMLM_TRACE_WRITER_SEED_WIDTH)
	/* Seeded fault: turn_end's credit stored as 16 bits. */
	if (kind == SMLM_TRACE_KIND_TURN_END) {
		uint8_t *payload = rec + SMLM_TRACE_HEADER_SIZE;

		payload[SMLM_TRACE_TURN_END_CREDIT_OFFSET + 2] = 0;
		payload[SMLM_TRACE_TURN_END_CREDIT_OFFSET + 3] = 0;
	}
#elif defined(SMLM_TRACE_WRITER_SEED_OFFSET)
	/* Seeded fault: run's deadline stored one byte early. */
	if (kind == SMLM_TRACE_KIND_RUN) {
		uint8_t *payload = rec + SMLM_TRACE_HEADER_SIZE;

		for (size_t i = 0; i < SMLM_TRACE_RUN_DEADLINE_SIZE; i++)
			payload[SMLM_TRACE_RUN_DEADLINE_OFFSET + i - 1] =
			    payload[SMLM_TRACE_RUN_DEADLINE_OFFSET + i];
		payload[SMLM_TRACE_RUN_SIZE - 1] = 0;
	}
#endif
	smlm_trace_put_header(rec, &(smlm_trace_header_fields_t){
		.kind = (uint8_t)kind,
		.zero = 0,
		.length = (uint16_t)(count - SMLM_TRACE_HEADER_SIZE),
		.sequence = w->sequence,
		.fuel = fuel,
	});
	if (w->sink(w->ctx, rec, count)) {
		w->sequence++;
		w->taken = true;
		return;
	}
#if !defined(SMLM_TRACE_WRITER_SEED_GO_ON)
	/* Seeded fault: without this, records follow the overflow. */
	w->ended = true;
#endif
#if !defined(SMLM_TRACE_WRITER_SEED_FIRST)
	/* Seeded fault: without this, overflow can be the first record. */
	if (!w->taken)
		return;
#endif
	smlm_trace_put_header(overflow, &(smlm_trace_header_fields_t){
		.kind = SMLM_TRACE_KIND_OVERFLOW,
		.zero = 0,
		.length = SMLM_TRACE_OVERFLOW_SIZE,
		.sequence = w->sequence,
		.fuel = fuel,
	});
	(void)w->sink(w->ctx, overflow, sizeof(overflow));
}

void
smlm_trace_writer_init(smlm_trace_writer_t *w, smlm_trace_sink_fn *sink,
    void *ctx)
{
	*w = (smlm_trace_writer_t){ .sink = sink, .ctx = ctx };
}

void
smlm_trace_build_init(smlm_trace_writer_t *w, uint64_t fuel,
    uint32_t cost_profile, uint32_t tick_hz, const smlm_config_t *config,
    uint32_t arena_classes, uint32_t build_id)
{
	uint8_t rec[SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_INIT_SIZE];
	smlm_trace_init_fields_t v = {
		.format_version = SMLM_TRACE_FORMAT_VERSION,
		.cost_profile = cost_profile,
		.tick_hz = tick_hz,
		.event_bytes = sizeof(smlm_event_t),
		.arena_classes = arena_classes,
		.build_id = build_id,
	};

	/*
	 * manifest_digest stays zero: the engine is handed no manifest, so
	 * it has no digest to record (tracker trace_manifest_digest_unset).
	 */

	COPY_MEMBER(&v, config, period);
	COPY_MEMBER(&v, config, fast_bytes);
	COPY_MEMBER(&v, config, normal_bytes);
	COPY_MEMBER(&v, config, dma_bytes);
	COPY_MEMBER(&v, config, apps);
	COPY_MEMBER(&v, config, queues);
	COPY_MEMBER(&v, config, queue_records);
	COPY_MEMBER(&v, config, service_cap);
	COPY_MEMBER(&v, config, options);
	smlm_trace_put_init(rec + SMLM_TRACE_HEADER_SIZE, &v);
	emit(w, SMLM_TRACE_KIND_INIT, fuel, rec, sizeof(rec));
}

/*
 * Every member of smlm_config_t and of smlm_result_t is copied by
 * smlm_trace_build_init() and smlm_trace_build_return(), but result's
 * unused, which is always 0: a member either structure gains and the
 * writer does not copy makes its size differ from this sum.  The layouts
 * those functions, start and overflow fill by hand hold exactly what they
 * fill, so a field spec/trace adds to one fails here instead of reaching
 * a trace unwritten or as zero.  The one field written as zero by intent is
 * init's manifest_digest, which the assertion names.
 */
#define	CONFIG(m)	sizeof(((smlm_config_t *)0)->m)
#define	RESULT(m)	sizeof(((smlm_result_t *)0)->m)
/* The tables of kinds and of devices, which no record has a place for. */
#define	CONFIG_TABLES	(CONFIG(kinds) + CONFIG(devices) +		\
    CONFIG(kind_count) + CONFIG(device_count))
static_assert(sizeof(smlm_config_t) == CONFIG(period) + CONFIG(fast_bytes) +
    CONFIG(normal_bytes) + CONFIG(dma_bytes) + CONFIG(apps) + CONFIG(queues) +
    CONFIG(queue_records) + CONFIG(service_cap) + CONFIG(options) +
    CONFIG_TABLES, "init copies every other member of smlm_config_t");
static_assert(sizeof(smlm_result_t) == RESULT(wake) + RESULT(reason) +
    RESULT(spent) + RESULT(needed) + RESULT(unused),
    "return copies every member of smlm_result_t but unused");
static_assert(SMLM_TRACE_INIT_SIZE == 4 * sizeof(uint32_t) +
    sizeof(smlm_config_t) - CONFIG_TABLES +
    SMLM_TRACE_INIT_MANIFEST_DIGEST_SIZE +
    2 * sizeof(uint32_t),
    "init holds the writer's four fields, the configuration, the "
    "manifest's digest and two more");
static_assert(SMLM_TRACE_RETURN_SIZE == RESULT(wake) + RESULT(reason) +
    RESULT(spent) + RESULT(needed), "return holds what smlm_run returned");
static_assert(SMLM_TRACE_RECORD_SIZE == SMLM_TRACE_RECORD_QUEUE_SIZE,
    "a record holds its queue before the event");
static_assert(SMLM_TRACE_START_SIZE == 0 && SMLM_TRACE_OVERFLOW_SIZE == 0,
    "start and overflow have no payload");
#undef CONFIG
#undef CONFIG_TABLES
#undef RESULT

void
smlm_trace_build_start(smlm_trace_writer_t *w, uint64_t fuel)
{
	uint8_t rec[SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_START_SIZE];

	emit(w, SMLM_TRACE_KIND_START, fuel, rec, sizeof(rec));
}

void
smlm_trace_build_record(smlm_trace_writer_t *w, uint64_t fuel, uint32_t queue,
    const smlm_event_t *event)
{
	uint8_t rec[SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_RECORD_SIZE +
	    sizeof(smlm_event_t)];
	uint8_t *payload = rec + SMLM_TRACE_HEADER_SIZE;

	smlm_trace_put_record(payload,
	    &(smlm_trace_record_fields_t){ .queue = queue });
	/* The toolchain or the port supplies memcpy. */
	__builtin_memcpy(payload + SMLM_TRACE_RECORD_EVENT_OFFSET, event,
	    sizeof(*event));
	emit(w, SMLM_TRACE_KIND_RECORD, fuel, rec, sizeof(rec));
}

void
smlm_trace_build_return(smlm_trace_writer_t *w, uint64_t fuel,
    const smlm_result_t *result)
{
	uint8_t rec[SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_RETURN_SIZE];
	smlm_trace_return_fields_t v = { 0 };

	COPY_MEMBER(&v, result, reason);
	COPY_MEMBER(&v, result, spent);
	COPY_MEMBER(&v, result, needed);
	COPY_MEMBER(&v, result, wake);
	smlm_trace_put_return(rec + SMLM_TRACE_HEADER_SIZE, &v);
	emit(w, SMLM_TRACE_KIND_RETURN, fuel, rec, sizeof(rec));
}

/* A kind written from the structure of its fields alone. */
#define	BUILD_FIELDS(name, NAME)					\
void									\
smlm_trace_build_##name(smlm_trace_writer_t *w, uint64_t fuel,		\
    const smlm_trace_##name##_fields_t *v)				\
{									\
	uint8_t rec[SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_##NAME##_SIZE];	\
									\
	smlm_trace_put_##name(rec + SMLM_TRACE_HEADER_SIZE, v);		\
	emit(w, SMLM_TRACE_KIND_##NAME, fuel, rec, sizeof(rec));	\
}

BUILD_FIELDS(stop_app, STOP_APP)
BUILD_FIELDS(result, RESULT)
BUILD_FIELDS(run, RUN)
BUILD_FIELDS(observe, OBSERVE)
BUILD_FIELDS(admit, ADMIT)
BUILD_FIELDS(stop, STOP)
BUILD_FIELDS(period, PERIOD)
BUILD_FIELDS(round, ROUND)
BUILD_FIELDS(verdict, VERDICT)
BUILD_FIELDS(dispatch, DISPATCH)
BUILD_FIELDS(pass, PASS)
BUILD_FIELDS(turn_end, TURN_END)
BUILD_FIELDS(tranche, TRANCHE)
