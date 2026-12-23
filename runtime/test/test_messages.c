/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The processes of one app as they reach each other: images assembled by hand,
 * loaded and run by the engine's own entries, and what each process's frame
 * holds once it has ended.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "interp.h"
#include "peers.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"

#define	IMAGE_MAX	4096
#define	GRANT		1000000
#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))

/* A code unit of an instruction, and a word of the function table. */
#define	OP(name, a, b)	(uint16_t)(SMLM_ISA_OPCODE_##name << 8 |	\
    (a) << 4 | (b))
#define	FUNCTION(entry, slots)	((uint32_t)(entry) | ((uint32_t)(slots) - 1) << 24)

/* The sections of an image under test, in the host's byte order. */
typedef struct {
	const uint16_t		*code;
	uint32_t		 units;
	const uint32_t		*functions;
	uint32_t		 function_count;
	const uint32_t		*schemas;
	uint32_t		 schema_words;
	const smlm_class_t	*classes;
	uint32_t		 class_count;
} program_t;

typedef struct {
	smlm_engine_t	*e;
	uint8_t		*normal;
	uint8_t		*image;
	size_t		 image_bytes;
} host_t;

/* ------------------------------------------------------------- images */

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (0);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/* The image of p, whose apps' message limit is limit. */
static size_t
image_of(const program_t *p, uint32_t limit, uint8_t out[IMAGE_MAX])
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
		    c->start | c->slots << 16, c->memory, c->mailbox,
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
		}
		record->offset = at;
		at = (at + record->bytes + 3) / 4 * 4;
	}
	s.total = at;
	s.size = at;
	return (smlm_sample_encode_into(&s, out, IMAGE_MAX));
}

/* An engine that holds one app of p, loaded and started. */
static void
host_open(smlm_unit_t *unit, host_t *h, const program_t *p, uint32_t limit,
    uint32_t options)
{
	const smlm_config_t cfg = { .apps = 1, .normal_bytes = 1 << 17,
	    .options = options };
	const smlm_port_t port = { .ctx = h, .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_image_t image;

	*h = (host_t){ .image = smlm_unit_alloc(IMAGE_MAX) };
	h->image_bytes = image_of(p, limit, h->image);
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	h->normal = smlm_unit_alloc(arena.bytes);
	arena.base = h->normal;
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
	image = (smlm_image_t){ .bytes = h->image, .size = h->image_bytes };
	SMLM_CHECK_EQ(unit, smlm_load(h->e, &image, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h->e), SMLM_OK);
}

static void
host_close(host_t *h)
{
	free(h->normal);
	free(h->image);
}

/* Whether process p has returned with the words of want in its frame. */
static bool
returned(const host_t *h, uint32_t p, const uint32_t *want, uint32_t words)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(h->e, 0, p, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_RETURNED &&
	    memcmp(stack, want, words * sizeof(want[0])) == 0);
}

/* ---------------------------------------------------------- addresses */

/* One descriptor, of a u32: its table, words of slots, and its figures. */
static const uint32_t word_schema[] = { 1, 4, 1, 4 | 4 << 16,
    SMLM_IMAGE_RUN_KIND_LEAF | SMLM_IMAGE_TABLE_LEAF_U32 << 16 };

/*
 * The address of a process of each class, and each service: a class of two
 * processes and one whose processes a spawn starts have none, the slots of the
 * started classes come first, and a number past the last service, the largest
 * word included, finds nothing.  The processes run in the order of their slots,
 * each to its end, so the last finds that the service before it has ended, in
 * the registers that its number came from.
 */
static void
test_addresses(smlm_unit_t *unit)
{
	static const uint16_t code[] = {
		OP(SELF, 0, 0),
		OP(LI, 11, 0), 0, OP(WHEREIS, 2, 11),
		OP(LI, 11, 0), 1, OP(WHEREIS, 5, 11),
		OP(LI, 11, 0), 2, OP(WHEREIS, 8, 11),
		OP(LI, 11, 0), 0xFFFF, OP(WHEREIS, 11, 11),
		OP(LI, 14, 0), 0, OP(WHEREIS, 14, 14),
		OP(RET, 0, 1),
	};
	static const uint32_t functions[] = { FUNCTION(0, 17) };
	static const smlm_class_t classes[] = {
		{ .stack_bytes = 80, .heap_space_bytes = 64, SMLM_STARTS(2) },
		{ .stack_bytes = 80, .heap_space_bytes = 64, SMLM_STARTS(1) },
		{ .stack_bytes = 80, .heap_space_bytes = 64, .slots = 1,
		    .memory = SMLM_IMAGE_PROCESS_MEMORY_NORMAL },
		{ .stack_bytes = 80, .heap_space_bytes = 64, SMLM_STARTS(1),
		    .mailbox = 1, .mailbox_bytes = 64 },
	};
	const program_t p = { code, COUNT(code), functions, 1, word_schema,
	    COUNT(word_schema), classes, 4 };
	host_t h;

	host_open(unit, &h, &p, 64, 0);
	SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).reason,
	    SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(h.e, 0), 4);
	for (uint32_t i = 0; i < 4; i++) {
		const uint32_t first_lives = i < 3;
		const uint32_t want[17] = { i, 0,
		    first_lives, first_lives ? 2 : 0, 0, 1, 3, 0,
		    [14] = first_lives, first_lives ? 2 : 0 };

		SMLM_CHECK(unit, returned(&h, i, want, 17));
	}
	host_close(&h);
}

/*
 * The end of a process, seen from its slot: its address names nothing, and
 * still nothing once the slot has another process, whose own address does; no
 * service finds the slot empty; and its ring holds nothing.
 */
static void
test_end_of_a_slot(smlm_unit_t *unit)
{
	smlm_process_storage_t first, second;
	uint32_t ring[8], services[] = { 1 };
	smlm_inbox_t inbox;
	smlm_process_slot_t slots[2] = {
		[1] = { .process = (void *)&first, .inbox = &inbox },
	};
	const smlm_peers_t peers = { .slots = slots, .services = services,
	    .slot_count = 2, .service_count = 1 };
	smlm_mailbox_place_t place;
	smlm_mailbox_head_t head;

	smlm_mailbox_init(&inbox.mailbox, ring, COUNT(ring), 0);
	SMLM_CHECK(unit, smlm_mailbox_offer(&inbox.mailbox, 4, &place));
	memset(place.first, 0, 4);
	smlm_mailbox_publish(&inbox.mailbox, &place, 0, 0);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 0) == &slots[1]);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 1) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 0, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 2, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_of_service(&peers, 0) == &slots[1]);
	SMLM_CHECK(unit, smlm_peer_of_service(&peers, 1) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(NULL, 0, 0) == NULL &&
	    smlm_peer_of_service(NULL, 0) == NULL);

	smlm_process_slot_end(&slots[1],
	    (smlm_call_t){ .result = SMLM_ISA_RESULT_RETURNED });
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 1) == NULL);
	SMLM_CHECK(unit, smlm_peer_of_service(&peers, 0) == NULL);
	SMLM_CHECK(unit, smlm_mailbox_head(&inbox.mailbox, &head) ==
	    SMLM_MAILBOX_EMPTY);
	SMLM_CHECK_EQ(unit, slots[1].end.result, SMLM_ISA_RESULT_RETURNED);

	slots[1].process = (void *)&second;
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 0) == NULL);
	SMLM_CHECK(unit, smlm_peer_at(&peers, 1, 1) == &slots[1]);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_addresses),
	SMLM_UNIT_CASE(test_end_of_a_slot),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
