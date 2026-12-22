/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The trace writer (src/trace_writer.h) read back by the trace reader
 * (src/trace_reader.h): a scripted engine run, which writes every kind of
 * record a gate has stated, reads back complete, record for record, with
 * the kind, sequence number, fuel, length and every field the script wrote,
 * and the event of a record byte for byte.  A sink that fills takes one
 * overflow record with the refused record's sequence number, and nothing
 * after it, and the trace reads back partial; a sink that refuses the first
 * record or the overflow record is handed nothing after it.  The writer's
 * seeded faults (a field stored at the wrong width or offset, records
 * written after the overflow, an overflow as the first record) each fail a
 * case here.
 */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "smlm_trace.h"
#include "trace_reader.h"
#include "trace_writer.h"
#include "unit.h"

/* got == want, both unsigned. */
#define	CHECK_U(unit, got, want)					\
	SMLM_CHECK(unit, (uint64_t)(got) == (uint64_t)(want))

/* The values the script gives every field, so a narrowed or moved field
 * reads back different.  The cost profile is the replaying engine's. */
#define	COST_PROFILE	0x0C0D0E0Fu
#define	APPS		4u
#define	QUEUES		2u
#define	QUEUE_RECORDS	4u

/* A sink over a buffer, which refuses a record that does not fit. */
typedef struct sink {
	uint8_t		bytes[2048];
	size_t		used;
	size_t		cap;
	size_t		calls;
} sink_t;

static bool
take(void *ctx, const void *bytes, size_t count)
{
	sink_t *s = ctx;

	s->calls++;
	if (count > s->cap - s->used)
		return (false);
	memcpy(s->bytes + s->used, bytes, count);
	s->used += count;
	return (true);
}

/* One field of a payload. */
typedef struct field {
	size_t	offset;
	size_t	size;
} field_t;

#define	F(LAYOUT, NAME)							\
	{ SMLM_TRACE_##LAYOUT##_##NAME##_OFFSET, SMLM_TRACE_##LAYOUT##_##NAME##_SIZE }

/* The fields of fixed size of each kind the writer writes, in order. */
static const struct {
	smlm_trace_kind_t	kind;
	size_t			count;
	field_t			fields[15];
} layouts[] = {
	{ SMLM_TRACE_KIND_INIT, 15, { F(INIT, FORMAT_VERSION),
	    F(INIT, COST_PROFILE), F(INIT, TICK_HZ), F(INIT, EVENT_BYTES),
	    F(INIT, PERIOD), F(INIT, FAST_BYTES), F(INIT, NORMAL_BYTES),
	    F(INIT, DMA_BYTES), F(INIT, APPS), F(INIT, QUEUES),
	    F(INIT, QUEUE_RECORDS), F(INIT, SERVICE_CAP), F(INIT, OPTIONS),
	    F(INIT, ARENA_CLASSES), F(INIT, BUILD_ID) } },
	{ SMLM_TRACE_KIND_START, 0, { { 0, 0 } } },
	{ SMLM_TRACE_KIND_STOP_APP, 1, { F(STOP_APP, APP) } },
	{ SMLM_TRACE_KIND_RESULT, 4, { F(RESULT, CODE), F(RESULT, ENTRY),
	    F(RESULT, RULE), F(RESULT, PLACE) } },
	{ SMLM_TRACE_KIND_RUN, 2, { F(RUN, FUEL), F(RUN, DEADLINE) } },
	{ SMLM_TRACE_KIND_OBSERVE, 1, { F(OBSERVE, CLOCK) } },
	{ SMLM_TRACE_KIND_ADMIT, 2, { F(ADMIT, QUEUE), F(ADMIT, COUNT) } },
	{ SMLM_TRACE_KIND_RECORD, 1, { F(RECORD, QUEUE) } },
	{ SMLM_TRACE_KIND_STOP, 1, { F(STOP, SPENT) } },
	{ SMLM_TRACE_KIND_RETURN, 4, { F(RETURN, REASON), F(RETURN, SPENT),
	    F(RETURN, NEEDED), F(RETURN, WAKE) } },
	{ SMLM_TRACE_KIND_PERIOD, 1, { F(PERIOD, PERIOD) } },
	{ SMLM_TRACE_KIND_ROUND, 1, { F(ROUND, FIRST) } },
	{ SMLM_TRACE_KIND_VERDICT, 2, { F(VERDICT, APP), F(VERDICT, VERDICT) } },
	{ SMLM_TRACE_KIND_DISPATCH, 3, { F(DISPATCH, OWNER),
	    F(DISPATCH, WORKER), F(DISPATCH, CREDIT) } },
	{ SMLM_TRACE_KIND_PASS, 1, { F(PASS, WORKER) } },
	{ SMLM_TRACE_KIND_TURN_END, 2, { F(TURN_END, CAUSE),
	    F(TURN_END, CREDIT) } },
	{ SMLM_TRACE_KIND_TRANCHE, 5, { F(TRANCHE, KIND), F(TRANCHE, SOURCE),
	    F(TRANCHE, ACCOUNT), F(TRANCHE, COST), F(TRANCHE, SUBJECT) } },
};

static const smlm_event_t events[] = {
	{ .kind = 0x11121314u, .value = 0x15161718u },
	{ .kind = 0x21222324u, .value = 0x25262728u },
	{ .kind = 0x31323334u, .value = 0x35363738u },
};

/*
 * One step of the script: the record's kind, the fuel in its header, its
 * fields in the order of layouts[], and for a record its event.
 */
typedef struct step {
	smlm_trace_kind_t	 kind;
	uint64_t		 fuel;
	uint64_t		 v[15];
	const smlm_event_t	*event;
} step_t;

/*
 * An engine run: init, start with decisions, a run of two observations (the
 * first entering a period and admitting records of both queues) with the
 * decisions of a turn, a stop and its return, then stop_app.  Every kind a
 * gate has stated appears; each field holds distinct bytes at its full
 * width where the grammar leaves it free.
 */
static const step_t script[] = {
	{ SMLM_TRACE_KIND_INIT, 0, { SMLM_TRACE_FORMAT_VERSION, COST_PROFILE,
	    0x01020304u, sizeof(smlm_event_t), 0x0102030405060708u, 0x11223344u,
	    0x21324354u, 0x31425364u, APPS, QUEUES, QUEUE_RECORDS, 0x41526374u,
	    0x51627384u, 0x0000000Eu, 0x61728394u }, NULL },
	{ SMLM_TRACE_KIND_RESULT, 0, { SMLM_OK, 0, 0, 0 }, NULL },
	{ SMLM_TRACE_KIND_START, 1, { 0 }, NULL },
	{ SMLM_TRACE_KIND_TRANCHE, 2, { SMLM_TRACE_TRANCHE_KIND_HALT,
	    0xA1A2A3A4u, 0xB1B2B3B4u, 0xC1C2C3C4u, 0xD1D2D3D4u }, NULL },
	{ SMLM_TRACE_KIND_VERDICT, 3, { 0xE1E2E3E4u,
	    SMLM_TRACE_VERDICT_VERDICT_RETIRED }, NULL },
	{ SMLM_TRACE_KIND_RESULT, 3, { SMLM_ERR_APPS, 0x0F1E2D3Cu, 0x4B5A6978u,
	    0x8796A5B4u }, NULL },
	{ SMLM_TRACE_KIND_RUN, 0x0A0B0C0D0E0F1011u, { 0xF1F2F3F4u,
	    0x8182838485868788u }, NULL },
	{ SMLM_TRACE_KIND_OBSERVE, 0x0A0B0C0D0E0F1012u,
	    { 0x9192939495969798u }, NULL },
	{ SMLM_TRACE_KIND_PERIOD, 0x0A0B0C0D0E0F1013u,
	    { 0xA1A2A3A4A5A6A7A8u }, NULL },
	{ SMLM_TRACE_KIND_ADMIT, 5, { 0, 2 }, NULL },
	{ SMLM_TRACE_KIND_RECORD, 5, { 0 }, &events[0] },
	{ SMLM_TRACE_KIND_RECORD, 5, { 0 }, &events[1] },
	{ SMLM_TRACE_KIND_ADMIT, 5, { 1, 1 }, NULL },
	{ SMLM_TRACE_KIND_RECORD, 5, { 1 }, &events[2] },
	{ SMLM_TRACE_KIND_ROUND, 6, { APPS - 1 }, NULL },
	{ SMLM_TRACE_KIND_DISPATCH, 6, { 0x12345678u, 0x23456789u,
	    0x3456789Au }, NULL },
	{ SMLM_TRACE_KIND_TRANCHE, 7, { SMLM_TRACE_TRANCHE_KIND_ORDINARY,
	    0x456789ABu, 0x56789ABCu, 0x6789ABCDu, 0x789ABCDEu }, NULL },
	{ SMLM_TRACE_KIND_PASS, 8, { 0x89ABCDEFu }, NULL },
	{ SMLM_TRACE_KIND_TURN_END, 9, { SMLM_TRACE_TURN_END_CAUSE_YIELD,
	    0x9ABCDEF0u }, NULL },
	{ SMLM_TRACE_KIND_VERDICT, 9, { 0xABCDEF01u,
	    SMLM_TRACE_VERDICT_VERDICT_NO_READY_PROCESS }, NULL },
	{ SMLM_TRACE_KIND_OBSERVE, 10, { 0xB1B2B3B4B5B6B7B8u }, NULL },
	{ SMLM_TRACE_KIND_STOP, 11, { 0xC1C2C3C4u }, NULL },
	{ SMLM_TRACE_KIND_RETURN, 11, { SMLM_RUN_STOP, 0xD1D2D3D4u,
	    0xE1E2E3E4u, 0xF1F2F3F4F5F6F7F8u }, NULL },
	{ SMLM_TRACE_KIND_STOP_APP, 12, { 0x13579BDFu }, NULL },
	{ SMLM_TRACE_KIND_RESULT, 12, { SMLM_OK, 0, 0, 0 }, NULL },
};

#define	NSTEPS	(sizeof(script) / sizeof(script[0]))

static void
write_step(smlm_trace_writer_t *w, const step_t *s)
{
	const uint64_t *v = s->v;
	uint64_t f = s->fuel;

	switch (s->kind) {
	case SMLM_TRACE_KIND_INIT:
		SMLM_TRACE_WRITE(w, init, f, (uint32_t)v[1], (uint32_t)v[2],
		    &(smlm_config_t){ .period = v[4], .fast_bytes = (uint32_t)v[5],
		    .normal_bytes = (uint32_t)v[6], .dma_bytes = (uint32_t)v[7],
		    .apps = (uint32_t)v[8], .queues = (uint32_t)v[9],
		    .queue_records = (uint32_t)v[10],
		    .service_cap = (uint32_t)v[11], .options = (uint32_t)v[12] },
		    (uint32_t)v[13], (uint32_t)v[14]);
		break;
	case SMLM_TRACE_KIND_START:
		SMLM_TRACE_WRITE(w, start, f);
		break;
	case SMLM_TRACE_KIND_STOP_APP:
		SMLM_TRACE_WRITE(w, stop_app, f,
		    &(smlm_trace_stop_app_fields_t){ .app = (uint32_t)v[0] });
		break;
	case SMLM_TRACE_KIND_RESULT:
		SMLM_TRACE_WRITE(w, result, f, &(smlm_trace_result_fields_t){
		    .code = (uint32_t)v[0], .entry = (uint32_t)v[1],
		    .rule = (uint32_t)v[2], .place = (uint32_t)v[3] });
		break;
	case SMLM_TRACE_KIND_RUN:
		SMLM_TRACE_WRITE(w, run, f, &(smlm_trace_run_fields_t){
		    .fuel = (uint32_t)v[0], .deadline = v[1] });
		break;
	case SMLM_TRACE_KIND_OBSERVE:
		SMLM_TRACE_WRITE(w, observe, f,
		    &(smlm_trace_observe_fields_t){ .clock = v[0] });
		break;
	case SMLM_TRACE_KIND_ADMIT:
		SMLM_TRACE_WRITE(w, admit, f, &(smlm_trace_admit_fields_t){
		    .queue = (uint32_t)v[0], .count = (uint32_t)v[1] });
		break;
	case SMLM_TRACE_KIND_RECORD:
		SMLM_TRACE_WRITE(w, record, f, (uint32_t)v[0], s->event);
		break;
	case SMLM_TRACE_KIND_STOP:
		SMLM_TRACE_WRITE(w, stop, f,
		    &(smlm_trace_stop_fields_t){ .spent = (uint32_t)v[0] });
		break;
	case SMLM_TRACE_KIND_RETURN:
		SMLM_TRACE_WRITE(w, return, f, &(smlm_result_t){
		    .reason = (uint32_t)v[0], .spent = (uint32_t)v[1],
		    .needed = (uint32_t)v[2], .wake = v[3] });
		break;
	case SMLM_TRACE_KIND_PERIOD:
		SMLM_TRACE_WRITE(w, period, f,
		    &(smlm_trace_period_fields_t){ .period = v[0] });
		break;
	case SMLM_TRACE_KIND_ROUND:
		SMLM_TRACE_WRITE(w, round, f,
		    &(smlm_trace_round_fields_t){ .first = (uint32_t)v[0] });
		break;
	case SMLM_TRACE_KIND_VERDICT:
		SMLM_TRACE_WRITE(w, verdict, f, &(smlm_trace_verdict_fields_t){
		    .app = (uint32_t)v[0], .verdict = (uint32_t)v[1] });
		break;
	case SMLM_TRACE_KIND_DISPATCH:
		SMLM_TRACE_WRITE(w, dispatch, f, &(smlm_trace_dispatch_fields_t){
		    .owner = (uint32_t)v[0], .worker = (uint32_t)v[1],
		    .credit = (uint32_t)v[2] });
		break;
	case SMLM_TRACE_KIND_PASS:
		SMLM_TRACE_WRITE(w, pass, f,
		    &(smlm_trace_pass_fields_t){ .worker = (uint32_t)v[0] });
		break;
	case SMLM_TRACE_KIND_TURN_END:
		SMLM_TRACE_WRITE(w, turn_end, f, &(smlm_trace_turn_end_fields_t){
		    .cause = (uint32_t)v[0], .credit = (uint32_t)v[1] });
		break;
	case SMLM_TRACE_KIND_TRANCHE:
		SMLM_TRACE_WRITE(w, tranche, f, &(smlm_trace_tranche_fields_t){
		    .kind = (uint32_t)v[0], .source = (uint32_t)v[1],
		    .account = (uint32_t)v[2], .cost = (uint32_t)v[3],
		    .subject = (uint32_t)v[4] });
		break;
	case SMLM_TRACE_KIND_LOAD:	/* a load's: no loader calls the writer */
	case SMLM_TRACE_KIND_ENTRY:
	case SMLM_TRACE_KIND_POLICY_ITEM:
	case SMLM_TRACE_KIND_STORAGE:
	case SMLM_TRACE_KIND_LEFT_OUT:
	case SMLM_TRACE_KIND_OVERFLOW:	/* the writer's own */
		break;
	}
}

static uint64_t
required(void *ctx, const uint8_t *init)
{
	(void)ctx;
	(void)init;
	return (0);
}

static void
start_reading(smlm_trace_reader_t *r, const sink_t *s)
{
	static const smlm_trace_limits_t limits = {
		.bytes = UINT64_MAX,
		.records = UINT64_MAX,
		.memory = UINT64_MAX,
		.fuel = UINT64_MAX,
		.loads = UINT64_MAX,
	};
	const smlm_trace_engine_t engine = {
		.cost_profile = COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t),
		.required = required,
	};

	smlm_trace_reader_init(r, SMLM_TRACE_MODE_TRACE, s->bytes, s->used,
	    &limits, &engine);
}

/* Whether rec is the record step wrote at position index, field by field. */
static bool
same(const smlm_trace_record_t *rec, uint64_t index, const step_t *step)
{
	smlm_trace_kind_info_t info;
	size_t length;

	if (rec->kind != step->kind || rec->index != index ||
	    rec->sequence != (uint32_t)index || rec->fuel != step->fuel ||
	    !smlm_trace_kind_lookup((uint8_t)step->kind, &info))
		return (false);
	length = info.fixed_bytes + (info.carries ? sizeof(smlm_event_t) : 0);
	if (rec->length != length)
		return (false);
	for (size_t i = 0; i < sizeof(layouts) / sizeof(layouts[0]); i++) {
		if (layouts[i].kind != step->kind)
			continue;
		for (size_t j = 0; j < layouts[i].count; j++) {
			const field_t *f = &layouts[i].fields[j];

			if (smlm_trace_field(rec, f->offset, f->size) !=
			    step->v[j])
				return (false);
		}
		/* The engine is handed no manifest: its digest is zero. */
		if (step->kind == SMLM_TRACE_KIND_INIT) {
			for (size_t k = 0;
			    k < SMLM_TRACE_INIT_MANIFEST_DIGEST_SIZE; k++)
				if (rec->payload[
				    SMLM_TRACE_INIT_MANIFEST_DIGEST_OFFSET + k] != 0)
					return (false);
		}
		return (step->event == NULL ||
		    memcmp(rec->payload + SMLM_TRACE_RECORD_EVENT_OFFSET,
		    step->event, sizeof(*step->event)) == 0);
	}
	return (false);
}

/* The records of a load: the writer writes none, because no loader calls it. */
static bool
load_kind(smlm_trace_kind_t kind)
{
	return (kind == SMLM_TRACE_KIND_LOAD || kind == SMLM_TRACE_KIND_ENTRY ||
	    kind == SMLM_TRACE_KIND_POLICY_ITEM ||
	    kind == SMLM_TRACE_KIND_STORAGE || kind == SMLM_TRACE_KIND_LEFT_OUT);
}

static void
test_round_trip(smlm_unit_t *unit)
{
	static sink_t s = { .cap = sizeof(s.bytes) };
	bool seen[SMLM_TRACE_KIND_COUNT + 1] = { false };
	smlm_trace_writer_t w;
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	uint64_t n = 0;

	smlm_trace_writer_init(&w, take, &s);
	for (size_t i = 0; i < NSTEPS; i++)
		write_step(&w, &script[i]);
	start_reading(&r, &s);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD) {
		SMLM_CHECK(unit, n < NSTEPS);
		SMLM_CHECK(unit, same(&rec, n, &script[n]));
		seen[rec.kind] = true;
		n++;
	}
	SMLM_CHECK_EQ(unit, smlm_trace_next(&r, &rec),
	    SMLM_TRACE_STATUS_COMPLETE);
	CHECK_U(unit, n, NSTEPS);
	CHECK_U(unit, s.calls, NSTEPS);
#define	COVERED(kind, name) do {					\
	smlm_trace_kind_info_t info;					\
									\
	SMLM_CHECK(unit, smlm_trace_kind_lookup(kind, &info));		\
	SMLM_CHECK(unit, seen[kind] || load_kind(kind) ||		\
	    (kind) == SMLM_TRACE_KIND_OVERFLOW);			\
} while (0);
	SMLM_TRACE_KIND_LIST(COVERED)
#undef COVERED
}

/*
 * A sink that refuses the eleventh record takes an overflow record with its
 * sequence number and fuel in its place and is handed nothing after it; the
 * trace reads back partial.
 */
static void
test_overflow(smlm_unit_t *unit)
{
	enum { REFUSED = 10 };
	static sink_t s;
	smlm_trace_writer_t w;
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	uint64_t n = 0;

	/* Room for the records before REFUSED and the overflow record. */
	smlm_trace_writer_init(&w, take, &s);
	s.cap = sizeof(s.bytes);
	for (size_t i = 0; i < REFUSED; i++)
		write_step(&w, &script[i]);
	s.cap = s.used + SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_OVERFLOW_SIZE;
	for (size_t i = REFUSED; i < NSTEPS; i++)
		write_step(&w, &script[i]);
	CHECK_U(unit, s.calls, REFUSED + 2);
	CHECK_U(unit, s.used, s.cap);

	start_reading(&r, &s);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD) {
		if (n < REFUSED)
			SMLM_CHECK(unit, same(&rec, n, &script[n]));
		n++;
	}
	SMLM_CHECK_EQ(unit, smlm_trace_next(&r, &rec),
	    SMLM_TRACE_STATUS_PARTIAL);
	CHECK_U(unit, n, REFUSED + 1);
	SMLM_CHECK_EQ(unit, rec.kind, SMLM_TRACE_KIND_OVERFLOW);
	CHECK_U(unit, rec.sequence, REFUSED);
	CHECK_U(unit, rec.fuel, script[REFUSED].fuel);
	CHECK_U(unit, rec.length, 0);
}

/*
 * A sink that refuses the first record, the init, is handed nothing after
 * it, not even an overflow record, which spec/trace refuses as a first
 * record: the trace is empty, and the reader refuses it.
 */
static void
test_overflow_first(smlm_unit_t *unit)
{
	static sink_t s;
	smlm_trace_writer_t w;

	/* Room for an overflow record but not for the init. */
	s.cap = SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_OVERFLOW_SIZE;
	smlm_trace_writer_init(&w, take, &s);
	for (size_t i = 0; i < NSTEPS; i++)
		write_step(&w, &script[i]);
	CHECK_U(unit, s.calls, 1);
	CHECK_U(unit, s.used, 0);
}

/*
 * A sink that refuses the overflow record too is handed nothing after it:
 * what it took before the refusal stays as it was.
 */
static void
test_overflow_refused(smlm_unit_t *unit)
{
	enum { REFUSED = 10 };
	static sink_t s;
	smlm_trace_writer_t w;
	size_t used;

	smlm_trace_writer_init(&w, take, &s);
	s.cap = sizeof(s.bytes);
	for (size_t i = 0; i < REFUSED; i++)
		write_step(&w, &script[i]);
	used = s.used;
	s.cap = used;
	for (size_t i = REFUSED; i < NSTEPS; i++)
		write_step(&w, &script[i]);
	CHECK_U(unit, s.calls, REFUSED + 2);
	CHECK_U(unit, s.used, used);
}

/* A writer with no sink writes nothing and fails nothing. */
static void
test_no_sink(smlm_unit_t *unit)
{
	smlm_trace_writer_t w;

	smlm_trace_writer_init(&w, NULL, NULL);
	for (size_t i = 0; i < NSTEPS; i++)
		write_step(&w, &script[i]);
	CHECK_U(unit, w.sequence, 0);
	SMLM_CHECK(unit, !w.ended);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_round_trip),
	SMLM_UNIT_CASE(test_overflow),
	SMLM_UNIT_CASE(test_overflow_first),
	SMLM_UNIT_CASE(test_overflow_refused),
	SMLM_UNIT_CASE(test_no_sink),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
