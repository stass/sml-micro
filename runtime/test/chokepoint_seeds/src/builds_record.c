/* A seed of the trace record chokepoint: a source outside the trace writer
 * whose own macro builds a record without asking whether anybody reads the
 * trace, which chokepoint_check.rb must refuse. */

#include "trace_writer.h"

#define PUT(w, kind, fuel)	smlm_trace_build_##kind((w), (fuel))

void	report_start(smlm_trace_writer_t *w);

void
report_start(smlm_trace_writer_t *w)
{
	PUT(w, start, 0);
}
