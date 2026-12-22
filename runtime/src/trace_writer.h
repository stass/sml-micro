/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The writer of the replay trace (the format is spec/trace's, its layouts and
 * encoders generated into smlm_trace.h).
 *
 * Every record is written through SMLM_TRACE_WRITE(), which asks whether
 * anybody reads the trace and, if so, calls the one function of the record's
 * kind, with the fuel count for the header and the fields of the payload.
 * With no reader it evaluates none of them, so nothing is gathered for a
 * record that goes nowhere.  A build check lets no other source call the
 * functions, so no site can forget to ask.  The writer numbers
 * the record, stores the header and every field of the payload at the
 * offset and width smlm_trace.h gives, and hands the whole record to the
 * port's sink.  When the sink refuses a record, the writer hands it one
 * overflow record in its place, with the refused record's sequence number,
 * and writes nothing more, so a trace never overwrites.  When the refused
 * record is the first, the writer hands it nothing more, not even the
 * overflow, which spec/trace refuses as a first record: the trace is empty.
 * A writer has its sink from its setup or never; one with no sink writes
 * nothing.
 *
 * Every byte of a record is written and none comes from the memory of a C
 * object: the header and each payload are stored field by field by the
 * generated encoders, whose fields tile them, and each member of a host
 * structure that a record holds is copied at its declared width, which the
 * writer asserts equals the width spec/trace gives it.  The one structure
 * copied whole is the event of a record, which smlmicro.h asserts has no
 * padding (tracker event_record_padding).
 *
 * A record the writer writes passes the trace reader (trace_reader.h) when
 * the calls follow the grammar of a trace; test_trace_writer reads every
 * kind back.  The writer has no static state: its storage is the caller's,
 * and only these functions change it.  It writes none of a load's records
 * (load, entry, policy_item, storage, left_out): no loader calls it.
 */

#ifndef SMLM_TRACE_WRITER_H
#define SMLM_TRACE_WRITER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_trace.h"
#include "smlmicro.h"

/* The port's trace sink: the function type of smlm_port_t's trace. */
typedef typeof(*((smlm_port_t *)0)->trace) smlm_trace_sink_fn;

typedef struct smlm_trace_writer smlm_trace_writer_t;

struct smlm_trace_writer {
	smlm_trace_sink_fn	*sink;		/* null: no trace */
	void			*ctx;
	uint32_t		 sequence;	/* the next record's */
	bool			 taken;		/* the sink took a record */
	bool			 ended;		/* the sink refused a record */
};

/* Starts a trace: the next record written is the first, sequence 0. */
void	smlm_trace_writer_init(smlm_trace_writer_t *w, smlm_trace_sink_fn *sink,
	    void *ctx);

/*
 * Whether a record written now has a reader: a sink that has refused none.
 * The answer is no from the setup on without a sink, and from the first
 * refusal on with one.
 */
static inline bool
smlm_trace_has_reader(const smlm_trace_writer_t *w)
{
#ifdef SMLM_TRACE_WRITER_SEED_UNASKED
	/* Seeded fault: every record is built, read or not. */
	return (true);
#endif
	return (w->sink != NULL && !w->ended);
}

/*
 * Writes the record of the kind name (init, start, observe and so on, as in
 * the functions below) if the trace has a reader: fuel is the fuel count,
 * and the rest are the arguments that follow it in the kind's function.
 * They are evaluated only for a reader, so they must have no effect.
 */
#define	SMLM_TRACE_WRITE(w, name, fuel, ...) do {			\
	smlm_trace_writer_t *writer_ = (w);				\
									\
	if (smlm_trace_has_reader(writer_))				\
		smlm_trace_build_##name(writer_,			\
		    (fuel) __VA_OPT__(,) __VA_ARGS__);			\
} while (0)

/*
 * The functions behind SMLM_TRACE_WRITE(), which alone calls them: each
 * builds one record and hands it to the sink, so the writer must have a
 * reader.
 */

/*
 * The record of smlm_init(): the format version, the size of an event
 * record and the members of config are the writer's to fill; the cost
 * profile, the port's tick_hz, the set of arena classes the host supplied
 * (bit c for the class whose SMLM_MEMORY_ code is c) and the build
 * identifier are the caller's.
 */
void	smlm_trace_build_init(smlm_trace_writer_t *w, uint64_t fuel,
	    uint32_t cost_profile, uint32_t tick_hz, const smlm_config_t *config,
	    uint32_t arena_classes, uint32_t build_id);

/* The record of smlm_start(), which has no payload. */
void	smlm_trace_build_start(smlm_trace_writer_t *w, uint64_t fuel);

/* One admitted event record of queue, copied whole. */
void	smlm_trace_build_record(smlm_trace_writer_t *w, uint64_t fuel,
	    uint32_t queue, const smlm_event_t *event);

/* What smlm_run() returned. */
void	smlm_trace_build_return(smlm_trace_writer_t *w, uint64_t fuel,
	    const smlm_result_t *result);

/*
 * The other kinds whose payload a gate has stated, each from the structure
 * of its fields that smlm_trace.h declares.  An enumerated field takes a
 * code of smlm_trace.h (SMLM_TRACE_VERDICT_VERDICT_, SMLM_TRACE_TURN_END_CAUSE_,
 * SMLM_TRACE_TRANCHE_KIND_); a code of the interface (result.code,
 * stop_app.app) the value smlmicro.h gives it.
 */
#define	SMLM_TRACE_BUILD_DECLARE(name)					\
	void	smlm_trace_build_##name(smlm_trace_writer_t *w, uint64_t fuel,	\
		    const smlm_trace_##name##_fields_t *v)
SMLM_TRACE_BUILD_DECLARE(stop_app);
SMLM_TRACE_BUILD_DECLARE(result);
SMLM_TRACE_BUILD_DECLARE(run);
SMLM_TRACE_BUILD_DECLARE(observe);
SMLM_TRACE_BUILD_DECLARE(admit);
SMLM_TRACE_BUILD_DECLARE(stop);
SMLM_TRACE_BUILD_DECLARE(period);
SMLM_TRACE_BUILD_DECLARE(round);
SMLM_TRACE_BUILD_DECLARE(verdict);
SMLM_TRACE_BUILD_DECLARE(dispatch);
SMLM_TRACE_BUILD_DECLARE(pass);
SMLM_TRACE_BUILD_DECLARE(turn_end);
SMLM_TRACE_BUILD_DECLARE(tranche);
#undef SMLM_TRACE_BUILD_DECLARE

#endif /* !SMLM_TRACE_WRITER_H */
