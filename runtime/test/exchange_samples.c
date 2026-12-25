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
#define	WORD		SMLM_EXCHANGE_WORD
#define	BYTES		SMLM_EXCHANGE_BYTES
#define	BYTES_WORDS	SMLM_EXCHANGE_BYTES_WORDS

/* The one writer: p with its shapes and its restarts, or none of either. */
static size_t
write_image(const smlm_exchange_t *p, const uint32_t *shapes,
    uint32_t shape_words, const smlm_restart_t *restarts, uint32_t restart_count,
    uint32_t limit, uint8_t *out, size_t room)
{
	uint32_t quotas[1 + 4 * 8 + 4 * 3] = { limit | restart_count << 16 };
	smlm_sample_t s = smlm_sample_image(p->code, p->code_bytes,
	    (const uint8_t *)p->functions, p->function_count * 4,
	    (const uint8_t *)shapes, shape_words * 4, NULL, 0);
	uint32_t at;

	if (p->class_count > 4 || restart_count > 4)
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
	for (uint32_t i = 0; i < restart_count; i++) {
		const smlm_restart_t *r = &restarts[i];
		const uint32_t words[3] = { r->class_index | r->on_fault << 16 |
		    r->on_exit << 24, r->limit, r->window_ms };

		memcpy(&quotas[1 + 8 * p->class_count + 3 * i], words,
		    sizeof(words));
	}
	s.process_classes = (uint16_t)p->class_count;
	at = s.records[0].offset;
	for (uint32_t r = 0; r < s.section_count; r++) {
		smlm_sample_record_t *record = &s.records[r];

		if (record->kind ==
		    SMLM_IMAGE_SECTION_KIND_NEEDS_QUOTAS_AND_PROCESS_CLASSES) {
			record->contents = (const uint8_t *)quotas;
			record->bytes = (1 + 8 * p->class_count +
			    3 * restart_count) * 4;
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

size_t
smlm_exchange_image(const smlm_exchange_t *p, uint32_t limit, uint8_t *out,
    size_t room)
{
	return (write_image(p, NULL, 0, NULL, 0, limit, out, room));
}

size_t
smlm_shaped_exchange_image(const smlm_exchange_t *p, const uint32_t *shapes,
    uint32_t shape_words, uint32_t limit, uint8_t *out, size_t room)
{
	return (write_image(p, shapes, shape_words, NULL, 0, limit, out, room));
}

size_t
smlm_restarting_exchange_image(const smlm_exchange_t *p,
    const smlm_restart_t *restarts, uint32_t restart_count, uint32_t limit,
    uint8_t *out, size_t room)
{
	return (write_image(p, NULL, 0, restarts, restart_count, limit, out,
	    room));
}

const uint32_t smlm_exchange_schemas[SMLM_EXCHANGE_SCHEMA_WORDS] = { 2,
    7, 1, 4 | 4 << 16,
    8, 3 | 1 << 8 | BYTES_WORDS << 16, 4 | 508 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_U32 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_BYTES << 16 };

static void
write_word(smlm_asm_t *p)
{
	smlm_op_li(p, 0, 7);
	smlm_op_li(p, 1, 0);
	smlm_op_sends(p, 1, 0, WORD);
	smlm_op_self(p, 2);
	smlm_op_send(p, 2, 0, WORD);
	smlm_op_recv(p, 4, WORD);
	smlm_op_recv(p, 8, WORD);
	smlm_op_ret(p, 0, 1);
}

static void
write_bytes(smlm_asm_t *p)
{
	/* A string of the byte 9 in slots 0 to 2. */
	smlm_op_li(p, 6, 9);
	smlm_op_li(p, 0, 8);
	smlm_op_build(p, 0, 0);
	smlm_op_put(p, 6, 7);
	smlm_op_seal(p, 0);
	smlm_op_li(p, 3, 0);
	smlm_op_sends(p, 3, 0, BYTES);
	smlm_op_self(p, 4);
	smlm_op_send(p, 4, 0, BYTES);
	/* The first into the heap, the second into a region. */
	smlm_op_reserve(p, BYTES_WORDS);
	smlm_op_recv(p, 7, BYTES);
	smlm_op_li(p, 13, 128);
	smlm_op_enter(p, 13);
	smlm_op_recvr(p, 7, BYTES);
	smlm_op_ldw(p, 13, 7, 8, 0);
	smlm_op_leave(p);
	smlm_op_ret(p, 0, 1);
}

/* Takes a word it sent, before a deadline, and then waits until another. */
static void
write_deadline(smlm_asm_t *p)
{
	smlm_op_li(p, 0, 7);
	smlm_op_li(p, 1, 0);
	smlm_op_sends(p, 1, 0, WORD);
	smlm_op_li(p, 2, 100);
	smlm_op_li(p, 3, 0);
	smlm_op_due(p, 2, 2);
	smlm_op_li(p, 4, 0);
	smlm_op_recvby(p, 2, WORD);
	smlm_op_li(p, 7, 50);
	smlm_op_li(p, 8, 0);
	smlm_op_due(p, 7, 7);
	smlm_op_li(p, 9, 0);
	smlm_op_recvby(p, 7, WORD);
	smlm_op_ret(p, 0, 1);
}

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
	.code = (kind)->bytes,						\
	.code_bytes = smlm_asm_finish(kind),				\
	.functions = kind##_functions, .function_count = 1,		\
	.schemas = smlm_exchange_schemas,				\
	.schema_words = SMLM_EXCHANGE_SCHEMA_WORDS,			\
	.classes = &kind##_class, .class_count = 1 }

void
smlm_exchanges_write(smlm_exchanges_t *out)
{
	smlm_asm_t *word = &out->code[0], *bytes = &out->code[1];
	smlm_asm_t *deadline = &out->code[2];

	*out = (smlm_exchanges_t){ 0 };
	write_word(word);
	write_bytes(bytes);
	write_deadline(deadline);
	out->named[0] = (smlm_named_exchange_t){ .name = "exchange_word",
	    .program = SELF_PROGRAM(word), .last = 8, .value = 7 };
	out->named[1] = (smlm_named_exchange_t){ .name = "exchange_bytes",
	    .program = SELF_PROGRAM(bytes), .last = 13, .value = 9 };
	out->named[2] = (smlm_named_exchange_t){ .name = "exchange_deadline",
	    .program = SELF_PROGRAM(deadline), .last = 3,
	    .value = 7 };
}
