/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "exchange_samples.h"

#include <stdlib.h>
#include <string.h>

#include "container_samples.h"
#include "smlm_image.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
#define	OP		SMLM_EXCHANGE_OP
#define	WORD		SMLM_EXCHANGE_WORD
#define	BYTES		SMLM_EXCHANGE_BYTES
#define	BYTES_WORDS	SMLM_EXCHANGE_BYTES_WORDS

size_t
smlm_exchange_image(const smlm_exchange_t *p, uint32_t limit, uint8_t *out,
    size_t room)
{
	uint32_t quotas[1 + 4 * 8] = { limit };
	smlm_sample_t s = smlm_sample_image((const uint8_t *)p->code,
	    p->units * 2, (const uint8_t *)p->functions,
	    p->function_count * 4, NULL, 0, NULL, 0);
	uint32_t at;

	if (p->class_count > 4)
		abort();
	for (uint32_t i = 0; i < p->class_count; i++) {
		const smlm_class_t *c = &p->classes[i];
		const uint32_t words[8] = { c->entry, c->stack_bytes,
		    c->heap_space_bytes, c->scratch_bytes,
		    c->start | c->slots << 16,
		    c->memory | c->registrations << 16, c->mailbox,
		    c->mailbox_bytes };

		memcpy(&quotas[1 + 8 * i], words, sizeof(words));
	}
	s.process_classes = (uint16_t)p->class_count;
	at = s.records[0].offset;
	for (uint32_t r = 0; r < s.section_count; r++) {
		smlm_sample_record_t *record = &s.records[r];

		if (record->kind ==
		    SMLM_IMAGE_SECTION_KIND_IMPORTS_QUOTAS_AND_PROCESS_CLASSES) {
			record->contents = (const uint8_t *)quotas;
			record->bytes = (1 + 8 * p->class_count) * 4;
		} else if (record->kind ==
		    SMLM_IMAGE_SECTION_KIND_MESSAGE_SCHEMAS) {
			record->contents = (const uint8_t *)p->schemas;
			record->bytes = p->schema_words * 4;
		} else if (record->kind == SMLM_IMAGE_SECTION_KIND_ROOT_MAPS) {
			record->contents = (const uint8_t *)p->maps;
			record->bytes = p->map_count * 8;
		}
		record->offset = at;
		at = (at + record->bytes + 3) / 4 * 4;
	}
	s.total = at;
	s.size = at;
	return (smlm_sample_encode_into(&s, out, room));
}

const uint32_t smlm_exchange_schemas[SMLM_EXCHANGE_SCHEMA_WORDS] = { 2,
    7, 1, 4 | 4 << 16,
    8, 3 | 1 << 8 | BYTES_WORDS << 16, 4 | 508 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_U32 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_BYTES << 16 };

static const uint16_t word_code[] = {
	OP(LI, 0, 0), 7, OP(LI, 1, 0), 0, OP(SENDS, 1, 0), WORD,
	OP(SELF, 2, 0), OP(SEND, 2, 0), WORD,
	OP(RECV, 4, 0), WORD, OP(RECV, 8, 0), WORD, OP(RET, 0, 1),
};

static const uint16_t bytes_code[] = {
	/* A string of the byte 9 in slots 0 to 2. */
	OP(LI, 6, 0), 9, OP(LI, 0, 0), 8, OP(BUILD, 0, 0), OP(PUT, 6, 7),
	OP(SEAL, 0, 0),
	OP(LI, 3, 0), 0, OP(SENDS, 3, 0), BYTES,
	OP(SELF, 4, 0), OP(SEND, 4, 0), BYTES,
	/* The first into the heap, the second into a region. */
	OP(RESERVE, 0, 0), BYTES_WORDS, OP(RECV, 7, 0), BYTES,
	OP(LI, 13, 0), 128, OP(ENTER, 13, 0), OP(RECVR, 7, 0), BYTES,
	OP(LDW, 13, 7), 7, OP(LEAVE, 0, 0), OP(RET, 0, 1),
};

/* Takes a word it sent, before a deadline, and then waits until another. */
static const uint16_t deadline_code[] = {
	OP(LI, 0, 0), 7, OP(LI, 1, 0), 0, OP(SENDS, 1, 0), WORD,
	OP(LI, 2, 0), 100, OP(LI, 3, 0), 0, OP(DUE, 2, 2), OP(LI, 4, 0), 0,
	OP(RECVBY, 2, 0), WORD,
	OP(LI, 7, 0), 50, OP(LI, 8, 0), 0, OP(DUE, 7, 7), OP(LI, 9, 0), 0,
	OP(RECVBY, 7, 0), WORD, OP(RET, 0, 1),
};

static const uint32_t word_functions[] = { SMLM_EXCHANGE_FUNCTION(0, 12) };
static const uint32_t deadline_functions[] = { SMLM_EXCHANGE_FUNCTION(0, 12) };
static const uint32_t bytes_functions[] = { SMLM_EXCHANGE_FUNCTION(0, 14) };

/* One process with a mailbox of the descriptor, in a ring of ring bytes. */
#define	SELF_CLASS(descriptor, ring) {					\
	.entry = 0, .stack_bytes = 64, .heap_space_bytes = 512,		\
	.scratch_bytes = 128, SMLM_STARTS(1),				\
	.mailbox = (descriptor) + 1, .mailbox_bytes = (ring) }

static const smlm_class_t word_class = SELF_CLASS(WORD, 32);
static const smlm_class_t deadline_class = SELF_CLASS(WORD, 32);
static const smlm_class_t bytes_class = SELF_CLASS(BYTES, 96);

#define	SELF_PROGRAM(kind) {						\
	.code = kind##_code, .units = COUNT(kind##_code),		\
	.functions = kind##_functions, .function_count = 1,		\
	.schemas = smlm_exchange_schemas,				\
	.schema_words = SMLM_EXCHANGE_SCHEMA_WORDS,			\
	.classes = &kind##_class, .class_count = 1 }

const smlm_named_exchange_t smlm_exchanges[SMLM_EXCHANGES] = {
	{ .name = "exchange_word", .program = SELF_PROGRAM(word),
	    .last = 8, .value = 7 },
	{ .name = "exchange_bytes", .program = SELF_PROGRAM(bytes),
	    .last = 13, .value = 9 },
	{ .name = "exchange_deadline", .program = SELF_PROGRAM(deadline),
	    .last = 3, .value = 7 },
};
