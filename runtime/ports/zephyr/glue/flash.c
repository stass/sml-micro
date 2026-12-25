/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The three ranges of a firmware's flash, which share no byte: the firmware
 * with its images, which the link keeps inside its own range; the range of a
 * program that is loaded, Zephyr's second image; and Zephyr's storage, the
 * only one that changes while an engine lives.
 */

#include <zephyr/devicetree.h>
#include <zephyr/toolchain.h>

#define	FIRMWARE	DT_CHOSEN(zephyr_code_partition)
#define	SLOT		DT_NODELABEL(slot1_partition)
#define	STORAGE		DT_NODELABEL(storage_partition)

#if !DT_NODE_EXISTS(SLOT) || !DT_NODE_EXISTS(STORAGE)
#error "SMLMicro needs slot1_partition and storage_partition in the devicetree"
#endif

#define	END(range)	(DT_REG_ADDR(range) + DT_REG_SIZE(range))
#define	APART(a, b)	\
	(END(a) <= DT_REG_ADDR(b) || END(b) <= DT_REG_ADDR(a))

BUILD_ASSERT(APART(FIRMWARE, SLOT),
    "SMLMicro: the firmware's range shares flash with a loaded program's");
BUILD_ASSERT(APART(FIRMWARE, STORAGE),
    "SMLMicro: the firmware's range shares flash with the storage");
BUILD_ASSERT(APART(SLOT, STORAGE),
    "SMLMicro: a loaded program's range shares flash with the storage");
