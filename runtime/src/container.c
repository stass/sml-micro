/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The container reader (container.h).  The only source that names a field
 * of the header or of a directory record: a build check
 * (runtime/test/chokepoint_check.rb) refuses any other runtime or tool
 * source that does.
 *
 * Two passes over what the image gives: the header's fields, then the
 * directory's records, each checked against the record before it, with the
 * padding before each section; then one CRC pass over the whole image.
 * Each field is decoded once into a local; the reader relies on the bytes
 * not changing during the call, since the host leaves an image's bytes
 * unchanged until the engine ends (smlm_image_t), and does not guard
 * against a writer racing it.  Nothing is written to *out until every rule
 * has passed.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "container.h"
#include "smlm_image.h"

/* The IEEE CRC-32 polynomial, reflected. */
#define	CRC32_REFLECTED	0xEDB88320u

/* The kinds an image must have a record of: every kind but debug. */
#define	REQUIRED_KINDS	(SMLM_IMAGE_SECTION_KIND_COUNT - 1)

static_assert(SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA ==
    SMLM_IMAGE_SECTION_KIND_COUNT, "debug metadata is the last kind");
static_assert(SMLM_IMAGE_SECTION_KIND_COUNT < 32,
    "a kind's bit fits a uint32_t");

/* A little-endian u16 or u32 at p; the caller has checked the bounds. */
static uint32_t
le16(const uint8_t *p)
{
	return ((uint32_t)p[0] | (uint32_t)p[1] << 8);
}

static uint32_t
le32(const uint8_t *p)
{
	return ((uint32_t)p[0] | (uint32_t)p[1] << 8 |
	    (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24);
}

/* Folds count bytes at p into the running CRC crc, bit by bit. */
static uint32_t
crc32_update(uint32_t crc, const uint8_t *p, size_t count)
{
	for (size_t i = 0; i < count; i++) {
		crc ^= p[i];
		for (int bit = 0; bit < 8; bit++)
			crc = (crc >> 1) ^ (CRC32_REFLECTED & (0u - (crc & 1u)));
	}
	return (crc);
}

/* The CRC-32 of the image with the header's CRC field read as zero. */
static uint32_t
image_crc(const uint8_t *image, size_t size)
{
	static const uint8_t zero[SMLM_IMAGE_HEADER_CRC32_SIZE];
	const size_t at = SMLM_IMAGE_HEADER_CRC32_OFFSET;
	const size_t after = at + SMLM_IMAGE_HEADER_CRC32_SIZE;
	uint32_t crc = 0xFFFFFFFFu;

	crc = crc32_update(crc, image, at);
	crc = crc32_update(crc, zero, sizeof(zero));
	crc = crc32_update(crc, image + after, size - after);
	return (crc ^ 0xFFFFFFFFu);
}

/* True when the count bytes at p are all zero. */
static bool
all_zero(const uint8_t *p, size_t count)
{
	uint8_t any = 0;

	for (size_t i = 0; i < count; i++)
		any |= p[i];
	return (any == 0);
}

/* What the header says, each field loaded once. */
typedef struct header {
	uint32_t	magic;
	uint32_t	major;
	uint32_t	minor;
	uint32_t	header_bytes;
	uint32_t	total;
	uint32_t	features;
	uint32_t	directory;
	uint32_t	sections;
	uint32_t	cost_profile;
	uint32_t	import_abi;
	uint32_t	crc;
} header_t;

static header_t
read_header(const uint8_t *h)
{
	return ((header_t){
		.magic = le32(h + SMLM_IMAGE_HEADER_MAGIC_OFFSET),
		.major = h[SMLM_IMAGE_HEADER_MAJOR_OFFSET],
		.minor = h[SMLM_IMAGE_HEADER_MINOR_OFFSET],
		.header_bytes = le16(h + SMLM_IMAGE_HEADER_HEADER_BYTES_OFFSET),
		.total = le32(h + SMLM_IMAGE_HEADER_TOTAL_BYTES_OFFSET),
		.features =
		    le32(h + SMLM_IMAGE_HEADER_REQUIRED_FEATURES_OFFSET),
		.directory =
		    le32(h + SMLM_IMAGE_HEADER_DIRECTORY_OFFSET_OFFSET),
		.sections = le16(h + SMLM_IMAGE_HEADER_SECTION_COUNT_OFFSET),
		.cost_profile = le16(h + SMLM_IMAGE_HEADER_COST_PROFILE_OFFSET),
		.import_abi = le16(h + SMLM_IMAGE_HEADER_IMPORT_ABI_OFFSET),
		.crc = le32(h + SMLM_IMAGE_HEADER_CRC32_OFFSET),
	});
}

/* The field sizes the loads above assume, checked against spec/image. */
static_assert(SMLM_IMAGE_HEADER_MAGIC_SIZE == 4, "magic is a u32");
static_assert(SMLM_IMAGE_HEADER_MAJOR_SIZE == 1, "major is a u8");
static_assert(SMLM_IMAGE_HEADER_MINOR_SIZE == 1, "minor is a u8");
static_assert(SMLM_IMAGE_HEADER_HEADER_BYTES_SIZE == 2, "a u16");
static_assert(SMLM_IMAGE_HEADER_TOTAL_BYTES_SIZE == 4, "a u32");
static_assert(SMLM_IMAGE_HEADER_REQUIRED_FEATURES_SIZE == 4, "a u32");
static_assert(SMLM_IMAGE_HEADER_DIRECTORY_OFFSET_SIZE == 4, "a u32");
static_assert(SMLM_IMAGE_HEADER_SECTION_COUNT_SIZE == 2, "a u16");
static_assert(SMLM_IMAGE_HEADER_COST_PROFILE_SIZE == 2, "a u16");
static_assert(SMLM_IMAGE_HEADER_PROCESS_CLASS_COUNT_SIZE == 2, "a u16");
static_assert(SMLM_IMAGE_HEADER_IMPORT_ABI_SIZE == 2, "a u16");
static_assert(SMLM_IMAGE_HEADER_CRC32_SIZE == 4, "a u32");
static_assert(SMLM_IMAGE_DIRECTORY_RECORD_KIND_SIZE == 2, "a u16");
static_assert(SMLM_IMAGE_DIRECTORY_RECORD_FLAGS_SIZE == 2, "a u16");
static_assert(SMLM_IMAGE_DIRECTORY_RECORD_OFFSET_SIZE == 4, "a u32");
static_assert(SMLM_IMAGE_DIRECTORY_RECORD_BYTES_SIZE == 4, "a u32");

/* The rules on the header's own values and sizes, in their order. */
static smlm_container_rule_t
check_header(const header_t *h, size_t size)
{
	if (h->magic != SMLM_IMAGE_MAGIC)
		return (SMLM_CONTAINER_MAGIC_NOT_SMLM);
	if (h->major != SMLM_IMAGE_MAJOR_VERSION ||
	    h->minor != SMLM_IMAGE_MINOR_VERSION)
		return (SMLM_CONTAINER_VERSION_UNSUPPORTED);
	if ((h->features & ~(uint32_t)SMLM_IMAGE_SETTINGS_FEATURE) != 0)
		return (SMLM_CONTAINER_UNKNOWN_FEATURE);
	if (h->header_bytes != SMLM_IMAGE_HEADER_SIZE)
		return (SMLM_CONTAINER_HEADER_BYTES_NOT_HEADER_SIZE);
	if (h->total != size)
		return (SMLM_CONTAINER_TOTAL_NOT_IMAGE_SIZE);
	if (h->total % SMLM_IMAGE_ALIGNMENT != 0)
		return (SMLM_CONTAINER_TOTAL_UNALIGNED);
	if (h->directory != SMLM_IMAGE_HEADER_SIZE)
		return (SMLM_CONTAINER_DIRECTORY_NOT_AFTER_HEADER);
	if (h->sections > SMLM_IMAGE_MAX_SECTIONS)
		return (SMLM_CONTAINER_TOO_MANY_SECTIONS);
	/* size >= the header's size == directory, so this cannot wrap. */
	if ((size_t)h->sections * SMLM_IMAGE_DIRECTORY_RECORD_SIZE >
	    size - h->directory)
		return (SMLM_CONTAINER_DIRECTORY_PAST_END);
	return (SMLM_CONTAINER_ACCEPTED);
}

/*
 * The rules on the directory, record by record and then whole, filling
 * sections and *kinds (a bit for each kind seen) as it goes.  The header
 * has passed, so the directory lies inside the image's size bytes.
 */
static smlm_container_rule_t
check_directory(const uint8_t *image, size_t size, const header_t *h,
    smlm_container_section_t sections[], uint32_t *kinds)
{
	const size_t dir_end = h->directory +
	    (size_t)h->sections * SMLM_IMAGE_DIRECTORY_RECORD_SIZE;
	size_t prev_offset = 0, prev_end = dir_end;
	/* Whether every gap so far is zero, reported after trailing data. */
	bool padding_zero = true;

	*kinds = 0;
	for (uint32_t i = 0; i < h->sections; i++) {
		const uint8_t *r = image + h->directory +
		    (size_t)i * SMLM_IMAGE_DIRECTORY_RECORD_SIZE;
		const uint32_t kind =
		    le16(r + SMLM_IMAGE_DIRECTORY_RECORD_KIND_OFFSET);
		const uint32_t flags =
		    le16(r + SMLM_IMAGE_DIRECTORY_RECORD_FLAGS_OFFSET);
		const size_t offset =
		    le32(r + SMLM_IMAGE_DIRECTORY_RECORD_OFFSET_OFFSET);
		const size_t bytes =
		    le32(r + SMLM_IMAGE_DIRECTORY_RECORD_BYTES_OFFSET);

		if (kind < 1 || kind > SMLM_IMAGE_SECTION_KIND_COUNT)
			return (SMLM_CONTAINER_UNKNOWN_KIND);
		if (flags != 0)
			return (SMLM_CONTAINER_NONZERO_FLAGS);
		if (offset % SMLM_IMAGE_ALIGNMENT != 0)
			return (SMLM_CONTAINER_MISALIGNED_SECTION);
		if (offset < dir_end)
			return (SMLM_CONTAINER_SECTION_IN_HEADER_OR_DIRECTORY);
		if (offset < prev_offset)
			return (SMLM_CONTAINER_SECTIONS_NOT_ASCENDING);
		if (offset < prev_end)
			return (SMLM_CONTAINER_SECTIONS_OVERLAP);
		if (offset > size || bytes > size - offset)
			return (SMLM_CONTAINER_SECTION_PAST_END);
		if (*kinds & (1u << kind))
			return (SMLM_CONTAINER_DUPLICATE_KIND);
		*kinds |= 1u << kind;
		padding_zero &= all_zero(image + prev_end, offset - prev_end);
		sections[kind - 1] = (smlm_container_section_t){
			.bytes = image + offset, .size = bytes };
		prev_offset = offset;
		prev_end = offset + bytes;
	}
	for (uint32_t kind = 1; kind <= REQUIRED_KINDS; kind++)
		if (!(*kinds & (1u << kind)))
			return (SMLM_CONTAINER_MISSING_REQUIRED_KIND);
	/*
	 * prev_end <= size and size is a multiple of the alignment, so the
	 * total is the end rounded up exactly when less than an alignment
	 * is left.
	 */
	if (size - prev_end >= SMLM_IMAGE_ALIGNMENT)
		return (SMLM_CONTAINER_TRAILING_DATA);
	if (!padding_zero || !all_zero(image + prev_end, size - prev_end))
		return (SMLM_CONTAINER_PADDING_NOT_ZERO);
	return (SMLM_CONTAINER_ACCEPTED);
}

smlm_container_rule_t
smlm_container_read(const uint8_t *image, size_t size, smlm_container_t *out)
{
	smlm_container_section_t sections[SMLM_IMAGE_SECTION_KIND_COUNT];
	smlm_container_rule_t rule;
	uint32_t kinds;
	header_t h;

	if (size < SMLM_IMAGE_HEADER_SIZE)
		return (SMLM_CONTAINER_HEADER_TRUNCATED);
	h = read_header(image);
	if ((rule = check_header(&h, size)) != SMLM_CONTAINER_ACCEPTED)
		return (rule);
	if ((rule = check_directory(image, size, &h, sections, &kinds)) !=
	    SMLM_CONTAINER_ACCEPTED)
		return (rule);
	if (image_crc(image, size) != h.crc)
		return (SMLM_CONTAINER_CRC_MISMATCH);
	if (h.cost_profile != SMLM_IMAGE_COST_PROFILE)
		return (SMLM_CONTAINER_COST_PROFILE_UNSUPPORTED);
	if (h.import_abi != SMLM_IMAGE_IMPORT_ABI)
		return (SMLM_CONTAINER_IMPORT_ABI_UNSUPPORTED);

	/* An absent debug section is empty, at the image's end. */
	if (!(kinds & (1u << SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA)))
		sections[SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA - 1] =
		    (smlm_container_section_t){ .bytes = image + size,
		    .size = 0 };
	for (size_t k = 0; k < SMLM_IMAGE_SECTION_KIND_COUNT; k++)
		out->sections[k] = sections[k];
	out->debug = (kinds &
	    (1u << SMLM_IMAGE_SECTION_KIND_DEBUG_METADATA)) != 0;
	out->settings = (h.features & SMLM_IMAGE_SETTINGS_FEATURE) != 0;
	out->process_classes = le16(image +
	    SMLM_IMAGE_HEADER_PROCESS_CLASS_COUNT_OFFSET);
	return (SMLM_CONTAINER_ACCEPTED);
}
