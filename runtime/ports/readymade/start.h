/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the ready-made firmware decides at its start, for any board: what the app
 * slot holds, how large an engine the board has room for, and what became of the
 * program.  Every byte of the slot is untrusted input.  Freestanding, with no
 * static state.
 */

#ifndef SMLM_READYMADE_START_H
#define SMLM_READYMADE_START_H

#include <stddef.h>
#include <stdint.h>

#include "slot_header.h"
#include "smlmicro.h"

/*
 * The slot as the firmware found it.  Of a present one, digest is what its header
 * states; and the image is the whole program where its bytes have that digest,
 * and has null bytes where they do not.  Nothing else of the firmware reads the
 * header, and only the loader reads the image after this.
 */
typedef struct smlm_ready_start smlm_ready_start_t;

struct smlm_ready_start {
	smlm_slot_slot_state_t	slot;
	uint8_t			digest[SMLM_SLOT_HEADER_DIGEST_SIZE];
	smlm_image_t		image;
};

/*
 * Decides from the unit_bytes bytes of the slot's first erase unit and the
 * capacity bytes at image, which hold the image; reads those of the image alone,
 * and none without a header that is whole and within the capacity.
 */
smlm_ready_start_t	smlm_ready_start(const uint8_t *unit,
    size_t unit_bytes, const uint8_t *image, uint32_t capacity);

/*
 * The configuration of an engine for the one app, on a board with these tables:
 * all that its own tables leave of an arena of arena_bytes is the app's.  False
 * where they leave nothing.
 */
bool	smlm_ready_config(size_t arena_bytes, const smlm_kind_t *kinds,
    uint32_t kind_count, const smlm_board_t *board, smlm_config_t *out);

/*
 * Loads the image under the firmware's policy, by which a request may name any
 * entry of the board's table, and starts the engine.
 */
smlm_err	smlm_ready_load(smlm_engine_t *engine, const smlm_image_t *image);

#endif /* !SMLM_READYMADE_START_H */
