/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP core port's own interface, for the port's sources and its
 * firmware.  No name of CMSIS appears here; only the port's C files
 * include it, through alif_hp.h.
 */

#ifndef SMLM_ALIF_HP_PORT_H
#define SMLM_ALIF_HP_PORT_H

/*
 * The firmware's entry, which startup calls once the core is set up
 * (startup.c) and which never returns.  Each firmware defines it.
 */
[[noreturn]] void	smlm_alif_hp_firmware(void);

#endif /* SMLM_ALIF_HP_PORT_H */
