/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * SHA-256 as FIPS 180-4 defines it, over bytes that lie in memory whole: the
 * digest by which a catalog entry and the app slot's header name an image.
 * Freestanding, with no static state.
 */

#ifndef SMLM_SHA256_H
#define SMLM_SHA256_H

#include <stddef.h>
#include <stdint.h>

#define	SMLM_SHA256_BYTES	32

/* Stores the digest of the count bytes at bytes in out. */
void	smlm_sha256(const uint8_t *bytes, size_t count,
    uint8_t out[static SMLM_SHA256_BYTES]);

#endif /* !SMLM_SHA256_H */
