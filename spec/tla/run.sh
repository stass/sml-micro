#!/bin/sh
#
# run.sh -- the SMLMicro TLA+ model-check runner.
#
# Adapted from the runner of the owner's OpenBDB project
# (specs/tla/run.sh there): the parallel checks, the verdict cache and the
# timing report are its design; the table of checks, the version floor, the
# trace rows and the TOOL verdict are this project's.
#
# Drives TLC over every model in this directory and asserts that:
#   - each GOOD config passes with no invariant or property violation, and
#   - each BROKEN config fails with the SPECIFIC invariant or temporal
#     property it is meant to expose (not merely "some" failure -- this proves
#     each property bites and distinguishes a real counterexample from a
#     parse/tool error).
# A run in which TLC throws an exception of its own is neither: it is
# reported as TOOL, a tool fault with no verdict.
#
# Exit status is 0 iff every expectation holds (a TOOL row exits 1 too).
#
# Requirements: a JVM, Ruby (the clock, the cache key, the trace export) and
# the TLA+ tools jar (tla2tools.jar), release 1.8.0 or later, named by
# $TLA_TOOLS_JAR.
#
# Usage:
#   ./run.sh                 # check every model
#   ./run.sh RunnerSmoke     # check only rows whose module or config file name
#                            # contains a filter; several filters select any
#   SPEC_DEEP=1 ./run.sh     # also the rows marked `deep' (make spec-deep)
#
# Environment: TLA_CACHE_DIR, TLA_LOG_DIR, TLA_TRACE_DIR (where the cache,
# the logs and the traces go; `make' puts all three under its BUILD),
# TLA_NO_CACHE=1 (check every row), TLA_JOBS, TLA_WORKERS, TLA_JVM_MEM.
set -eu

FILTERS="$(printf '%s\n' "$@")"  # one per line: grep -F matches any
RUBY="${RUBY:-ruby}"

# HOW THE MACHINE IS SPENT.  Every check is an independent TLC run -- its own
# process, its own metadir, its own log -- so the cores can go across checks or
# inside one, and the two compete for the same machine.
#
# Across wins for the bulk, because the suite is many checks and TLC's own
# threading is sublinear: its workers share one queue and one fingerprint set,
# so the tenth thread on one model buys less than a tenth model beside it.
#
# BUT A MODEL-CHECKING SUITE IS HEAVY-TAILED, and that decides the shape.  A
# handful of checks cost minutes each while most cost a second or two, so near
# the end one check is running alone -- and its cost is the floor nothing below
# it can beat.  Splitting the cores evenly across a pool would starve exactly that
# check: it would run alone on a fraction of the machine.
#
# So each check gets `auto' (every core) and the POOL is small.  While there is
# work to spread, the pool oversubscribes and the scheduler shares out what
# TLC's own threading cannot use; when one long check is left, it has the whole
# machine, which is the case that sets the total.
#
# Both are overridable: TLA_JOBS=1 restores strictly serial behavior, which is
# what to use when triaging a check that fails only under load.
_ncpu=$( (getconf _NPROCESSORS_ONLN || sysctl -n hw.ncpu || nproc) 2>/dev/null ) ||
    _ncpu=
case "$_ncpu" in ''|*[!0-9]*) _ncpu=4 ;; esac
JOBS="${TLA_JOBS:-$(( _ncpu / 8 ))}"
case "$JOBS" in ''|*[!0-9]*) echo "ERROR: TLA_JOBS is not a number: $JOBS" >&2; exit 2 ;; esac
[ "$JOBS" -lt 1 ] && JOBS=1
[ "$JOBS" -gt 6 ] && JOBS=6
WORKERS="${TLA_WORKERS:-auto}"

# Each JVM sizes its fingerprint set from its heap, and TLC's default is a
# quarter of physical memory -- which several at once would oversubscribe into
# swapping, turning a scheduling win into a loss no timing would explain.
#
# AND THE GARBAGE COLLECTOR TLC ASKS FOR.  TLC prints a warning on every run
# recommending -XX:+UseParallelGC, because it allocates hard and cares about
# throughput rather than pause time; the JVM's default collector optimizes for
# the opposite.  Taking the tool's own advice changes nothing about what is
# checked.
#
# The heap share derived from TLA_JOBS stays out of the cache key: a heap too
# small for a model stops its run with an error before any verdict, never in
# a met expectation, so it cannot turn a verdict into another, and keying on
# it would make every cached row miss whenever TLA_JOBS changes.  Options a
# caller passes in TLA_JVM_MEM (which might set a TLC system property) are in
# the key.
JVM_MEM="${TLA_JVM_MEM:--XX:MaxRAMPercentage=$(( 60 / JOBS ))}"
JVM_ARGS="$JVM_MEM -XX:+UseParallelGC"
KEY_JVM="${TLA_JVM_MEM:-} -XX:+UseParallelGC"

# The checking flags, named so the cache key below can include them: changing
# any of them changes what a run means, and a cached verdict must not survive
# that.
#
# `-deadlock' DISABLES deadlock checking (the flag reads the other way round).
# A terminal state where no action is enabled is expected in these models, not
# a bug; a model that must not stop says so with a temporal property.
#
# `-noTE' stops TLC from writing a trace-exploration module
# (<Module>_TTrace_<time>.tla) beside the model after every counterexample:
# the counterexample is read from the log, and the tree is not a scratch
# directory.
TLC_ARGS="-deadlock -noTE -workers $WORKERS -cleanup"
# A TRACE ROW EXPORTS ITS COUNTEREXAMPLE, which the engine's tests replay, so
# the counterexample must be the same on every run and host (determinism).
# Three things TLC leaves to chance decide it, and each is pinned here: worker
# scheduling (one worker), the fingerprint polynomial TLC draws at random on
# each run, which orders the liveness search (`-fp'), and the moments TLC checks
# liveness during the search, which depend on elapsed time (`-lncheck final':
# once, after the state space is complete).  The polynomial index is arbitrary;
# changing it changes every exported loop.
TRACE_TLC_ARGS="-deadlock -noTE -workers 1 -fp 7 -lncheck final -cleanup"

# The directories a caller names are read against the directory the runner
# was started from, before the cd below moves it into the models' directory:
# `TLA_CACHE_DIR=build/c spec/tla/run.sh' means build/c at the top, never
# spec/tla/build/c inside the tree.
absolute() {
    case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$(pwd)" "$1" ;; esac
}
_tmp="${TMPDIR:-/tmp}"
_tmp="${_tmp%/}"
LOG_DIR=$(absolute "${TLA_LOG_DIR:-$_tmp/smlmicro-tla-logs}")
# The exported traces are build outputs: `make spec' and the runtime build put
# them under the build tree, where the engine's tests read them.
TRACE_DIR=$(absolute "${TLA_TRACE_DIR:-$_tmp/smlmicro-tla-traces}")
CACHE_DIR=""
[ -z "${TLA_CACHE_DIR:-}" ] || CACHE_DIR=$(absolute "$TLA_CACHE_DIR")

if [ -z "${TLA_TOOLS_JAR:-}" ]; then
    echo "ERROR: TLA_TOOLS_JAR is not set.  Set it to the path of tla2tools.jar," >&2
    echo "       release 1.8.0 or later (docs/implementation-plan.md, section 2)." >&2
    exit 2
fi
JAR=$(absolute "$TLA_TOOLS_JAR")
if ! command -v java >/dev/null 2>&1; then
    echo "ERROR: 'java' not found on PATH.  Install a JVM (e.g. 'brew install temurin')." >&2
    exit 2
fi
if ! command -v "$RUBY" >/dev/null 2>&1; then
    echo "ERROR: Ruby ('$RUBY') not found; set RUBY to its path." >&2
    exit 2
fi
if [ ! -f "$JAR" ]; then
    echo "ERROR: TLA+ tools jar not found at: $JAR" >&2
    echo "       Set TLA_TOOLS_JAR to your tla2tools.jar path and re-run." >&2
    exit 2
fi

# THE TOOL'S IDENTITY, and its floor.  TLC's banner line names its version
# and source revision; it goes into the cache key below, with the SHA-256 of
# the jar itself, so a verdict another jar produced is never served for this
# one.
#
# An older release is refused before anything runs.  TLC before release
# 1.8.0 (banner version 2.19 and below) can die while printing a liveness
# counterexample (upstream issue #597), and it reports a violated temporal
# property without naming it, which the LIVENESS match below needs.  Release
# 1.8.0 numbers TLC by its build date, so every later release orders above
# this floor.
TLC_MIN_VERSION=2026.12.16
# The banner is picked by its text, not its position: the JVM may print a
# line of its own first (JAVA_TOOL_OPTIONS, a deprecation warning).
TOOL_ID=$(java -cp "$JAR" tlc2.TLC 2>&1 | grep -m1 '^TLC2 Version') || TOOL_ID=
tlc_version=$(printf '%s\n' "$TOOL_ID" | sed -n 's/^TLC2 Version \([0-9][0-9.]*\).*/\1/p')
if [ -z "$tlc_version" ] ||
   ! awk -v have="$tlc_version" -v need="$TLC_MIN_VERSION" 'BEGIN {
         n = split(have, h, "."); m = split(need, w, ".")
         for (i = 1; i <= m; i++) {
             if (i > n || h[i] + 0 < w[i] + 0) exit 1
             if (h[i] + 0 > w[i] + 0) exit 0
         }
         exit 0 }'; then
    echo "ERROR: $JAR is not TLA+ tools 1.8.0 or later." >&2
    echo "       Its banner reads: ${TOOL_ID:-(nothing)}" >&2
    echo "       Fetch the release jar named in docs/implementation-plan.md," >&2
    echo "       section 2, and set TLA_TOOLS_JAR to its path." >&2
    exit 2
fi

cd "$(dirname "$0")" || exit 2

# Each row: "<Module> <config-file> <expectation> <kind> <when>"
#   PASS                  -> expect a clean model-checking run
#   VIOLATION:<Invariant> -> expect exactly this invariant to be reported violated
#   LIVENESS:<Property>   -> expect this temporal property to be reported
#                            violated (see the LIVENESS case in the worker
#                            below for how the violation is attributed)
#   <kind>: "plain" for hand-written TLA+; "pcal" for a PlusCal model whose
#           TLA+ translation must be regenerated (in place, between the
#           BEGIN/END TRANSLATION markers) before checking; or a trace kind,
#           "scenario", "fault", "loop" or "owes": hand-written TLA+ whose
#           counterexample, once the row has met its expectation, is
# exported by export_trace.rb to TRACE_DIR/<config>.trace.  A trace row runs
# with TRACE_TLC_ARGS, so
#           that its counterexample is the same on every run; its cache
#           entry keeps the trace, so a cached trace row still writes it.
#   <when>: "always", or "deep" for a row only SPEC_DEEP runs.
#
# WHAT DOES NOT NEED CHECKING AGAIN.
#
# A check's verdict is a function of exactly these things: the text of the
# modules it reads, the configuration text, the expectation this suite holds
# it to, the code that reads TLC's log as a verdict, and the tool and flags
# that run it -- plus, for a trace row, the exporter and the Ruby that runs
# it, which turn the log into the trace.  Nothing else can change the answer
# -- TLC's exhaustive search over a finite space, for safety and for liveness
# alike, reaches the same verdict every time, and the verdict does not depend
# on the machine or on how long it took.  So a check whose inputs are
# byte-identical to one that already met its expectation has nothing left to
# learn, and the ordinary case -- editing one model and re-running the suite
# -- otherwise spends nearly all its time re-proving models nobody touched.
# The cache key is the SHA-256 of all of them (the worker below builds it).
#
# The module text is hashed AFTER the PlusCal translation, so an edited
# algorithm whose translation was never refreshed hashes as what it actually
# is rather than as what it was meant to be.
#
# ONLY A MET EXPECTATION IS EVER CACHED.  A failure is the thing you are about
# to work on, and a suite that remembered failures would make its output depend
# on what it happened to run before.
#
# WHAT KEEPS THIS FROM BEING A GREEN THAT PROVED NOTHING: every cached row says
# so on its face, the totals line separates checked from cached, and
# TLA_NO_CACHE=1 runs the lot.  A cached row is a claim about an earlier run of
# the same inputs, and the summary never lets it read as a claim about this one.
#
# The cache is a build output: it lives where TLA_CACHE_DIR names (`make'
# sets it under BUILD), never in the source tree, and with no TLA_CACHE_DIR
# there is none.  A cache is trusted, since a planted entry reads as a met
# expectation, so it has no default in a shared place such as /tmp, and a
# directory this user does not own, or one others may write, is not used.
# Every key covers every input, so one cache can serve several checkouts
# and build directories.
if [ -n "${TLA_NO_CACHE:-}" ]; then
    CACHE_DIR=""
elif [ -n "$CACHE_DIR" ]; then
    if ! (umask 077 && mkdir -p "$CACHE_DIR") 2>/dev/null ||
       [ -z "$(find "$CACHE_DIR" -prune -user "$(id -u)" \
                ! -perm -0020 ! -perm -0002 2>/dev/null)" ]; then
        echo "note: cannot use the cache $CACHE_DIR (not creatable, not" \
            "this user's, or writable by others); checking every row" >&2
        CACHE_DIR=""
    fi
fi

CHECKS=$(cat <<'EOF'
RunnerSmoke           RunnerSmoke.cfg                      PASS                                       plain  always
RunnerSmoke           RunnerSmoke_broken_bound.cfg         VIOLATION:Bounded                          plain  always
RunnerSmoke           RunnerSmoke_broken_fairness.cfg      LIVENESS:ReachesMax                        plain  always
RunnerSmokePcal       RunnerSmokePcal.cfg                  PASS                                       pcal   always
Sched                 Sched.cfg                            PASS                                       plain  deep
Sched                 Sched_step.cfg                       PASS                                       plain  deep
Sched                 Sched_ends.cfg                       PASS                                       plain  deep
Sched                 Sched_turns.cfg                      PASS                                       plain  always
Sched                 Sched_turns_step.cfg                 PASS                                       plain  always
Sched                 Sched_ends_small.cfg                 PASS                                       plain  always
Sched                 Sched_halt.cfg                       PASS                                       plain  always
Sched                 Sched_host.cfg                       PASS                                       plain  always
Sched                 Sched_grants.cfg                     PASS                                       plain  always
Sched                 Sched_grants_svccap.cfg              PASS                                       plain  always
Sched                 Sched_deadline.cfg                   PASS                                       plain  always
Sched                 Sched_alarm.cfg                      PASS                                       plain  always
Sched                 Sched_reset_tail.cfg                 PASS                                       plain  always
Sched                 Sched_remainder.cfg                  PASS                                       plain  always
Sched                 Sched_draws.cfg                      PASS                                       plain  always
Sched                 Sched_progress.cfg                   PASS                                       plain  deep
Sched                 Sched_broken_keep_fragment.cfg       VIOLATION:Conservation                     plain  always
Sched                 Sched_broken_grant_fits.cfg          VIOLATION:FragmentBound                    plain  always
Sched                 Sched_broken_observe_every_end.cfg   VIOLATION:ObserveAfterUnit                 plain  always
Sched                 Sched_broken_credit_only.cfg         VIOLATION:TurnEndCause                     plain  always
Sched                 Sched_broken_period_return.cfg       VIOLATION:PeriodCap                        plain  always
Sched                 Sched_broken_ack_at_entry.cfg        VIOLATION:StopWithinPoll                   plain  always
Sched                 Sched_broken_overdraw.cfg            VIOLATION:NoOverdraw                       plain  always
Sched                 Sched_broken_turn_first.cfg          VIOLATION:MandatoryFirst                   plain  always
Sched                 Sched_broken_halt_lazy.cfg           VIOLATION:HaltedNeverRuns                  plain  always
Sched                 Sched_slots.cfg                      PASS                                       plain  always
Sched                 Sched_sources.cfg                    PASS                                       plain  always
Sched                 Sched_withdraw.cfg                   PASS                                       plain  always
Sched                 Sched_broken_need_shortfall.cfg      VIOLATION:NeedExact                        plain  always
Sched                 Sched_broken_wake_no_period.cfg      VIOLATION:WakeAhead                        plain  always
Sched                 Sched_broken_mand_credit.cfg         VIOLATION:EveryUnitPaid                    plain  always
Sched                 Sched_broken_keep_queue.cfg          VIOLATION:MandatoryAnswers                 plain  always
Sched                 Sched_broken_reset_once.cfg          VIOLATION:ResetsStarted                    plain  always
Sched                 Sched_broken_reset_at_return.cfg     VIOLATION:ResetsStarted                    plain  always
Sched                 Sched_broken_end_unqueued.cfg        VIOLATION:EndOwes                          plain  always
Sched                 Sched_broken_halt_unqueued.cfg       VIOLATION:EndOwes                          plain  always
Sched                 Sched_broken_end_in_front.cfg        VIOLATION:ResetsInOrder                    plain  always
Sched                 Sched_broken_halt_goes_on.cfg        VIOLATION:HandOutStraight                  plain  always
Sched                 Sched_broken_entry_unobserved.cfg    VIOLATION:EntryObserves                    plain  always
Sched                 Sched_broken_quantum_poll.cfg        VIOLATION:WindowExact                      plain  always
Sched                 Sched_broken_rest_lost.cfg           VIOLATION:WindowExact                      plain  always
Sched                 Sched_broken_step_wide.cfg           VIOLATION:WindowExact                      plain  always
Sched                 Sched_broken_draw_unpaid.cfg         VIOLATION:PollsApart                       plain  always
Sched                 Sched_broken_fill_unpolled.cfg       VIOLATION:PollDistance                     plain  always
Sched                 Sched_broken_arm_unset.cfg           VIOLATION:AlarmArmed                       plain  always
Sched                 Sched_broken_pass_unfit.cfg          VIOLATION:Settled                          plain  always
Sched                 Sched_broken_keep_nofit.cfg          VIOLATION:Settled                          plain  always
Sched                 Sched_broken_pcur_stuck.cfg          VIOLATION:CursorPastLast                   plain  always
Sched                 Sched_broken_alone_source.cfg        VIOLATION:AloneIsNext                      plain  always
Sched                 Sched_broken_alone_app.cfg           VIOLATION:AloneIsNext                      plain  always
Sched                 Sched_broken_alone_mandatory.cfg     VIOLATION:AloneIsNext                      plain  always
Sched                 Sched_broken_alone_quota.cfg         VIOLATION:AloneIsNext                      plain  always
Sched                 Sched_broken_alone_round.cfg         VIOLATION:AloneIsNext                      plain  always
Sched                 Sched_broken_alone_sibling.cfg       VIOLATION:AloneIsNext                      plain  always
Sched                 Sched_broken_settle_observes.cfg     VIOLATION:OpportunityCommits               plain  always
Sched                 Sched_broken_reset_lazy.cfg          LIVENESS:LiveResetsStarted                 plain  always
Sched                 Sched_broken_slot_passed_over.cfg    LIVENESS:LiveAppProgress                   plain  always
Sched                 Sched_broken_scur_stuck.cfg          LIVENESS:LiveSourceProgress                plain  always
Sched                 Sched_broken_withdraw_kept.cfg       VIOLATION:SourceHasWork                    plain  always
Sched                 Sched_broken_keep_stop.cfg           VIOLATION:StopAnswers                      plain  always
Sched                 Sched_broken_poll_once.cfg           VIOLATION:StopWithinPoll                   plain  always
Sched                 Sched_churn.cfg                      PASS                                       plain  deep
Sched                 Sched_churn_reset.cfg                PASS                                       plain  deep
Sched                 Sched_churn_small.cfg                PASS                                       plain  always
Sched                 Sched_cleanup.cfg                    PASS                                       plain  always
Sched                 Sched_witness_resets.cfg             LIVENESS:WitnessResetsStarted              plain  deep
Sched                 Sched_witness_app.cfg                LIVENESS:WitnessAppProgress                plain  always
Sched                 Sched_witness_source.cfg             LIVENESS:WitnessSourceProgress             plain  always
Sched                 Sched_witness_two_draws.cfg          VIOLATION:WitnessTwoDraws                  plain  always
Sched                 Sched_witness_clean_stop.cfg         VIOLATION:WitnessCleanStop                 plain  always
Sched                 Sched_witness_source_stop.cfg        VIOLATION:WitnessSourceStop                plain  always
Sched                 Sched_witness_mand_stop.cfg          VIOLATION:WitnessMandStop                  plain  always
Sched                 Sched_witness_pass_stop.cfg          VIOLATION:WitnessPassStop                  plain  always
Sched                 Sched_witness_grants.cfg             VIOLATION:ScenarioGrants                   scenario always
Sched                 Sched_witness_deadline.cfg           VIOLATION:ScenarioResets                   scenario always
Sched                 Sched_witness_alarm.cfg              VIOLATION:ScenarioAlarmStop                scenario always
Sched                 Sched_witness_window.cfg             VIOLATION:ScenarioResumed                  scenario always
Sched                 Sched_broken_overdraw_deadline.cfg   VIOLATION:NoOverdraw                       fault  always
Sched                 Sched_broken_slot_passed_over_16.cfg LIVENESS:LiveAppProgress                   loop   always
Sched                 Sched_owes_short_grant.cfg           LIVENESS:OwedAppProgress                   owes   always
SchedPair             SchedPair.cfg                        PASS                                       plain  always
SchedPair             SchedPair_stops.cfg                  PASS                                       plain  always
SchedPair             SchedPair_witness_stop.cfg           VIOLATION:PairStopReached                  plain  always
SchedPair             SchedPair_witness_mand_stop.cfg      VIOLATION:PairMandStopReached              plain  always
SchedPair             SchedPair_broken_stop_ends_turn.cfg  VIOLATION:SameSequence                     plain  always
SchedPair             SchedPair_witness_reached.cfg        VIOLATION:PairReached                      plain  always
SchedPair             SchedPair_broken_credit_by_left.cfg  VIOLATION:SameSequence                     plain  always
SchedPair             SchedPair_broken_entry_acts.cfg      VIOLATION:SameAtSameSpend                  plain  always
DeviceSource          DeviceSource.cfg                     PASS                                       plain  always
DeviceSource          DeviceSource_broken_first.cfg        VIOLATION:OnceEach                         plain  always
DeviceSource          DeviceSource_broken_first_served.cfg LIVENESS:Delivered                         plain  always
Window                Window.cfg                           PASS                                       plain  always
Window                Window_witness_stopped.cfg           VIOLATION:StoppedAtSecondDraw              plain  always
Window                Window_broken_wide_window.cfg        VIOLATION:PollGap                          plain  always
Window                Window_broken_rest_lost.cfg          VIOLATION:OneWindow                        plain  always
Window                Window_broken_pay_first.cfg          VIOLATION:StopIsPrefix                     plain  always
Device                Device.cfg                           PASS                                       plain  always
Device                Device_answered.cfg                  PASS                                       plain  always
Device                Device_deep.cfg                      PASS                                       plain  deep
Device                Device_nested.cfg                    PASS                                       plain  always
Device                Device_recovers.cfg                  PASS                                       plain  always
Device                Device_recovers_deep.cfg             PASS                                       plain  deep
Device                Device_retires.cfg                   PASS                                       plain  always
Device                Device_served.cfg                    PASS                                       plain  always
Device                Device_told.cfg                      PASS                                       plain  always
Device                Device_turns.cfg                     PASS                                       plain  always
Device                Device_broken_abort_forgotten.cfg    LIVENESS:Recovers                          plain  always
Device                Device_broken_bound_from_turn.cfg    LIVENESS:Answered                          plain  always
Device                Device_broken_drain_failure_kept.cfg VIOLATION:NothingInherited                 plain  always
Device                Device_broken_expiry_trusted.cfg     VIOLATION:OutcomeIsOwn                     plain  always
Device                Device_broken_fixed_order.cfg        VIOLATION:OneTurnEach                      plain  always
Device                Device_broken_fixed_order_served.cfg LIVENESS:Served                            plain  always
Device                Device_broken_hint_is_answer.cfg     VIOLATION:LentIsThere                      plain  always
Device                Device_broken_late_reply_kept.cfg    VIOLATION:OneOutcome                       plain  always
Device                Device_broken_lends_unit_storage.cfg VIOLATION:LentIsPrivate                    plain  always
Device                Device_broken_outcome_over_reset.cfg VIOLATION:NothingInherited                 plain  always
Device                Device_broken_own_change_awaited.cfg VIOLATION:Told                             plain  always
Device                Device_broken_quiet_unsignaled.cfg   VIOLATION:Told                             plain  always
Device                Device_broken_reports_twice.cfg      VIOLATION:OutcomeIsOwn                     plain  always
Device                Device_broken_reset_dropped.cfg      VIOLATION:NothingInherited                 plain  always
Device                Device_broken_reset_with_scope_only.cfg VIOLATION:NothingInherited                 plain  always
Device                Device_broken_reuse_at_once.cfg      VIOLATION:ReuseAfterQuiet                  plain  always
Device                Device_broken_reuse_expiry.cfg       VIOLATION:ReuseAfterQuiet                  plain  always
Device                Device_broken_reuse_native.cfg       VIOLATION:ReuseAfterQuiet                  plain  always
Device                Device_broken_reuse_signal.cfg       VIOLATION:ReuseAfterQuiet                  plain  always
Device                Device_broken_span_over_reset.cfg    VIOLATION:LentIsOpen                       plain  always
Device                Device_broken_turn_at_opening.cfg    VIOLATION:TurnIsAccepted                   plain  always
Device                Device_broken_unit_freed_at_timeout.cfg VIOLATION:OnlyTheTurnActs                  plain  always
DeviceRuns            DeviceRuns_callback_kept.cfg         VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_ends_at_work.cfg          VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_ends_beside.cfg           VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_ends_in_a_call.cfg        VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_ends_in_nested.cfg        VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_ends_twice.cfg            VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_given_up.cfg              VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_late_report.cfg           VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_old_work_first.cfg        VIOLATION:Unfinished                       scenario always
DeviceRuns            DeviceRuns_broken_accepted_early.cfg VIOLATION:OutcomeIsOwn                     fault  always
Watch                 Watch.cfg                            PASS                                       plain  always
Watch                 Watch_attempts.cfg                   PASS                                       plain  always
Watch                 Watch_rests.cfg                      PASS                                       plain  always
Watch                 Watch_send.cfg                       PASS                                       plain  always
Watch                 Watch_broken_bell_cleared_after_run.cfg VIOLATION:Awake                            plain  always
Watch                 Watch_broken_cleared_after_look.cfg  VIOLATION:Told                             plain  always
Watch                 Watch_broken_cut_untold.cfg          VIOLATION:Told                             plain  always
Watch                 Watch_broken_flag_before_publication.cfg VIOLATION:Told                             plain  always
Watch                 Watch_broken_flag_counts.cfg         VIOLATION:Told                             plain  always
Watch                 Watch_broken_install_owes_nothing.cfg VIOLATION:Told                             plain  always
Watch                 Watch_broken_loss_not_input.cfg      VIOLATION:Told                             plain  always
Watch                 Watch_broken_more_untold.cfg         VIOLATION:Told                             plain  always
Watch                 Watch_broken_owes_what_remains.cfg   LIVENESS:ComesToRest                       plain  always
Watch                 Watch_broken_told_after_busy_only.cfg VIOLATION:Told                             plain  always
WatchRuns             WatchRuns_merged_then_loss.cfg       VIOLATION:Unfinished                       scenario always
WatchRuns             WatchRuns_room_grows.cfg             VIOLATION:Unfinished                       scenario always
WatchRuns             WatchRuns_signal_between.cfg         VIOLATION:Unfinished                       scenario always
Loader                Loader.cfg                           PASS                                       plain    always
Loader                Loader_deep.cfg                      PASS                                       plain    deep
Loader                Loader_progress.cfg                  PASS                                       plain    always
Loader                Loader_progress_deep.cfg             PASS                                       plain    deep
Loader                Loader_progress_prints.cfg           PASS                                       plain    always
Loader                Loader_ends.cfg                      PASS                                       plain    always
Loader                Loader_peer.cfg                      PASS                                       plain    always
Loader                Loader_broken_normal_writes.cfg      VIOLATION:NoWriteBesideEngine              plain    always
Loader                Loader_broken_header_first.cfg       VIOLATION:Whole                            plain    always
Loader                Loader_broken_stop_unsigned.cfg      VIOLATION:StaysStopped                     plain    always
Loader                Loader_broken_memory.cfg             VIOLATION:StaysStopped                     plain    always
Loader                Loader_broken_mark_any_reset.cfg     VIOLATION:ResetIsNormal                    plain    always
Loader                Loader_broken_answer_unsigned.cfg    VIOLATION:OwnAnswers                       plain    always
Loader                Loader_broken_end_uncounted.cfg      VIOLATION:Whole                            plain    always
Loader                Loader_broken_starts_at_begin.cfg    LIVENESS:EveryCommandEnds                  plain    always
Loader                Loader_broken_report_behind_prints.cfg LIVENESS:EveryCommandEnds                  plain    always
Loader                Loader_broken_result_unheard.cfg     LIVENESS:EveryCommandEnds                  plain    always
Loader                Loader_broken_deadline_renewed.cfg   LIVENESS:LoadModeEnds                      plain    always
EOF
)

# WHERE A RUN WRITES.  Everything a check produces -- its metadir, its private
# temp directory, its log -- goes under one work directory outside the source
# tree, removed when the run ends.  The logs are the part worth keeping: a
# counterexample is read from the log, and a run that deleted it would have to
# be repeated by hand to see why it failed.  So on exit the logs of this run
# are copied to LOG_DIR, also outside the tree, replacing those of the same
# checks from the run before.  Nothing but the PlusCal translation itself is
# ever written beside the models.
WORK="$(mktemp -d "$_tmp/smlmicro-tla.XXXXXX")"
save_logs() {
    ls "$WORK"/*.log >/dev/null 2>&1 || return 0
    mkdir -p "$LOG_DIR" 2>/dev/null && cp "$WORK"/*.log "$LOG_DIR"/ 2>/dev/null
}
trap 'save_logs || true; rm -rf "$WORK"' EXIT
# dash and FreeBSD sh run no EXIT trap when a signal ends the shell; leaving
# through exit runs it, so a run gtimeout stops still saves its logs.
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# ---------------------------------------------------------------------------
# EVERY .cfg IN THIS DIRECTORY IS IN THE TABLE ABOVE.
#
# The table is the battery.  A configuration file that is not in it is never
# checked, and a broken variant that is never checked proves nothing while the
# totals line goes on reporting a pass -- the suite's whole claim is that each
# variant FAILS on its targeted invariant, and one nobody ran has not failed on
# anything.  This is the direction a run cannot notice by itself: a row naming
# a file that is not there fails when TLC cannot open it, and a file no row
# names looks exactly like a suite that is complete.
#
# Checked against the WHOLE table rather than the filtered rows, so running a
# subset does not report every other model's configurations as orphans, and
# checked BEFORE anything runs, so the answer costs nothing when it is bad.
printf '%s\n' "$CHECKS" |
    awk 'NF && $1 !~ /^#/ { print $2 }' | sort -u > "$WORK/registered"
for f in ./*.cfg; do [ -f "$f" ] && printf '%s\n' "${f#./}"; done |
    sort -u > "$WORK/ondisk"
orphans=$(comm -13 "$WORK/registered" "$WORK/ondisk")
if [ -n "$orphans" ]; then
    echo "run.sh: .cfg files in $(pwd) that no row names, so nothing runs them:" >&2
    printf '%s\n' "$orphans" | sed 's/^/  /' >&2
    echo "run.sh: add a row to the table in this script, or delete the file." >&2
    exit 2
fi

# THE CLOCK AND THE HASH, as commands the worker script can call: each
# worker is a separate shell.  Both are Ruby, which the runner needs anyway,
# so no other tool's presence decides how a run is timed or keyed.  The clock
# has a fraction of a second: most rows cost one to two seconds, and whole
# seconds would understate the cheap bulk by a third or more.  The hash has no
# weak fallback: a key that can collide is a green nobody can account for.
export RUBY
cat > "$WORK/now_s.sh" <<'CLK'
#!/bin/sh
exec "$RUBY" -e 'printf "%.3f", Process.clock_gettime(Process::CLOCK_MONOTONIC)'
CLK
cat > "$WORK/hash.sh" <<'HASH'
#!/bin/sh
exec "$RUBY" -rdigest -e 'print Digest::SHA256.hexdigest($stdin.binmode.read)'
HASH
chmod +x "$WORK/now_s.sh" "$WORK/hash.sh"
RUN_START=$("$WORK/now_s.sh")

# The parts of every key that are the same for each row, hashed once: the tool
# (its banner, the jar's bytes, the JVM's version) and the JVM options that
# are keyed, including those the JVM reads from its environment.  The trace
# rows' extra part is the exporter's text and the Ruby that runs it.
if [ -n "$CACHE_DIR" ]; then
    JAR_SUM=$("$RUBY" -rdigest -e 'print Digest::SHA256.file(ARGV[0]).hexdigest' "$JAR")
    TOOL_KEY=$( { printf 'tool %s\njar %s\njvm %s\nenv %s\nenv %s\n' \
                    "$TOOL_ID" "$JAR_SUM" "$KEY_JVM" \
                    "${JAVA_TOOL_OPTIONS:-}" "${JDK_JAVA_OPTIONS:-}"
                java -version 2>&1; } | "$WORK/hash.sh")
    TRACE_KEY=$( { "$RUBY" -e 'puts RUBY_DESCRIPTION'; cat export_trace.rb; } |
        "$WORK/hash.sh")
else
    TOOL_KEY=""
    TRACE_KEY=""
fi

pass=0
fail=0
tool=0
cached=0
TIMES="$WORK/times"
: > "$TIMES"
: > "$WORK/cached_times"
printf '%-22s %-36s %-42s %-8s %s\n' \
    "MODULE" "CONFIG" "EXPECT" "RESULT" "TIME"
printf '%s\n' "------------------------------------------------------------------------------------------------------------"

# The rows this run will check, after the filter.  A `deep' row runs only
# when SPEC_DEEP is set (`make spec-deep'); the rows it leaves out are listed
# in $WORK/deep_skipped so the totals line can say that they did not run.  A
# row whose last column is neither `always' nor `deep' stops the run: a typo
# there would otherwise drop the row from every run without a word.
: > "$WORK/deep_skipped"
: > "$WORK/bad_when"
printf '%s\n' "$CHECKS" | while read -r module cfg expect kind when; do
    [ -z "${module:-}" ] && continue
    case "$module" in \#*) continue ;; esac
    case "${when:-}" in
        always) ;;
        deep) if [ -z "${SPEC_DEEP:-}" ]; then
                  printf '%s\n' "$cfg" >> "$WORK/deep_skipped"
                  continue
              fi ;;
        *) printf '%s %s\n' "$cfg" "${when:-}" >> "$WORK/bad_when"; continue ;;
    esac
    case "${kind:-}" in
        plain|pcal|scenario|fault|loop|owes) ;;
        *) printf '%s kind %s\n' "$cfg" "${kind:-}" >> "$WORK/bad_when"; continue ;;
    esac
    if [ -n "$FILTERS" ] &&
        ! printf '%s\n%s\n' "$module" "$cfg" | grep -qF "$FILTERS"; then
        continue
    fi
    printf '%s\t%s\t%s\t%s\n' "$module" "$cfg" "$expect" "${kind:-plain}"
done > "$WORK/rows"
if [ -s "$WORK/bad_when" ]; then
    echo "run.sh: rows whose kind or last column is not one the table allows:" >&2
    sed 's/^/  /' "$WORK/bad_when" >&2
    exit 2
fi

# ---------------------------------------------------------------------------
# Phase 1: regenerate every PlusCal translation, serially, BEFORE any check
# starts.
#
# So that an edited algorithm whose translation was not refreshed is caught
# here rather than silently checked against the stale one -- and so that no
# check ever reads a .tla while pcal.trans is rewriting it.  `pcal.trans'
# edits the file in place, which is safe when nothing else is reading it and
# a torn parse when something is; doing every translation before the first
# check is what makes that impossible rather than unlikely.  `-nocfg' leaves
# the hand-written .cfg alone.  The translation is deterministic, so this is
# a no-op on an up-to-date committed model.
#
# Each model is translated as a copy under $WORK and put back only when the
# translation changed it, by a rename from a uniquely named file beside it,
# which is atomic.  pcal.trans rewrites
# its file in place, so a run stopped mid-rewrite would otherwise leave a
# committed model cut short in the tree.
# ---------------------------------------------------------------------------
awk -F'\t' '$4 == "pcal" {print $1}' "$WORK/rows" | sort -u > "$WORK/pcal_modules"
: > "$WORK/pcal_failed"
mkdir -p "$WORK/pcal"
while read -r module; do
    [ -z "$module" ] && continue
    cp "$module.tla" "$WORK/pcal/$module.tla"
    if ! java -cp "$JAR" pcal.trans -nocfg "$WORK/pcal/$module.tla" \
            >"$WORK/${module}.pcal.log" 2>&1; then
        printf '%s\n' "$module" >> "$WORK/pcal_failed"
    elif ! cmp -s "$WORK/pcal/$module.tla" "$module.tla"; then
        # The staging name is unique, so two runs in one checkout never
        # write the same file; a model that cannot be put back fails.
        stage=
        if ! { stage=$(mktemp "./.$module.tla.XXXXXX") &&
               cp "$WORK/pcal/$module.tla" "$stage" &&
               chmod 644 "$stage" && mv "$stage" "$module.tla"; }; then
            [ -n "$stage" ] && rm -f "$stage"
            echo "error: could not put the translation back over $module.tla" \
                >> "$WORK/${module}.pcal.log"
            printf '%s\n' "$module" >> "$WORK/pcal_failed"
        fi
    fi
done < "$WORK/pcal_modules"

# ---------------------------------------------------------------------------
# Phase 2: run every check, JOBS at a time.
#
# Each writes its own verdict file; nothing is printed here, because output
# that interleaved by completion would put the rows in an order that changes
# run to run and cannot be diffed against a previous one.
# ---------------------------------------------------------------------------
cat > "$WORK/check_one.sh" <<'ONE'
#!/bin/sh
# $1 module  $2 cfg  $3 expect  $4 kind  -- writes $WORK/res-<cfg>
set -eu
module="$1"; cfg="$2"; expect="$3"; kind="$4"
log="$WORK/${cfg}.log"
md="$WORK/md-${cfg}"
mkdir -p "$md"
tlc_args="$TLC_ARGS"
trace=""
case "$kind" in
	scenario|fault|loop|owes)
		tlc_args="$TRACE_TLC_ARGS"
		trace="$TRACE_DIR/${cfg%.cfg}.trace"
		# A row that fails leaves no trace of an earlier run behind.
		rm -f "$trace"
		;;
esac

# THE CACHE KEY: every input the verdict depends on (the comment above the
# table in run.sh lists them), hashed, each file behind its name and length.
#
# The modules a check reads are taken as every model of this directory, not
# as the ones its EXTENDS and INSTANCE lines appear to name: a guess at what
# TLC reads is a list that can be wrong, and an edit to a model another one
# reads must miss whichever model that is.  The price is that an edit to one
# model reruns the others.  The worker's own text is in the key too: it is
# what turns a log into a verdict, so a verdict an older reading produced (one
# that took a crashed run for a pass, say) does not outlive the change.
key_of() {
	{
		printf 'tool %s\nexpect %s\nkind %s\ntlc %s\n' \
		    "$TOOL_KEY" "$expect" "$kind" "$tlc_args"
		[ -z "$trace" ] || printf 'export %s\n' "$TRACE_KEY"
		for _f in "$0" "$cfg" ./*.tla; do
			printf 'file %s %s\n' "${_f##*/}" "$(wc -c < "$_f" | tr -d ' ')"
			cat "$_f"
		done
	} | "$WORK/hash.sh"
}
cache_key=""
[ -z "${CACHE_DIR:-}" ] || cache_key=$(key_of)

# A trace reaches TRACE_DIR, which other runs may share, only as a whole file
# under a name of its own, renamed over the target.
publish_trace() {
	mkdir -p "$TRACE_DIR" &&
	    _part=$(mktemp "$TRACE_DIR/.${cfg%.cfg}.XXXXXX") &&
	    if cp "$1" "$_part" && mv "$_part" "$trace"; then :; else
		rm -f "$_part"
		false
	    fi
}

# A HIT.  An entry is one file: the seconds the check took when it ran, on
# its first line, and for a trace row the trace after it, which is written
# where an uncached run would write it.  An entry that does not read back
# whole is a miss, never a pass.  A cached row writes a one-line log, so the
# log a reader finds beside it is not an older run's.
if [ -n "$cache_key" ] && [ -f "$CACHE_DIR/$cache_key" ]; then
	hit_secs=$(sed -n 1p "$CACHE_DIR/$cache_key" 2>/dev/null) || hit_secs=
	case "$hit_secs" in
	''|*[!0-9.]*) hit_secs="" ;;
	esac
	if [ -n "$hit_secs" ] && [ -n "$trace" ]; then
		if ! { sed 1d "$CACHE_DIR/$cache_key" > "$md/trace" &&
		       [ -s "$md/trace" ] && publish_trace "$md/trace"; }; then
			hit_secs=""
		fi
	fi
	if [ -n "$hit_secs" ]; then
		printf 'cached: not checked by this run (key %s, %ss when checked)\n' \
		    "$cache_key" "$hit_secs" > "$log"
		printf '1\t%s\tcached\n' "$hit_secs" > "$WORK/res-$cfg"
		printf '  [cached] %s\n' "$cfg" >&2
		exit 0
	fi
fi

# A TEMP DIRECTORY OF ITS OWN, per check.
#
# TLC extracts the standard modules -- Naturals, Sequences, FiniteSets --
# into java.io.tmpdir and parses them from there.  Two TLCs sharing one
# temp directory therefore write and read the same files at the same time,
# and the loser parses a half-written module: it dies with a
# NullPointerException a fraction of a second in, which reads exactly like
# a model that failed and is nothing of the kind.  A private directory per
# check makes the collision unreachable rather than unlikely -- and it
# covers a second suite running beside this one, which is how the same
# failure appeared before anything here ran in parallel at all.
mkdir -p "$md/tmp"
start=$("$WORK/now_s.sh")
# shellcheck disable=SC2086 # the flag strings split into words on purpose
java $JVM_ARGS -Djava.io.tmpdir="$md/tmp" -cp "$JAR" tlc2.TLC \
    $tlc_args -metadir "$md" -config "$cfg" "$module.tla" >"$log" 2>&1 || true
end=$("$WORK/now_s.sh")
secs=$(awk -v a="$start" -v b="$end" 'BEGIN{printf "%.1f", b-a}')

ok=0
detail=""
case "$expect" in
    PASS)
        if grep -qF "No error has been found" "$log"; then
            ok=1
        else
            detail=$(grep -E 'Error|Exception|violated' "$log" | head -1)
        fi
        ;;
    VIOLATION:*)
        inv="${expect#VIOLATION:}"
        if grep -qF "Invariant $inv is violated" "$log"; then
            ok=1
        else
            # Wrong invariant, a clean pass, or a tool/parse error -- all FAIL.
            detail=$(grep -E 'Invariant .* is violated|No error has been found|Error|Exception' "$log" | head -1)
        fi
        ;;
    LIVENESS:*)
        # A VIOLATED TEMPORAL PROPERTY, by name.
        #
        # The expectation is SPECIFIC, for the same reason as above -- a
        # broken config that fails on some other property proves nothing about
        # the one it was written for.  TLC names the property it found
        # violated ("Temporal property <P> was violated."), and only that
        # line matches; its unnamed report ("Temporal properties were
        # violated") attributes nothing and fails the row.  The config must
        # also list the expected property as its ONLY PROPERTY, so that each
        # broken or witness config is about one property and the search
        # spends nothing on others; a config that lists none, another, or
        # several fails here whatever TLC said.  An invariant violated on the
        # way is a different report and does not match.
        prop="${expect#LIVENESS:}"
        listed=$(awk '
            BEGIN {
                n = split("CONSTANT CONSTANTS INIT NEXT SPECIFICATION " \
                    "INVARIANT INVARIANTS PROPERTY PROPERTIES SYMMETRY " \
                    "CONSTRAINT CONSTRAINTS ACTION_CONSTRAINT " \
                    "ACTION_CONSTRAINTS VIEW CHECK_DEADLOCK POSTCONDITION " \
                    "ALIAS", k, " ")
                for (i = 1; i <= n; i++) kw[k[i]] = 1
            }
            {
                sub(/\\\*.*/, "")
                for (i = 1; i <= NF; i++) {
                    if ($i in kw)
                        inprop = ($i == "PROPERTY" || $i == "PROPERTIES")
                    else if (inprop)
                        out = out (out == "" ? "" : " ") $i
                }
            }
            END { print out }' "$cfg" 2>/dev/null) || listed=
        if [ "$listed" != "$prop" ]; then
            detail="$cfg must list $prop as its only PROPERTY (it lists: ${listed:-none})"
        elif grep -qF "Temporal property $prop was violated." "$log"; then
            ok=1
        else
            # Another or no property named, an invariant instead, a clean
            # pass, or a tool/parse error -- all FAIL.
            detail=$(grep -E 'Temporal propert|Invariant .* is violated|No error has been found|Error|Exception' "$log" | head -1)
        fi
        ;;
    *)
        detail="unknown expectation '$expect'"
        ;;
esac

# A FAULT IN THE TOOL IS NOT A VERDICT.
#
# TLC reports an exception it did not expect as "TLC threw an unexpected
# exception" and stops where it is.  That can come AFTER the line a row
# matches: TLC reports a violated temporal property, then rebuilds the
# counterexample, and a fault there leaves a row that matched with no
# counterexample to show (releases before 1.8.0 died so on a race, upstream
# issue #597, which the version floor above keeps out).  The same message also
# covers an error in a model that TLC could not handle, which a rerun
# repeats.  Either way the run reached no verdict it could show, so the row is
# neither a pass (it would be cached as one) nor a FAIL of the model: it is
# TOOL, reported apart and failing the run all the same, and its log says
# which it was.
if grep -qF "TLC threw an unexpected exception" "$log"; then
	ok=tool
	detail="TLC internal exception, no verdict (read the log): $(grep -F \
	    -A1 'The exception was a' "$log" | tr -d '\n' | cut -c1-160)"
fi
# The trace is exported into this check's own directory first: the store
# below files that private copy, never the shared TRACE_DIR, which another
# run could have written in the meantime.
if [ "$ok" = 1 ] && [ -n "$trace" ]; then
	if ! { "$RUBY" export_trace.rb "$log" "$kind" "$md/trace" 2>>"$log" &&
	       publish_trace "$md/trace"; }; then
		ok=0
		detail="no trace exported (see the end of the log)"
	fi
fi
printf '%s\t%s\t%s\n' "$ok" "$secs" "$detail" > "$WORK/res-$cfg"

# THE STORE, only for a met expectation, and only if the inputs read now
# still hash to the key computed before TLC ran: a model edited while its
# check ran is not filed under text TLC never read.  The entry is written
# beside the cache under a name of its own and renamed into place, so it
# appears whole or not at all, and any step that fails stops the store.  A
# store that fails leaves the row uncached; the verdict of this run stands.
store() {
	_tmp=$(mktemp "$CACHE_DIR/.part.XXXXXX") || return 1
	if { printf '%s\n' "$secs" &&
	     { [ -z "$trace" ] || cat "$md/trace"; }; } > "$_tmp" &&
	   mv "$_tmp" "$CACHE_DIR/$cache_key"; then
		return 0
	fi
	rm -f "$_tmp"
	return 1
}
if [ "$ok" = 1 ] && [ -n "$cache_key" ] && [ "$(key_of)" = "$cache_key" ]; then
	store 2>/dev/null || true
fi

# PROGRESS ON STDERR, as each check lands.
#
# The table on stdout is printed at the end and in CHECKS order, so two runs
# can be diffed against each other -- but that leaves a suite whose slowest
# check runs for minutes saying nothing at all while it does.
# The two go to different streams rather than one being sacrificed: a caller
# redirecting stdout to a file still watches progress on the terminal.
if [ "$ok" = 1 ]; then
	printf '  [%4ss] %s\n' "$secs" "$cfg" >&2
elif [ "$ok" = tool ]; then
	printf '  [%4ss] %s  <-- TOOL FAULT\n' "$secs" "$cfg" >&2
else
	printf '  [%4ss] %s  <-- FAIL\n' "$secs" "$cfg" >&2
fi
ONE
chmod +x "$WORK/check_one.sh"

export WORK JAR JVM_ARGS TLC_ARGS TRACE_TLC_ARGS CACHE_DIR TOOL_KEY TRACE_KEY \
    TRACE_DIR RUBY

awk -F'\t' '{printf "%s\n%s\n%s\n%s\n", $1, $2, $3, $4}' "$WORK/rows" |
    xargs -P "$JOBS" -n 4 "$WORK/check_one.sh" || true

# ---------------------------------------------------------------------------
# Phase 3: report, in the order the CHECKS table lists.
# ---------------------------------------------------------------------------
while IFS='	' read -r module cfg expect kind; do
    [ -z "${module:-}" ] && continue
    if [ "$kind" = "pcal" ] && grep -qxF "$module" "$WORK/pcal_failed" 2>/dev/null
    then
        printf '%-22s %-36s %-42s %-8s\n' \
            "$module" "(translate)" "pcal.trans" "FAIL"
        printf '    -> %s\n' \
            "$(grep -iE 'error|unrecoverable' "$WORK/${module}.pcal.log" | head -1)"
        fail=$((fail + 1))
        continue
    fi
    if [ ! -f "$WORK/res-$cfg" ]; then
        printf '%-22s %-36s %-42s %-8s\n' "$module" "$cfg" "$expect" "NORESULT"
        fail=$((fail + 1))
        continue
    fi
    IFS='	' read -r ok row_secs detail < "$WORK/res-$cfg" || true
    if [ "$detail" = cached ]; then
        # The time is the earlier run's, marked so: this run checked nothing.
        printf '%-22s %-36s %-42s %-8s (%ss earlier)\n' \
            "$module" "$cfg" "$expect" "CACHED" "$row_secs"
        printf '%s\n' "$row_secs" >> "$WORK/cached_times"
        cached=$((cached + 1))
        continue
    fi
    printf '%s %s %s\n' "$row_secs" "$module" "$cfg" >> "$TIMES"
    if [ "$ok" = 1 ]; then
        printf '%-22s %-36s %-42s %-8s %ss\n' \
            "$module" "$cfg" "$expect" "PASS" "$row_secs"
        pass=$((pass + 1))
    elif [ "$ok" = tool ]; then
        printf '%-22s %-36s %-42s %-8s %ss\n' \
            "$module" "$cfg" "$expect" "TOOL" "$row_secs"
        printf '    -> %s\n' "$detail"
        tool=$((tool + 1))
    else
        printf '%-22s %-36s %-42s %-8s %ss\n' \
            "$module" "$cfg" "$expect" "FAIL" "$row_secs"
        [ -n "$detail" ] && printf '    -> %s\n' "$detail"
        fail=$((fail + 1))
    fi
done < "$WORK/rows"
RUN_END=$("$WORK/now_s.sh")

# THE TOTALS keep what this run checked apart from what it carried over: a
# cached row is reported as cached, never counted as a pass of this run.
printf '%s\n' "------------------------------------------------------------------------------------------------------------"
printf 'Total: %d passed, %d cached, %d failed' "$pass" "$cached" "$fail"
if [ "$tool" -gt 0 ]; then
    printf ', %d tool faults (TLC threw an exception: no verdict; see the log)' "$tool"
fi
printf '\n'
if [ -s "$WORK/deep_skipped" ]; then
    printf 'Not run: %d deep rows (SPEC_DEEP=1, or make spec-deep, runs them)\n' \
        "$(wc -l < "$WORK/deep_skipped" | tr -d ' ')"
fi
if [ -n "$CACHE_DIR" ]; then
    printf 'Cache: %s (TLA_NO_CACHE=1 checks every row)\n' "$CACHE_DIR"
else
    printf 'Cache: off; every row was checked by this run\n'
fi

# WHERE THE TIME WENT.  The suite's cost is concentrated, not spread: without
# this it takes a separate investigation to learn which models are worth
# tuning and which are already free, and "the suite is slow" is not an
# actionable fact.  Printed every run, because a model that becomes expensive
# should be visible in the run that made it so rather than the one that
# finally provoked the question.  Only the rows this run checked are timed
# here; the cached rows' earlier times are summed apart.
if [ -s "$TIMES" ]; then
    printf '\n%s\n' "TLC time by check, rows checked by this run (slowest 15, and totals by module):"
    sort -rn "$TIMES" | head -15 |
        awk '{printf "  %8.1fs  %-22s %s\n", $1, $2, $3}'
    printf '\n%s\n' "  by module:"
    awk '{t[$2]+=$1; n[$2]++}
         END{for (m in t) printf "  %8.1fs  %-22s (%d checks)\n", t[m], m, n[m]}' \
        "$TIMES" | sort -rn | head -12
    awk '{t+=$1} END{printf "\n  %8.1fs  TOTAL model checking by this run\n", t}' "$TIMES"
fi
if [ -s "$WORK/cached_times" ]; then
    awk '{t+=$1; n++} END{printf "  %8.1fs  carried over: %d cached rows took this when checked\n", t, n}' \
        "$WORK/cached_times"
fi
awk -v a="$RUN_START" -v b="$RUN_END" -v j="$JOBS" \
    'BEGIN{printf "  %8.1fs  wall time of this run (%d checks at a time)\n", b-a, j}'

# Said last, where a reader who just saw a FAIL is looking.  Cached rows ran
# nothing, so they have no log from this run.
printf '\nLogs of this run: %s/<config>.log\n' "$LOG_DIR"
if grep -qE '	(scenario|fault|loop|owes)$' "$WORK/rows"; then
    printf 'Traces of this run: %s/<config>.trace\n' "$TRACE_DIR"
fi

[ "$fail" -eq 0 ] && [ "$tool" -eq 0 ] || exit 1
