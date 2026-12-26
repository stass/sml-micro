/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The container reader's samples (container_samples.h). */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "container_samples.h"
#include "least_quotas.h"
#include "smlm_image.h"

static void
put16(uint8_t *p, uint32_t v)
{
	p[0] = (uint8_t)v;
	p[1] = (uint8_t)(v >> 8);
}

static void
put32(uint8_t *p, uint32_t v)
{
	put16(p, v);
	put16(p + 2, v >> 16);
}

/* IEEE CRC-32, reflected, over count bytes. */
static uint32_t
crc32(const uint8_t *p, size_t count)
{
	uint32_t crc = 0xFFFFFFFFu;

	for (size_t i = 0; i < count; i++) {
		crc ^= p[i];
		for (int bit = 0; bit < 8; bit++)
			crc = (crc & 1u) ? (crc >> 1) ^ 0xEDB88320u : crc >> 1;
	}
	return (crc ^ 0xFFFFFFFFu);
}

size_t
smlm_sample_encode(const smlm_sample_t *s, uint8_t out[SMLM_SAMPLE_MAX])
{
	return (smlm_sample_encode_into(s, out, SMLM_SAMPLE_MAX));
}

size_t
smlm_sample_encode_into(const smlm_sample_t *s, uint8_t *out, size_t room)
{
	const size_t size = s->size != 0 ? s->size : s->total;
	size_t i;

	if (size > room || room < SMLM_IMAGE_HEADER_SIZE)
		return (0);
	memset(out, 0, room);
	/* Sections first, so that a record placed over the header loses. */
	for (i = 0; i < s->section_count && i < SMLM_SAMPLE_RECORDS; i++) {
		const smlm_sample_record_t *r = &s->records[i];

		if (r->offset > room || r->bytes > room - r->offset)
			continue;
		if (r->contents != NULL)
			memcpy(out + r->offset, r->contents, r->bytes);
		else
			memset(out + r->offset, 0xA0 + (int)i, r->bytes);
	}
	for (i = 0; i < s->section_count && i < SMLM_SAMPLE_RECORDS; i++) {
		const smlm_sample_record_t *r = &s->records[i];
		const size_t at = i * SMLM_IMAGE_DIRECTORY_RECORD_SIZE;
		uint8_t *p;

		if (s->directory > room ||
		    at + SMLM_IMAGE_DIRECTORY_RECORD_SIZE > room - s->directory)
			break;
		p = out + s->directory + at;
		put16(p + SMLM_IMAGE_DIRECTORY_RECORD_KIND_OFFSET, r->kind);
		put16(p + SMLM_IMAGE_DIRECTORY_RECORD_FLAGS_OFFSET, r->flags);
		put32(p + SMLM_IMAGE_DIRECTORY_RECORD_OFFSET_OFFSET, r->offset);
		put32(p + SMLM_IMAGE_DIRECTORY_RECORD_BYTES_OFFSET, r->bytes);
	}
	put32(out + SMLM_IMAGE_HEADER_MAGIC_OFFSET, s->magic);
	out[SMLM_IMAGE_HEADER_MAJOR_OFFSET] = s->major;
	out[SMLM_IMAGE_HEADER_MINOR_OFFSET] = s->minor;
	put16(out + SMLM_IMAGE_HEADER_HEADER_BYTES_OFFSET, s->header_bytes);
	put32(out + SMLM_IMAGE_HEADER_TOTAL_BYTES_OFFSET, s->total);
	put32(out + SMLM_IMAGE_HEADER_REQUIRED_FEATURES_OFFSET, s->features);
	put32(out + SMLM_IMAGE_HEADER_DIRECTORY_OFFSET_OFFSET, s->directory);
	put16(out + SMLM_IMAGE_HEADER_SECTION_COUNT_OFFSET, s->section_count);
	put16(out + SMLM_IMAGE_HEADER_COST_PROFILE_OFFSET, s->cost_profile);
	put16(out + SMLM_IMAGE_HEADER_PROCESS_CLASS_COUNT_OFFSET,
	    s->process_classes);
	put16(out + SMLM_IMAGE_HEADER_IMPORT_ABI_OFFSET, s->import_abi);
	put32(out + SMLM_IMAGE_HEADER_CRC32_OFFSET, 0);
	if (s->poke_at != 0 && s->poke_at < room)
		out[s->poke_at] = s->poke;
	put32(out + SMLM_IMAGE_HEADER_CRC32_OFFSET,
	    crc32(out, size) + s->crc_delta);
	return (size);
}

/* The empty container: kinds 1 to 7, all empty, 116 bytes. */
static smlm_sample_t
empty_base(void)
{
	smlm_sample_t s = {
		.magic = SMLM_IMAGE_MAGIC,
		.major = SMLM_IMAGE_MAJOR_VERSION,
		.minor = SMLM_IMAGE_MINOR_VERSION,
		.header_bytes = SMLM_IMAGE_HEADER_SIZE,
		.total = 116,
		.directory = SMLM_IMAGE_HEADER_SIZE,
		.section_count = 7,
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.import_abi = SMLM_IMAGE_IMPORT_ABI,
	};

	for (uint16_t k = 0; k < 7; k++)
		s.records[k] = (smlm_sample_record_t){ .kind = k + 1,
		    .offset = 116 };
	return (s);
}

/*
 * Code of 6 bytes at 116, two bytes of padding, a function table of 4 bytes
 * at 124, kinds 3 to 7 empty at the end, 128.
 */
static smlm_sample_t
full_base(void)
{
	smlm_sample_t s = empty_base();

	s.total = 128;
	s.records[0] = (smlm_sample_record_t){ .kind = 1, .offset = 116,
	    .bytes = 6 };
	s.records[1] = (smlm_sample_record_t){ .kind = 2, .offset = 124,
	    .bytes = 4 };
	for (int k = 2; k < 7; k++)
		s.records[k].offset = 128;
	return (s);
}

/*
 * full_base with an eighth record, which moves every section 12 bytes on,
 * and a debug section of 2 bytes at 140, padded to 144.
 */
static smlm_sample_t
with_debug(void)
{
	smlm_sample_t s = full_base();

	s.section_count = 8;
	s.total = 144;
	for (int k = 0; k < 7; k++)
		s.records[k].offset += 12;
	s.records[7] = (smlm_sample_record_t){ .kind = 8, .offset = 140,
	    .bytes = 2 };
	return (s);
}

/* The offset rounded up to the alignment. */
static uint32_t
aligned(uint32_t offset)
{
	return ((offset + SMLM_IMAGE_ALIGNMENT - 1) / SMLM_IMAGE_ALIGNMENT *
	    SMLM_IMAGE_ALIGNMENT);
}

smlm_sample_t
smlm_sample_image(const uint8_t *code, uint32_t code_bytes,
    const uint8_t *table, uint32_t table_bytes, const uint8_t *shapes,
    uint32_t shapes_bytes, const uint8_t *constants, uint32_t constants_bytes)
{
	smlm_sample_t s = full_base();
	const uint32_t code_at = s.records[0].offset;
	const uint32_t table_at = aligned(code_at + code_bytes);
	const uint32_t shapes_at = aligned(table_at + table_bytes);
	const uint32_t constants_at = aligned(shapes_at + shapes_bytes);
	const uint32_t end = aligned(constants_at + constants_bytes);

	s.total = end + SMLM_IMAGE_APP_QUOTA_SIZE;
	s.records[0] = (smlm_sample_record_t){ .kind = 1, .offset = code_at,
	    .bytes = code_bytes, .contents = code };
	s.records[1] = (smlm_sample_record_t){ .kind = 2, .offset = table_at,
	    .bytes = table_bytes, .contents = table };
	s.records[2] = (smlm_sample_record_t){
	    .kind = SMLM_IMAGE_SECTION_KIND_SHAPES, .offset = shapes_at,
	    .bytes = shapes_bytes, .contents = shapes };
	s.records[3] = (smlm_sample_record_t){
	    .kind = SMLM_IMAGE_SECTION_KIND_CONSTANTS, .offset = constants_at,
	    .bytes = constants_bytes, .contents = constants };
	s.records[4].offset = end;
	s.records[5] = (smlm_sample_record_t){
	    .kind = SMLM_IMAGE_SECTION_KIND_NEEDS_QUOTAS_AND_PROCESS_CLASSES,
	    .offset = end, .bytes = SMLM_IMAGE_APP_QUOTA_SIZE,
	    .contents = smlm_least_quotas };
	s.records[6].offset = s.total;
	return (s);
}

#define	SAMPLE(n, r, s)	samples[count++] = (smlm_named_sample_t){	\
	.name = (n), .rule = SMLM_CONTAINER_##r, .sample = (s) }

const smlm_named_sample_t *
smlm_samples(size_t *count_out)
{
	static smlm_named_sample_t samples[64];
	size_t count = 0;
	smlm_sample_t s;

	SAMPLE("empty", ACCEPTED, empty_base());
	SAMPLE("full", ACCEPTED, full_base());
	SAMPLE("debug", ACCEPTED, with_debug());
	s = full_base();
	s.records[2].kind = 7;
	s.records[6].kind = 3;
	SAMPLE("kinds_in_any_order", ACCEPTED, s);

	s = empty_base(); s.size = SMLM_IMAGE_HEADER_SIZE - 1;
	SAMPLE("header_truncated", HEADER_TRUNCATED, s);
	s = empty_base(); s.size = 0;
	s.total = 0;
	SAMPLE("no_bytes", HEADER_TRUNCATED, s);
	s = empty_base(); s.magic ^= 1;
	SAMPLE("magic", MAGIC_NOT_SMLM, s);
	s = empty_base(); s.major = 2;
	SAMPLE("major", VERSION_UNSUPPORTED, s);
	s = empty_base(); s.minor ^= 1;
	SAMPLE("minor", VERSION_UNSUPPORTED, s);
	s = empty_base(); s.features = 0x80000000u;
	SAMPLE("feature", UNKNOWN_FEATURE, s);
	s = empty_base(); s.features = SMLM_IMAGE_SETTINGS_FEATURE << 1;
	SAMPLE("next_feature", UNKNOWN_FEATURE, s);
	s = empty_base(); s.features = SMLM_IMAGE_SETTINGS_FEATURE;
	SAMPLE("settings", ACCEPTED, s);
	s = empty_base(); s.header_bytes = 36;
	SAMPLE("header_bytes", HEADER_BYTES_NOT_HEADER_SIZE, s);
	s = empty_base(); s.total = 120;
	s.size = 116;
	SAMPLE("total_above_size", TOTAL_NOT_IMAGE_SIZE, s);
	s = empty_base(); s.size = 120;
	SAMPLE("total_below_size", TOTAL_NOT_IMAGE_SIZE, s);
	s = empty_base(); s.total = 118;
	SAMPLE("total_unaligned", TOTAL_UNALIGNED, s);
	s = empty_base(); s.directory = 36;
	SAMPLE("directory_offset", DIRECTORY_NOT_AFTER_HEADER, s);
	s = empty_base(); s.section_count = 33;
	SAMPLE("too_many_sections", TOO_MANY_SECTIONS, s);
	s = empty_base(); s.total = 112;
	SAMPLE("directory_past_end", DIRECTORY_PAST_END, s);

	s = full_base(); s.records[3].kind = 9;
	SAMPLE("kind_9", UNKNOWN_KIND, s);
	s = full_base(); s.records[0].kind = 0;
	SAMPLE("kind_0", UNKNOWN_KIND, s);
	s = full_base(); s.records[1].flags = 1;
	SAMPLE("flags", NONZERO_FLAGS, s);
	s = full_base(); s.records[1].offset = 122;
	SAMPLE("misaligned", MISALIGNED_SECTION, s);
	s = full_base(); s.records[0].offset = 112;
	SAMPLE("in_directory", SECTION_IN_HEADER_OR_DIRECTORY, s);
	s = full_base(); s.records[0].offset = 0;
	s.records[0].bytes = 4;
	SAMPLE("in_header", SECTION_IN_HEADER_OR_DIRECTORY, s);
	s = full_base();
	s.records[0] = full_base().records[1];
	s.records[1] = full_base().records[0];
	SAMPLE("not_ascending", SECTIONS_NOT_ASCENDING, s);
	s = full_base(); s.records[0].bytes = 10;
	SAMPLE("overlap", SECTIONS_OVERLAP, s);
	s = full_base(); s.records[6].bytes = 4;
	SAMPLE("past_end", SECTION_PAST_END, s);
	s = full_base(); s.records[6].offset = 0xFFFFFFFCu;
	SAMPLE("past_end_far", SECTION_PAST_END, s);
	s = full_base(); s.records[6].bytes = 0xFFFFFFFFu;
	SAMPLE("past_end_wraps", SECTION_PAST_END, s);
	s = full_base(); s.records[6].kind = 3;
	SAMPLE("duplicate_kind", DUPLICATE_KIND, s);
	s = full_base(); s.poke_at = 122;
	s.poke = 1;
	SAMPLE("padding_between", PADDING_NOT_ZERO, s);
	s = full_base(); s.records[0].offset = 120;
	s.records[0].bytes = 2;
	s.poke_at = 117;
	s.poke = 1;
	SAMPLE("padding_after_directory", PADDING_NOT_ZERO, s);
	s = with_debug(); s.poke_at = 143;
	s.poke = 1;
	SAMPLE("padding_at_end", PADDING_NOT_ZERO, s);
	s = empty_base(); s.section_count = 6;
	SAMPLE("missing_kind", MISSING_REQUIRED_KIND, s);
	s = full_base(); s.total = 132;
	SAMPLE("trailing_data", TRAILING_DATA, s);
	s = empty_base(); s.crc_delta = 1;
	SAMPLE("crc", CRC_MISMATCH, s);
	s = empty_base(); s.cost_profile = SMLM_IMAGE_COST_PROFILE - 1;
	SAMPLE("cost_profile_earlier", COST_PROFILE_UNSUPPORTED, s);
	s = empty_base(); s.cost_profile = SMLM_IMAGE_COST_PROFILE + 1;
	SAMPLE("cost_profile_later", COST_PROFILE_UNSUPPORTED, s);
	s = empty_base(); s.import_abi = 0;
	SAMPLE("import_abi", IMPORT_ABI_UNSUPPORTED, s);

	*count_out = count;
	return (samples);
}

size_t
smlm_sample_program(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, uint8_t out[SMLM_SAMPLE_MAX])
{
	smlm_sample_t s;

	if (code_bytes > SMLM_SAMPLE_MAX || table_bytes > SMLM_SAMPLE_MAX)
		return (0);
	s = smlm_sample_image(code, (uint32_t)code_bytes, table,
	    (uint32_t)table_bytes, NULL, 0, NULL, 0);
	if (s.total > SMLM_SAMPLE_MAX)
		return (0);
	return (smlm_sample_encode(&s, out));
}

size_t
smlm_sample_app(const uint8_t *code, size_t code_bytes, const uint8_t *table,
    size_t table_bytes, const smlm_class_t *classes, size_t count,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	return (smlm_sample_messaging_app(code, code_bytes, table,
	    table_bytes, classes, count, NULL, 0, out));
}

/*
 * Gives the section of kind bytes bytes at contents and moves those behind it
 * to follow: the records of the base stand in the order of their sections.
 */
static void
replace_section(smlm_sample_t *s, smlm_image_section_kind_t kind,
    const uint8_t *contents, uint32_t bytes)
{
	size_t at = 0;
	uint32_t more;

	while (s->records[at].kind != kind)
		at++;
	more = aligned(bytes) - aligned(s->records[at].bytes);
	for (size_t r = at + 1; r < s->section_count; r++)
		s->records[r].offset += more;
	s->records[at].contents = contents;
	s->records[at].bytes = bytes;
	s->total += more;
}

/* Writes the request of need, if it has one, to out; returns its bytes. */
static size_t
put_request(const smlm_sample_need_t *need, uint8_t *out)
{
	size_t at = SMLM_IMAGE_DEVICE_REQUEST_SIZE, bytes;

	if (need->asked == NULL)
		return (0);
	bytes = strlen(need->asked);
	out[SMLM_IMAGE_DEVICE_REQUEST_VALUE_COUNT_OFFSET] =
	    (uint8_t)need->value_count;
	out[SMLM_IMAGE_DEVICE_REQUEST_VALUE_COUNT_OFFSET + 1] =
	    (uint8_t)(need->value_count >> 8);
	out[SMLM_IMAGE_DEVICE_REQUEST_END_POLICY_OFFSET] = (uint8_t)need->end;
	out[SMLM_IMAGE_DEVICE_REQUEST_NAME_BYTES_OFFSET] = (uint8_t)bytes;
	for (uint32_t i = 0; i < need->value_count; i++) {
		put32(out + at, (uint32_t)need->values[i]);
		put32(out + at + 4, (uint32_t)((uint64_t)need->values[i] >> 32));
		at += SMLM_IMAGE_REQUEST_VALUE_SIZE;
	}
	memcpy(out + at, need->asked, bytes);
	if (need->strings_bytes != 0)
		memcpy(out + at + bytes, need->strings, need->strings_bytes);
	return (at + bytes + need->strings_bytes);
}

/*
 * Writes the count needs at needs, their names and their requests to out, and
 * returns how many bytes they take, or 0 when there is no room.
 */
static size_t
put_needs(const smlm_sample_need_t *needs, size_t count, uint8_t *out)
{
	uint8_t *names = out + count * SMLM_IMAGE_PROCESS_NEED_SIZE;
	size_t end = 0, asked = 0, bytes;

	if (count > SMLM_SAMPLE_NEEDS)
		return (0);
	for (size_t i = 0; i < count; i++) {
		end += strlen(needs[i].field);
		if (needs[i].asked != NULL)
			asked += SMLM_IMAGE_DEVICE_REQUEST_SIZE +
			    needs[i].value_count * SMLM_IMAGE_REQUEST_VALUE_SIZE +
			    strlen(needs[i].asked) + needs[i].strings_bytes;
	}
	if (end + asked > SMLM_SAMPLE_NAMES)
		return (0);
	bytes = count * SMLM_IMAGE_PROCESS_NEED_SIZE + end + asked;
	asked = end;
	end = 0;
	for (size_t i = 0; i < count; i++) {
		memcpy(names + end, needs[i].field, strlen(needs[i].field));
		end += strlen(needs[i].field);
		memcpy(out + SMLM_IMAGE_PROCESS_NEED_KIND_OFFSET, needs[i].kind,
		    sizeof(needs[i].kind));
		put32(out + SMLM_IMAGE_PROCESS_NEED_NAME_END_OFFSET,
		    (uint32_t)end);
		out += SMLM_IMAGE_PROCESS_NEED_SIZE;
	}
	/* The requests, counted from the end of the names. */
	names += asked;
	out -= count * SMLM_IMAGE_PROCESS_NEED_SIZE;
	asked = 0;
	for (size_t i = 0; i < count; i++) {
		asked += put_request(&needs[i], names + asked);
		put32(out + SMLM_IMAGE_PROCESS_NEED_REQUEST_END_OFFSET,
		    (uint32_t)asked);
		out += SMLM_IMAGE_PROCESS_NEED_SIZE;
	}
	return (bytes);
}

/*
 * The one writer of an app's image: its classes, with their needs or none, and
 * its schemas or none; the first class restarts unless restart_limit is 0.  The
 * last needs are its settings, which a null settings says it does not count.
 */
static size_t
sample_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const uint32_t *schemas, size_t schema_words,
    const smlm_sample_need_t *needs, uint32_t restart_limit,
    const uint8_t *shapes, size_t shapes_bytes, const uint32_t *settings,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	uint8_t quotas[SMLM_IMAGE_APP_QUOTA_SIZE +
	    SMLM_SAMPLE_CLASSES * SMLM_IMAGE_PROCESS_CLASS_SIZE +
	    SMLM_IMAGE_CLASS_RESTART_SIZE + SMLM_IMAGE_APP_SETTINGS_SIZE +
	    SMLM_SAMPLE_NEEDS * SMLM_IMAGE_PROCESS_NEED_SIZE +
	    SMLM_SAMPLE_NAMES];
	smlm_sample_t s;
	size_t at, need_count = 0, need_bytes;

	if (code_bytes > SMLM_SAMPLE_MAX || table_bytes > SMLM_SAMPLE_MAX ||
	    count > SMLM_SAMPLE_CLASSES)
		return (0);
	memcpy(quotas, smlm_least_quotas, sizeof(smlm_least_quotas));
	at = sizeof(smlm_least_quotas);
	for (size_t i = 0; i < count; i++) {
		const uint32_t words[] = { classes[i].entry,
		    classes[i].stack_bytes, classes[i].heap_space_bytes,
		    classes[i].scratch_bytes,
		    classes[i].start | classes[i].slots << 16,
		    classes[i].memory | classes[i].needs << 8 |
		    classes[i].registrations << 16,
		    classes[i].mailbox,
		    classes[i].mailbox_bytes };

		for (size_t w = 0; w < sizeof(words) / sizeof(words[0]); w++)
			for (int shift = 0; shift < 32; shift += 8)
				quotas[at++] = (uint8_t)(words[w] >> shift);
		need_count += classes[i].needs;
	}
	if (restart_limit != 0) {
		const uint32_t words[] = { SMLM_IMAGE_FAULT_POLICY_RESTART << 16 |
		    SMLM_IMAGE_EXIT_POLICY_RESTART << 24, restart_limit, 1000 };

		quotas[SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_OFFSET] = 1;
		for (size_t w = 0; w < sizeof(words) / sizeof(words[0]); w++)
			for (int shift = 0; shift < 32; shift += 8)
				quotas[at++] = (uint8_t)(words[w] >> shift);
	}
	if (settings != NULL) {
		put32(quotas + at, *settings);
		at += SMLM_IMAGE_APP_SETTINGS_SIZE;
		need_count += *settings;
	}
	if (needs != NULL) {
		need_bytes = put_needs(needs, need_count, quotas + at);
		if (need_bytes == 0)
			return (0);
		at += need_bytes;
	}
	s = smlm_sample_image(code, (uint32_t)code_bytes, table,
	    (uint32_t)table_bytes, shapes, (uint32_t)shapes_bytes, NULL, 0);
	s.process_classes = (uint16_t)count;
	if (settings != NULL)
		s.features = SMLM_IMAGE_SETTINGS_FEATURE;
	replace_section(&s,
	    SMLM_IMAGE_SECTION_KIND_NEEDS_QUOTAS_AND_PROCESS_CLASSES, quotas,
	    (uint32_t)at);
	if (schemas != NULL)
		replace_section(&s, SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS,
		    (const uint8_t *)schemas, (uint32_t)(schema_words * 4));
	if (s.total > SMLM_SAMPLE_MAX)
		return (0);
	return (smlm_sample_encode(&s, out));
}

size_t
smlm_sample_messaging_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const uint32_t *schemas, size_t schema_words,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	return (sample_app(code, code_bytes, table, table_bytes, classes, count,
	    schemas, schema_words, NULL, 0, NULL, 0, NULL, out));
}

size_t
smlm_sample_devices_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	return (sample_app(code, code_bytes, table, table_bytes, classes, count,
	    NULL, 0, needs, 0, NULL, 0, NULL, out));
}

size_t
smlm_sample_settings_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs, uint32_t settings,
    uint32_t restart_limit, uint8_t out[SMLM_SAMPLE_MAX])
{
	return (sample_app(code, code_bytes, table, table_bytes, classes, count,
	    NULL, 0, needs, restart_limit, NULL, 0, &settings, out));
}

size_t
smlm_sample_restarting_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs, uint32_t limit,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	return (sample_app(code, code_bytes, table, table_bytes, classes, count,
	    NULL, 0, needs, limit, NULL, 0, NULL, out));
}

size_t
smlm_sample_messaging_devices_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const uint32_t *schemas, size_t schema_words,
    const smlm_sample_need_t *needs, uint32_t restart_limit,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	return (sample_app(code, code_bytes, table, table_bytes, classes, count,
	    schemas, schema_words, needs, restart_limit, NULL, 0, NULL, out));
}

size_t
smlm_sample_calling_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const smlm_sample_need_t *needs, const uint8_t *shapes,
    size_t shapes_bytes, uint8_t out[SMLM_SAMPLE_MAX])
{
	return (sample_app(code, code_bytes, table, table_bytes, classes, count,
	    NULL, 0, needs, 0, shapes, shapes_bytes, NULL, out));
}

size_t
smlm_sample_lending_app(const uint8_t *code, size_t code_bytes,
    const uint8_t *table, size_t table_bytes, const smlm_class_t *classes,
    size_t count, const uint32_t *schemas, size_t schema_words,
    const smlm_sample_need_t *needs, uint32_t restart_limit,
    const uint8_t *shapes, size_t shapes_bytes,
    uint8_t out[SMLM_SAMPLE_MAX])
{
	return (sample_app(code, code_bytes, table, table_bytes, classes, count,
	    schemas, schema_words, needs, restart_limit, shapes, shapes_bytes,
	    NULL, out));
}
