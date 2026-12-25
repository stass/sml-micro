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
#define	smlm_peers_receive_by	recorded_receive_by
#define	smlm_peers_timer	recorded_timer
#define	smlm_peers_watch	recorded_watch
#define	smlm_peers_expect	recorded_expect
#define	smlm_peers_reply	recorded_reply
#define	smlm_peers_cancel	recorded_cancel
#define	smlm_peers_sleep	recorded_sleep
/*
 * Stands in the scope of the step, for the number of the process's slot, which
 * the peers do not hold.
 */
#define	smlm_peers_instant(peers, us)					\
	recorded_instant((peers), r->call->process->slot, (us))

#include "interp.c"
