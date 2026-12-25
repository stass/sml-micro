/* SPDX-License-Identifier: BSD-2-Clause */
/* Seed: a firmware that reaches the range of a loaded program. */

#include <stdint.h>
#include <zephyr/devicetree.h>
#include <zephyr/toolchain.h>

__used const uint8_t smlm_seed_reach[
    DT_REG_SIZE(DT_CHOSEN(zephyr_code_partition))] = { 1 };
