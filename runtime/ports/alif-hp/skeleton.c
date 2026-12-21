/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The skeleton firmware: startup's reset path and then a wait, with no
 * console.  It keeps what startup left in a record in DTCM, which a
 * debugger reads after a halt: a marker that the firmware was entered,
 * the value of an initialized word (so the copy from ITCM ran), and the
 * registers startup set, CPACR, CCR and FPSCR.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"

/* "SKEL", written last, once the record is whole. */
#define	SMLM_ALIF_HP_SKELETON_ENTERED	0x534b454cu

typedef struct {
	uint32_t entered;
	uint32_t copied;
	uint32_t cpacr;
	uint32_t ccr;
	uint32_t fpscr;
} smlm_alif_hp_skeleton_t;

/* The word whose initial value only startup's copy brings to DTCM. */
static volatile uint32_t smlm_alif_hp_skeleton_initial = 0x600dc0deu;

/* The record, which the debugger finds by its symbol in the ELF. */
[[gnu::used]] static volatile smlm_alif_hp_skeleton_t smlm_alif_hp_skeleton;

void
smlm_alif_hp_firmware(void)
{
	smlm_alif_hp_skeleton.copied = smlm_alif_hp_skeleton_initial;
	smlm_alif_hp_skeleton.cpacr = SCB->CPACR;
	smlm_alif_hp_skeleton.ccr = SCB->CCR;
	smlm_alif_hp_skeleton.fpscr = __get_FPSCR();
	smlm_alif_hp_skeleton.entered = SMLM_ALIF_HP_SKELETON_ENTERED;
	for (;;)
		;
}
