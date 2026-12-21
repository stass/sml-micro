/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The stage 2 at the start of the firmware's image: the 256-byte block
 * that stage2.rb made from pico-sdk's W25Q080 code, with its CRC-32.
 */

[[gnu::section(".boot2"), gnu::used]]
static const unsigned char smlm_rp2040_stage2[] = {
#embed "stage2_block.bin"
};

/* A block cut short would otherwise link as code followed by zeros. */
static_assert(sizeof smlm_rp2040_stage2 == 256,
    "the stage 2 block must be 256 bytes");
