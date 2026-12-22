/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * For a port whose console carries the run format: every record the engine
 * writes has a line there.  The longest is either a record of fields alone
 * or an event record with its event, and both are checked against the most
 * bytes a line carries, so a build whose engine could write a longer one
 * does not compile.
 */

#ifndef SMLM_SCRIPTED_RUN_RECORDS_H
#define	SMLM_SCRIPTED_RUN_RECORDS_H

#include "smlm_run.h"
#include "smlm_trace.h"
#include "smlmicro.h"

static_assert(SMLM_TRACE_FIXED_RECORD_BYTES <= SMLM_RUN_RECORD_BYTES,
    "every record of fields alone has a line");
static_assert(SMLM_TRACE_HEADER_SIZE + SMLM_TRACE_RECORD_SIZE +
    sizeof(smlm_event_t) <= SMLM_RUN_RECORD_BYTES,
    "an event record has a line");

#endif /* SMLM_SCRIPTED_RUN_RECORDS_H */
