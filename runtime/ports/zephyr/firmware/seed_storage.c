/* SPDX-License-Identifier: BSD-2-Clause */
/* Seed: an image in the storage, where seed_storage.ld puts it. */

#include <stdint.h>
#include <zephyr/toolchain.h>

__used __attribute__((section(".smlm_seed_storage")))
const uint8_t smlm_seed_storage[] = { 1 };
