/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Images of apps whose processes send and receive messages, written by hand,
 * and the programs that seed the container's fuzz target with the messaging
 * rows.
 */

#ifndef SMLM_EXCHANGE_SAMPLES_H
#define SMLM_EXCHANGE_SAMPLES_H

#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "assembly.h"
#include "smlm_isa.h"

/* A word of the function table. */
#define	SMLM_EXCHANGE_FUNCTION(entry, slots)				\
	((uint32_t)(entry) | ((uint32_t)(slots) - 1) << 24)

/*
 * The sections of an image under test: the bytes of its code, and the rest in
 * the host's byte order.
 */
typedef struct smlm_exchange smlm_exchange_t;

struct smlm_exchange {
	const uint8_t		*code;
	uint32_t		 code_bytes;
	const uint32_t		*functions;
	uint32_t		 function_count;
	const uint32_t		*schemas;
	uint32_t		 schema_words;
	const smlm_class_t	*classes;
	uint32_t		 class_count;
	const uint32_t		*maps;
	uint32_t		 map_count;
};

/*
 * Writes to out, of room bytes, the image of p, whose app has the message
 * limit limit, and returns its size; 0 when it does not fit.
 * Aborts on more than four classes.
 */
size_t	smlm_exchange_image(const smlm_exchange_t *p, uint32_t limit,
    uint8_t *out, size_t room);

/*
 * smlm_exchange_image() of an app whose classes restart as the restart_count
 * entries at restarts say, at most four, in the order of the classes.
 */
size_t	smlm_restarting_exchange_image(const smlm_exchange_t *p,
    const smlm_restart_t *restarts, uint32_t restart_count, uint32_t limit,
    uint8_t *out, size_t room);

/* smlm_exchange_image() with a shape section of shape_words words at shapes. */
size_t	smlm_shaped_exchange_image(const smlm_exchange_t *p,
    const uint32_t *shapes, uint32_t shape_words, uint32_t limit,
    uint8_t *out, size_t room);

/* The descriptors of smlm_exchange_schemas, under the message limit. */
#define	SMLM_EXCHANGE_WORD		0	/* a u32 */
#define	SMLM_EXCHANGE_BYTES		1	/* a byte string */
#define	SMLM_EXCHANGE_BYTES_WORDS	18	/* the most words of objects of one */
#define	SMLM_EXCHANGE_LIMIT		64
#define	SMLM_EXCHANGE_SCHEMA_WORDS	9

extern const uint32_t smlm_exchange_schemas[SMLM_EXCHANGE_SCHEMA_WORDS];

/*
 * A program of one process that sends to itself and receives what it sent, and
 * the slot last, which holds value when it returns: what a message carried.
 */
typedef struct smlm_named_exchange smlm_named_exchange_t;

struct smlm_named_exchange {
	const char	*name;
	smlm_exchange_t	 program;
	uint32_t	 last;
	uint32_t	 value;
};

#define	SMLM_EXCHANGES	3

/* The exchanges, and the code that their programs point into. */
typedef struct smlm_exchanges smlm_exchanges_t;

struct smlm_exchanges {
	smlm_asm_t		code[SMLM_EXCHANGES];
	smlm_named_exchange_t	named[SMLM_EXCHANGES];
};

/*
 * Writes to out, which stays where it is while its programs are used: SENDS,
 * SEND and RECV of a word; and of a byte string, with RECVR too; and DUE and
 * RECVBY, which takes a word, and then times out once the clock has come to the
 * wake time.
 */
void	smlm_exchanges_write(smlm_exchanges_t *out);

#endif
