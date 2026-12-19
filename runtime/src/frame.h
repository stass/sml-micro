/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The frames of a process's stack as a return and the collector read them.
 *
 * A call into a frame whose record slot in the caller is A writes the
 * frame record into slot A of the caller and begins the callee's frame at
 * slot A + 1: the continuation PC in the low SMLM_ISA_RECORD_PC_BITS bits
 * of the record and A above them.  Only the call writes the record, and no
 * frame writes below its own slot 0, so the record of every suspended
 * frame is the one its call wrote: the caller's base is the callee's less
 * 1 less A, and the caller's frame resumes at the continuation PC.
 */

#ifndef SMLM_FRAME_H
#define SMLM_FRAME_H

#include <stdint.h>

#include "smlm_isa.h"

/* A frame record read: the continuation PC and the record slot A. */
typedef struct smlm_frame_record smlm_frame_record_t;

struct smlm_frame_record {
	uint32_t	pc;
	uint32_t	slot;
};

static inline smlm_frame_record_t
smlm_frame_record_read(uint32_t record)
{
	return ((smlm_frame_record_t){
	    .pc = record & ((UINT32_C(1) << SMLM_ISA_RECORD_PC_BITS) - 1),
	    .slot = record >> SMLM_ISA_RECORD_PC_BITS });
}

/*
 * The frames of a process stopped at a collection point: its stack of
 * words words, the word of the stack that is slot 0 of the top frame, and
 * the top frame's PC, the collection point.  Every frame below the top is
 * suspended at a call, its PC the continuation of the record above it.
 */
typedef struct smlm_frames smlm_frames_t;

struct smlm_frames {
	uint32_t	*stack;
	uint32_t	 words;
	uint32_t	 base;
	uint32_t	 pc;
};

#endif /* SMLM_FRAME_H */
