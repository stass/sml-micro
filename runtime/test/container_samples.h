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
 * base is the empty container (spec/bytes/empty_image.hex), which
 * test_container compares byte for byte; the other base has code, a
 * function table and padding.  smlm_sample_image() describes an accepted
 * image around a given code section and function table, for the tests of
 * the tools that read images.
 */

#ifndef SMLM_CONTAINER_SAMPLES_H
#define SMLM_CONTAINER_SAMPLES_H

#include <stddef.h>
#include <stdint.h>

#include "admission.h"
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
	const uint8_t	*contents;	/* bytes, or NULL for the pattern */
};

/*
 * An image as header values and records.  The encoder fills each section
 * with its contents, or a nonzero pattern when it has none, and leaves
 * every other byte after the directory zero, then sets poke_at to poke
 * (when poke_at is not zero), computes the CRC and adds crc_delta to it.
 * size is the count of bytes encoded, which may differ from total.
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

/*
 * Lays sample s out in the room bytes at out and returns its size, or 0
 * when it does not fit.
 */
size_t	smlm_sample_encode_into(const smlm_sample_t *s, uint8_t *out,
    size_t room);

/*
 * An accepted image holding code, table, shapes and constants as its code
 * section, function table, shape section and constant section (a NULL
 * section: the encoder's nonzero pattern), laid out as the full base is,
 * with kinds 5 and 7 empty and kind 6 the message limit alone; the sample
 * points at the four, which must outlive it.
 */
smlm_sample_t	smlm_sample_image(const uint8_t *code, uint32_t code_bytes,
    const uint8_t *table, uint32_t table_bytes, const uint8_t *shapes,
    uint32_t shapes_bytes, const uint8_t *constants,
    uint32_t constants_bytes);

/*
 * Where smlm_sample_program() puts the code section: right after the
 * header and a directory of the seven required records.
 */
#define	SMLM_SAMPLE_PROGRAM_CODE_AT	(SMLM_IMAGE_HEADER_SIZE + \
    7 * SMLM_IMAGE_DIRECTORY_RECORD_SIZE)

/*
 * Writes to out an accepted image whose code section and function table
 * hold the given bytes, the other required sections empty and no debug
 * section, and returns its size; 0, writing nothing, when it does not fit.
 */
size_t	smlm_sample_program(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, uint8_t out[SMLM_SAMPLE_MAX]);

/* The figures of a class that starts n processes in NORMAL memory. */
#define	SMLM_STARTS(n)							\
	.start = (n), .slots = (n), .memory = SMLM_IMAGE_PROCESS_MEMORY_NORMAL

/* The most process classes smlm_sample_app() lays out. */
#define	SMLM_SAMPLE_CLASSES	4

/*
 * The same image with the count classes at classes as its table of process
 * classes, counted by its header; 0 too for more than SMLM_SAMPLE_CLASSES.
 */
size_t	smlm_sample_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, uint8_t out[SMLM_SAMPLE_MAX]);

/*
 * The same image again with the schema_words words at schemas as its schema
 * section, or an empty one for a null schemas.
 */
size_t	smlm_sample_messaging_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const uint32_t *schemas, size_t schema_words,
    uint8_t out[SMLM_SAMPLE_MAX]);

/*
 * A need of a class: the identification of its kind, the name of its field,
 * which ends with a zero byte, and its request, for the name asked, which ends so
 * too, or null for none.  A value that is the length of a string is
 * SMLM_SAMPLE_STRING() of it, and the bytes of all of them are at strings.
 */
#define	SMLM_SAMPLE_STRING(length)					\
	((int64_t)SMLM_IMAGE_STRING_VALUE << 32 | (length))

typedef struct smlm_sample_need smlm_sample_need_t;

struct smlm_sample_need {
	uint8_t		 kind[SMLM_IMAGE_PROCESS_NEED_KIND_SIZE];
	const char	*field;
	const char	*asked;
	const int64_t	*values;
	uint32_t	 value_count;
	uint32_t	 end;
	const uint8_t	*strings;
	uint32_t	 strings_bytes;
};

/*
 * The most needs and the most bytes of their names and their requests that
 * smlm_sample_devices_app() lays out.
 */
#define	SMLM_SAMPLE_NEEDS	16
#define	SMLM_SAMPLE_NAMES	320

/*
 * smlm_sample_app() with the needs that its classes count, class by class, at
 * needs; 0 too for more than there is room for.
 */
size_t	smlm_sample_devices_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs,
    uint8_t out[SMLM_SAMPLE_MAX]);

/*
 * The same with settings behind the needs of the classes at needs; it says that
 * it has settings whatever their count.  Its first class restarts unless
 * restart_limit is 0.
 */
size_t	smlm_sample_settings_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs, uint32_t settings,
    uint32_t restart_limit, uint8_t out[SMLM_SAMPLE_MAX]);

/*
 * The same whose first class restarts after a fault and a return, at most limit
 * times in a second.
 */
size_t	smlm_sample_restarting_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs, uint32_t limit,
    uint8_t out[SMLM_SAMPLE_MAX]);

/*
 * The app of smlm_sample_devices_app() whose shape section is the shapes_bytes
 * bytes at shapes, for the closures that its code makes.
 */
size_t	smlm_sample_calling_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs, const uint8_t *shapes,
    size_t shapes_bytes, uint8_t out[SMLM_SAMPLE_MAX]);

/*
 * The app of smlm_sample_devices_app() with the schema section that
 * smlm_sample_messaging_app() takes; its first class restarts unless
 * restart_limit is 0.
 */
size_t	smlm_sample_messaging_devices_app(const uint8_t *code,
    size_t code_bytes, const uint8_t *table, size_t table_bytes,
    const smlm_class_t *classes, size_t count, const uint32_t *schemas,
    size_t schema_words, const smlm_sample_need_t *needs,
    uint32_t restart_limit, uint8_t out[SMLM_SAMPLE_MAX]);

/* The same with the shape section that smlm_sample_calling_app() takes. */
size_t	smlm_sample_lending_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const uint32_t *schemas, size_t schema_words,
    const smlm_sample_need_t *needs, uint32_t restart_limit,
    const uint8_t *shapes, size_t shapes_bytes,
    uint8_t out[SMLM_SAMPLE_MAX]);

#endif
