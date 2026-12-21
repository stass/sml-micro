/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The trace reader (src/trace_reader.h) against spec/trace: every vector
 * generated from its cases (tools/gen/trace_vectors.rb) gives the reading
 * the spec's model gives, a refusal with exactly its rule and sequence
 * number; the byte fixture of the base case (spec/bytes/trace_base.hex,
 * which spec/bytes/test_bytes.rb decodes on its own) reads whole with its
 * fields where the spec puts them; and the fuzz target's committed findings
 * replay.
 */

#include <dirent.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "fuzz_trace.h"
#include "smlm_trace_vectors.h"
#include "trace_reader.h"
#include "unit.h"

/* got == want, both unsigned. */
#define	CHECK_U(unit, got, want)					\
	SMLM_CHECK(unit, (uint64_t)(got) == (uint64_t)(want))

static uint64_t
required(void *ctx, const uint8_t *init)
{
	(void)init;
	return (*(const uint64_t *)ctx);
}

/* Reads v to its end; gives the status and the records read. */
static smlm_trace_status_t
read_vector(const smlm_trace_vector_t *v, smlm_trace_reader_t *r,
    uint64_t *records)
{
	static uint64_t need;
	smlm_trace_engine_t engine = {
		.cost_profile = v->cost_profile,
		.event_bytes = v->event_bytes,
		.required = required,
		.ctx = &need,
	};
	smlm_trace_record_t rec;
	smlm_trace_status_t status;

	need = v->requires;
	smlm_trace_reader_init(r, v->mode, v->bytes, v->size, &v->limits,
	    &engine);
	*records = 0;
	while ((status = smlm_trace_next(r, &rec)) == SMLM_TRACE_STATUS_RECORD)
		(*records)++;
	return (status);
}

/* Every vector reads as the model reads its case. */
static void
test_vectors(smlm_unit_t *unit)
{
	for (size_t i = 0; i < SMLM_TRACE_VECTOR_COUNT; i++) {
		const smlm_trace_vector_t *v = &smlm_trace_vectors[i];
		smlm_trace_reader_t r;
		uint64_t records;
		smlm_trace_status_t status = read_vector(v, &r, &records);
		uint32_t sequence = 0;
		smlm_trace_refusal_rule_t rule = 0;

		if (status == SMLM_TRACE_STATUS_REFUSED)
			rule = smlm_trace_refusal(&r, &sequence);
		if (status != v->reading || rule != v->rule ||
		    sequence != v->sequence) {
			char what[160];

			snprintf(what, sizeof(what),
			    "%s: status %d rule %d at %u, want %d %d at %u",
			    v->name, status, rule, sequence, v->reading,
			    v->rule, v->sequence);
			smlm_unit_fail(unit, __FILE__, __LINE__, what);
		}
	}
}

/* The end, once given, is given again. */
static void
test_end_stays(smlm_unit_t *unit)
{
	for (size_t i = 0; i < SMLM_TRACE_VECTOR_COUNT; i++) {
		const smlm_trace_vector_t *v = &smlm_trace_vectors[i];
		smlm_trace_reader_t r;
		smlm_trace_record_t rec = { .index = 99 };
		uint64_t records;
		smlm_trace_status_t status = read_vector(v, &r, &records);

		CHECK_U(unit, smlm_trace_next(&r, &rec), status);
		CHECK_U(unit, rec.index, 99);
	}
}

/* Reads the hex fixture at path into bytes; gives the count, or 0. */
static size_t
read_hex(const char *path, uint8_t *bytes, size_t cap)
{
	FILE *file = fopen(path, "r");
	size_t n = 0;
	int c;
	unsigned int byte;

	if (file == NULL)
		return (0);
	while ((c = fgetc(file)) != EOF) {
		if (c == '#') {
			while ((c = fgetc(file)) != EOF && c != '\n')
				;
		} else if (c != ' ' && c != '\n' && ungetc(c, file) != EOF) {
			if (n == cap || fscanf(file, "%2x", &byte) != 1)
				break;
			bytes[n++] = (uint8_t)byte;
		}
	}
	fclose(file);
	return (n);
}

/*
 * The base case's bytes read whole, and the fields the spec names hold the
 * case's values where its layouts put them.
 */
static void
test_base_fixture(smlm_unit_t *unit)
{
	static uint8_t bytes[1024];
	smlm_trace_limits_t limits = {
		.bytes = 4096, .records = 64, .memory = 65536, .fuel = 1000,
		.loads = 4,
	};
	uint64_t need = 4096;
	smlm_trace_engine_t engine = {
		.cost_profile = 1, .event_bytes = 16, .required = required,
		.ctx = &need,
	};
	smlm_trace_record_t recs[20];
	smlm_trace_reader_t r;
	size_t size = read_hex(SMLM_TRACE_BASE_HEX, bytes, sizeof(bytes));
	size_t n = 0;

	CHECK_U(unit, size, 644);
	smlm_trace_reader_init(&r, SMLM_TRACE_MODE_TRACE, bytes, size, &limits,
	    &engine);
	while (n < 20 && smlm_trace_next(&r, &recs[n]) ==
	    SMLM_TRACE_STATUS_RECORD)
		n++;
	CHECK_U(unit, n, 20);
	CHECK_U(unit, smlm_trace_next(&r, &recs[0]),
	    SMLM_TRACE_STATUS_COMPLETE);
	if (n != 20)
		return;
	CHECK_U(unit, recs[0].kind, SMLM_TRACE_KIND_INIT);
	CHECK_U(unit, smlm_trace_field(&recs[0],
	    SMLM_TRACE_INIT_QUEUE_RECORDS_OFFSET,
	    SMLM_TRACE_INIT_QUEUE_RECORDS_SIZE), 4);
	CHECK_U(unit, smlm_trace_field(&recs[4],
	    SMLM_TRACE_RUN_FUEL_OFFSET, SMLM_TRACE_RUN_FUEL_SIZE), 100);
	CHECK_U(unit, smlm_trace_field(&recs[10],
	    SMLM_TRACE_ADMIT_QUEUE_OFFSET, SMLM_TRACE_ADMIT_QUEUE_SIZE), 1);
	CHECK_U(unit, smlm_trace_field(&recs[7],
	    SMLM_TRACE_ADMIT_COUNT_OFFSET, SMLM_TRACE_ADMIT_COUNT_SIZE), 2);
	CHECK_U(unit, recs[8].length,
	    SMLM_TRACE_RECORD_SIZE + engine.event_bytes);
	CHECK_U(unit, recs[13].fuel, 7);
	CHECK_U(unit, recs[19].sequence, 19);
}

/* Every committed finding of the fuzz target replays without a crash. */
static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[1u << 16];
	char path[1024];
	struct dirent *entry;
	FILE *file;
	DIR *dir = opendir(SMLM_FUZZ_TRACE_FINDINGS);
	int n;

	SMLM_CHECK(unit, dir != NULL);
	if (dir == NULL)
		return;
	while ((entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.' ||
		    strcmp(entry->d_name, "README.md") == 0)
			continue;
		n = snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_TRACE_FINDINGS, entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(path) ||
		    (file = fopen(path, "rb")) == NULL) {
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    entry->d_name);
			continue;
		}
		smlm_fuzz_trace(input, fread(input, 1, sizeof(input), file));
		fclose(file);
	}
	closedir(dir);
}

/* The corpus the fuzz target starts from keeps its promises too. */
static void
test_vectors_fuzz(smlm_unit_t *unit)
{
	(void)unit;
	for (size_t i = 0; i < SMLM_TRACE_VECTOR_COUNT; i++)
		smlm_fuzz_trace(smlm_trace_vectors[i].bytes,
		    smlm_trace_vectors[i].size);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_end_stays),
	SMLM_UNIT_CASE(test_base_fixture),
	SMLM_UNIT_CASE(test_findings_replay),
	SMLM_UNIT_CASE(test_vectors_fuzz),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
