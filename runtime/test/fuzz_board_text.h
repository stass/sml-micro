/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of smlm's readers of text about a board: picotool's version
 * and its last line (picotool.h), what a system says of a USB device
 * (usb_text.h), the places of a project file (project.h), and the debug section
 * of an image (source_map.h).  An input's first
 * byte chooses the reader; the rest is the text.  A reader that breaks its
 * promise ends the process by abort().
 */

#ifndef SMLM_FUZZ_BOARD_TEXT_H
#define SMLM_FUZZ_BOARD_TEXT_H

#include <stddef.h>
#include <stdint.h>

typedef enum smlm_fuzz_board_text {
	SMLM_FUZZ_BOARD_TEXT_PICOTOOL,
	SMLM_FUZZ_BOARD_TEXT_USB,
	SMLM_FUZZ_BOARD_TEXT_PLACES,
	SMLM_FUZZ_BOARD_TEXT_SOURCE_MAP,
	SMLM_FUZZ_BOARD_TEXT_COUNT,
} smlm_fuzz_board_text_t;

/* Runs one input; the value is libFuzzer's, always 0. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif /* !SMLM_FUZZ_BOARD_TEXT_H */
