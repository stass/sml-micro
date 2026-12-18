/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Images for the container reader's tests and its fuzz target's seeds: two
 * accepted bases and, for every rule of container.h, a forbidden sample
 * derived from a base by one edit and refused for exactly that rule.
 *
 * A sample is described, not written out: its header values and its
 * directory records, which smlm_sample_encode() lays out with the CRC the
 * reader expects, so that an edit breaks one rule and no other.  The empty
 * base is the empty container of M0.6 (spec/bytes/empty_image.hex), which
 * test_container compares byte for byte; the other base has code, a
 * function table and padding.
 */

#ifndef SMLM_CONTAINER_SAMPLES_H
#define SMLM_CONTAINER_SAMPLES_H

#include <stddef.h>
#include <stdint.h>

#include "container.h"

/* Room for every sample: a header, 33 records and a few sections. */
#define	SMLM_SAMPLE_MAX		1024
#define	SMLM_SAMPLE_RECORDS	33

typedef struct smlm_sample_record smlm_sample_record_t;

struct smlm_sample_record {
	uint16_t	kind;
	uint16_t	flags;
	uint32_t	offset;
	uint32_t	bytes;
};

/*
 * An image as header values and records.  The encoder fills each section
 * with a nonzero pattern and leaves every other byte after the directory
 * zero, then sets poke_at to poke (when poke_at is not zero), computes the
 * CRC and adds crc_delta to it.  size is the count of bytes encoded, which
 * may differ from total.
 */
typedef struct smlm_sample smlm_sample_t;

struct smlm_sample {
	uint32_t		magic;
	uint8_t			major, minor;
	uint16_t		header_bytes;
	uint32_t		total;
	uint32_t		features;
	uint32_t		directory;
	uint16_t		section_count;
	uint16_t		cost_profile;
	uint16_t		process_classes;
	uint16_t		import_abi;
	uint32_t		crc_delta;
	uint32_t		poke_at;
	uint8_t			poke;
	size_t			size;
	smlm_sample_record_t	records[SMLM_SAMPLE_RECORDS];
};

/* A named sample and what the reader must answer for it. */
typedef struct smlm_named_sample smlm_named_sample_t;

struct smlm_named_sample {
	const char		*name;
	smlm_container_rule_t	 rule;
	smlm_sample_t		 sample;
};

/*
 * Every sample: the two bases, accepted, first, then one or more forbidden
 * samples for each rule; *count receives their number.  Built afresh on
 * each call into storage the call owns until the next.
 */
const smlm_named_sample_t *smlm_samples(size_t *count);

/* Lays sample s out in out and returns its size, at most SMLM_SAMPLE_MAX. */
size_t	smlm_sample_encode(const smlm_sample_t *s,
    uint8_t out[SMLM_SAMPLE_MAX]);

#endif
