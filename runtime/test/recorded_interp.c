/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter, whose steps reach other processes through the functions of
 * app_record.h.
 */

#include "app_record.h"

#define	smlm_peer_of_service	recorded_peer_of_service
#define	smlm_peers_whereis	recorded_whereis
#define	smlm_peers_send		recorded_send
#define	smlm_peers_receive	recorded_receive

#include "interp.c"
