/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the processes of an app do that another process can tell: each send,
 * reply, receive, wait given up, instant, end of a sleep, timer registered,
 * reply target opened, either canceled, look-up of a service and end, and each
 * firing of a timer, in the order the engine took them, one line each on the
 * standard output (app_runner.c states the lines).
 *
 * The functions stand between the steps and the processes' peers: each does
 * what the function of peers.h that it is named after does, by calling it,
 * and reports what that gave its caller.  recorded_interp.c and
 * recorded_engine.c compile the runtime's sources with calls of these.
 */

#ifndef SMLM_APP_RECORD_H
#define SMLM_APP_RECORD_H

#include <stdbool.h>
#include <stdint.h>

#include "peers.h"

smlm_process_slot_t	*recorded_peer_of_service(const smlm_peers_t *peers,
    uint32_t service);

void		recorded_whereis(const smlm_peers_t *peers, uint32_t service,
    uint32_t *to);

[[nodiscard]] smlm_sending_t	recorded_send(const smlm_peers_t *peers,
    const smlm_process_slot_t *to, smlm_objects_t *objects, uint32_t pc,
    uint32_t descriptor, const uint32_t *message, uint32_t *outcome);

[[nodiscard]] smlm_receipt_t	recorded_receive(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc,
    smlm_receive_space_t space, uint32_t descriptor, uint32_t *to);

[[nodiscard]] smlm_receipt_t	recorded_receive_by(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    uint32_t *at);

/* The instant that the process of the slot numbered slot makes. */
uint64_t	recorded_instant(const smlm_peers_t *peers, uint32_t slot,
    uint64_t us);

/* A step of the sleep of the process of the slot numbered slot. */
[[nodiscard]] bool	recorded_sleep(const smlm_peers_t *peers, uint32_t slot,
    uint64_t instant);

[[nodiscard]] smlm_enrollment_t	recorded_timer(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at);

[[nodiscard]] smlm_enrollment_t	recorded_watch(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at);

[[nodiscard]] bool	recorded_expect(const smlm_peers_t *peers, uint32_t slot,
    uint32_t *to);

[[nodiscard]] smlm_sending_t	recorded_reply(const smlm_peers_t *peers,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at);

void		recorded_cancel(const smlm_peers_t *peers, uint32_t slot,
    uint32_t token);

/* Of a timer that is served, its firing; of a receive's deadline, nothing. */
void		recorded_serve_timer(const smlm_peers_t *peers, uint32_t slot,
    uint32_t number);

/* A signal that fires the watch of the device in the row held. */
void		recorded_serve_watch(const smlm_peers_t *peers,
    const smlm_held_t *held);

/* Ends the process of the slot numbered slot. */
void		recorded_end(uint32_t slot, smlm_process_slot_t *s,
    smlm_call_t end);

#endif /* !SMLM_APP_RECORD_H */
