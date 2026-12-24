/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of a host, which has no pins: twenty in memory, with the names of a
 * common board, for a program that is tried on a desk.  The LED is on D13.
 */

#include "pins.h"

#define	OUTPUTS(ROW)	\
	ROW(D0, "D0", 0)	\
	ROW(D1, "D1", 1)	\
	ROW(D2, "D2", 2)	\
	ROW(D3, "D3", 3)	\
	ROW(D4, "D4", 4)	\
	ROW(D5, "D5", 5)	\
	ROW(D6, "D6", 6)	\
	ROW(D7, "D7", 7)	\
	ROW(D8, "D8", 8)	\
	ROW(D9, "D9", 9)	\
	ROW(D10, "D10", 10)	\
	ROW(D11, "D11", 11)	\
	ROW(D12, "D12", 12)	\
	ROW(D13, "D13", 13)	\
	ROW(A0, "A0", 14)	\
	ROW(A1, "A1", 15)	\
	ROW(A2, "A2", 16)	\
	ROW(A3, "A3", 17)	\
	ROW(A4, "A4", 18)	\
	ROW(A5, "A5", 19)	\
	ROW(LED, "LED", 13)

enum {
	OUTPUTS(SMLM_PIN_NUMBER)
};

static const smlm_unit_t units[] = {
	OUTPUTS(SMLM_PIN_UNIT)
};

static const smlm_device_t devices[] = {
	OUTPUTS(SMLM_PIN_ENTRY)
};

const smlm_board_t smlm_board = {
	.devices = devices, .units = units,
	.device_count = SMLM_PIN_COUNT(devices),
	.unit_count = SMLM_PIN_COUNT(units), .pin_count = 20
};
