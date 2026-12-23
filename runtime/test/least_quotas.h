/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The quota section of an app without a process class, for a test that hands
 * admission its sections one by one: a message limit of 64 bytes alone.
 */

#ifndef SMLM_LEAST_QUOTAS_H
#define SMLM_LEAST_QUOTAS_H

#include <stdint.h>

#include "smlm_image.h"

static const uint8_t smlm_least_quotas[SMLM_IMAGE_APP_QUOTA_SIZE] = { 64 };

#endif
