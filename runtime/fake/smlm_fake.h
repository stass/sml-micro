/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fake: a driver for a device of any kind that touches no hardware.  It
 * answers each call from a script and tells its log of each call and each
 * reset.  What smlmc kinds writes adapts it to the operations of a kind: the
 * entry of a device names an adapter's functions as its calls, smlm_fake_reset() as
 * its reset and a smlm_fake_t of its own as its state.
 *
 * This is plain C that a firmware's own toolchain compiles.
 */

#ifndef SMLM_FAKE_H
#define	SMLM_FAKE_H

#include <stdint.h>

#include "smlmicro.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct smlm_fake smlm_fake_t;
typedef struct smlm_fake_answer smlm_fake_answer_t;
typedef struct smlm_fake_event smlm_fake_event_t;

/* One step of a script: the operation it expects and what the driver answers. */
struct smlm_fake_answer {
	uint64_t	words;		/* as a driver's function answers */
	uint32_t	operation;
	uint32_t	unused;		/* 0; no padding depends on the target */
};

/* What the operation of an event says for a reset. */
#define	SMLM_FAKE_RESET	UINT32_MAX

/*
 * What it says for a configuration, whose first argument is the end policy; the
 * parameters are not told.
 */
#define	SMLM_FAKE_CONFIGURE	(UINT32_MAX - 1)

/* A call; or a configuration or a reset, neither of which has an answer. */
struct smlm_fake_event {
	const smlm_fake_t	*fake;
	uint32_t		 operation;	/* or one of the two above */
	uint32_t		 arguments[3];
	uint64_t		 answer;
	uint32_t		 stray;		/* 1 for a stray, else 0 */
};

typedef void	smlm_fake_log_t(void *ctx, const smlm_fake_event_t *event);

/*
 * A device's state.  A call of the operation that the script's next step
 * expects takes that step and its answer.  Any other call, one past the
 * script's end among them, is a stray: it is answered 0, takes no step and is
 * counted.  A reset takes no step.
 */
struct smlm_fake {
	const smlm_fake_answer_t	*script;	/* null without one */
	uint32_t			 steps;
	uint32_t			 taken;		/* 0 at first */
	uint32_t			 strays;	/* 0 at first; stays at its most */
	smlm_fake_log_t			*log;		/* null without one */
	void				*ctx;		/* the log's */
};

/* What an adapter does with a call of its operation; state is a smlm_fake_t. */
uint64_t	smlm_fake_call(void *state, uint32_t operation, uint32_t first,
		    uint32_t second, uint32_t third);

/* The reset of a fake of any kind, which is quiet at once. */
smlm_device_reset_t	smlm_fake_reset;

/* The configuration of a fake of any kind, which takes no step either. */
smlm_device_configure_t	smlm_fake_configure;

#ifdef __cplusplus
}
#endif

#endif /* !SMLM_FAKE_H */
