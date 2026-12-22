/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The nRF54L15's part of the fault record (fault.h). */

#ifndef SMLM_FAULT_PORT_H
#define	SMLM_FAULT_PORT_H

#include "nrf.h"

#define	SMLM_FAULT_STACK_LIMIT	smlm_nrf54l15_fault_stack_limit
#define	SMLM_FAULT_STACK_TOP	smlm_nrf54l15_fault_stack_top
#define	SMLM_FAULT_MAIN_LIMIT	smlm_nrf54l15_stack_limit
#define	SMLM_FAULT_MAIN_TOP	smlm_nrf54l15_stack_top

#endif /* SMLM_FAULT_PORT_H */
