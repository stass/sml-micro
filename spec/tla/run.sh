#!/usr/bin/env bash
#
# run.sh -- the SMLMicro TLA+ model-check runner.
#
# Adapted from the runner of the owner's OpenBDB project; the machinery is the
# same, the table of checks is this project's.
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
# Requirements: a JVM and the TLA+ tools jar (tla2tools.jar), release 1.8.0 or
# later (plan section 2 gives the reason, the URL and the SHA-256).  Point at
# the jar with $TLA_TOOLS_JAR; the default is the macOS Toolbox install path.
#
# Usage:
#   ./run.sh                 # check every model
#   ./run.sh RunnerSmoke     # check only rows whose module or config file name
#                            # contains a filter; several filters select any
#   SPEC_DEEP=1 ./run.sh     # also the rows marked `deep' (make spec-deep)
#
set -u

JAR="${TLA_TOOLS_JAR:-/Applications/TLA+ Toolbox.app/Contents/Eclipse/tla2tools.jar}"
FILTERS="$(printf '%s\n' "$@")"  # one per line: grep -F matches any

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
_ncpu=$( (getconf _NPROCESSORS_ONLN || sysctl -n hw.ncpu || nproc) 2>/dev/null )
case "$_ncpu" in ''|*[!0-9]*) _ncpu=4 ;; esac
JOBS="${TLA_JOBS:-$(( _ncpu / 8 ))}"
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
JVM_MEM="${TLA_JVM_MEM:--XX:MaxRAMPercentage=$(( 60 / JOBS ))}"
JVM_ARGS="$JVM_MEM -XX:+UseParallelGC"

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
# the counterexample must be the same on every run and host (CLAUDE.md,
# determinism).  Three things TLC leaves to chance decide it, and each is
# pinned here: worker scheduling (one worker), the fingerprint polynomial TLC
# draws at random on each run, which orders the liveness search (`-fp'), and
# the moments TLC checks liveness during the search, which depend on elapsed
# time (`-lncheck final': once, after the state space is complete).  The
# polynomial index is arbitrary; changing it changes every exported loop.
TRACE_TLC_ARGS="-deadlock -noTE -workers 1 -fp 7 -lncheck final -cleanup"

if ! command -v java >/dev/null 2>&1; then
    echo "ERROR: 'java' not found on PATH.  Install a JVM (e.g. 'brew install temurin')." >&2
    exit 2
fi
if [ ! -f "$JAR" ]; then
    echo "ERROR: TLA+ tools jar not found at: $JAR" >&2
    echo "       Set TLA_TOOLS_JAR to your tla2tools.jar path and re-run." >&2
    exit 2
fi

# THE TOOL'S IDENTITY, and its floor.  TLC's banner line names its version
# and source revision; it goes into the cache key below, so a
# verdict an older jar produced is never served for this one.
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
TOOL_ID=$(java -cp "$JAR" tlc2.TLC 2>&1 | grep -m1 '^TLC2 Version')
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

# Each row: "<Module> <config-file> <expectation> <kind>"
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
#           exported by export_trace.rb to TRACE_DIR/<config>.trace (README,
#           "Exported traces").  A trace row runs with TRACE_TLC_ARGS, so
#           that its counterexample is the same on every run, and is never
#           cached, so that every run writes its trace.
#
# WHAT DOES NOT NEED CHECKING AGAIN.
#
# A check's verdict is a function of exactly four things: the module text, the
# configuration text, the expectation this suite holds it to, and the tool and
# flags that run it.  Nothing else can change the answer -- TLC's exhaustive
# search over a finite space, for safety and for liveness alike, reaches the
# same verdict every time, and the verdict does not depend on the machine or on
# how long it took.  So a check whose inputs are byte-identical to one that
# already met its expectation has nothing left to learn, and the ordinary case
# -- editing one model and re-running the suite -- otherwise spends nearly all
# its time re-proving models nobody touched.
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
# THIS tree, and the summary never lets it read as a claim about this one.
# Relative to HERE, which is where the cd above already put us.  Deriving it
# from `$0' a second time would re-apply a path that has already been walked:
# invoked as `sh spec/tla/run.sh' from the top the cache lands in
# spec/tla/spec/tla/.cache, outside the one .gitignore entry written for it
# and unreachable from a run started inside this directory, so the two
# invocations silently keep separate caches.
CACHE_DIR="${TLA_CACHE_DIR:-.cache}"
if [ -n "${TLA_NO_CACHE:-}" ]; then
    CACHE_DIR=""
elif ! mkdir -p "$CACHE_DIR" 2>/dev/null; then
    CACHE_DIR=""
fi

CHECKS=$(cat <<'EOF'
RunnerSmoke           RunnerSmoke.cfg                      PASS                                       plain  always
RunnerSmoke           RunnerSmoke_broken_bound.cfg         VIOLATION:Bounded                          plain  always
RunnerSmoke           RunnerSmoke_broken_fairness.cfg      LIVENESS:ReachesMax                        plain  always
RunnerSmokePcal       RunnerSmokePcal.cfg                  PASS                                       pcal   always
Sched                 Sched.cfg                            PASS                                       plain  deep
Sched                 Sched_step.cfg                       PASS                                       plain  deep
Sched                 Sched_scopes.cfg                     PASS                                       plain  deep
Sched                 Sched_turns.cfg                      PASS                                       plain  always
Sched                 Sched_turns_step.cfg                 PASS                                       plain  always
Sched                 Sched_scopes_small.cfg               PASS                                       plain  always
Sched                 Sched_host.cfg                       PASS                                       plain  always
Sched                 Sched_grants.cfg                     PASS                                       plain  always
Sched                 Sched_grants_svccap.cfg              PASS                                       plain  always
Sched                 Sched_deadline.cfg                   PASS                                       plain  always
Sched                 Sched_alarm.cfg                      PASS                                       plain  always
Sched                 Sched_progress.cfg                   PASS                                       plain  deep
Sched                 Sched_broken_keep_fragment.cfg       VIOLATION:Conservation                     plain  always
Sched                 Sched_broken_grant_fits.cfg          VIOLATION:FragmentBound                    plain  always
Sched                 Sched_broken_observe_every_end.cfg   VIOLATION:ObserveAfterUnit                 plain  always
Sched                 Sched_broken_credit_only.cfg         VIOLATION:TurnEndCause                     plain  always
Sched                 Sched_broken_period_return.cfg       VIOLATION:PeriodCap                        plain  always
Sched                 Sched_broken_ack_at_entry.cfg        VIOLATION:StopWithinPoll                   plain  always
Sched                 Sched_broken_overdraw.cfg            VIOLATION:NoOverdraw                       plain  always
Sched                 Sched_broken_turn_first.cfg          VIOLATION:MandatoryFirst                   plain  always
Sched                 Sched_broken_hidden_cutoff.cfg       VIOLATION:ExpiredHolderNeverRuns           plain  always
Sched                 Sched_broken_halt_lazy.cfg           VIOLATION:HaltedNeverRuns                  plain  always
Sched                 Sched_broken_alarm_at_handout.cfg    VIOLATION:AlarmEarliest                    plain  always
Sched                 Sched_broken_zero_duration.cfg       VIOLATION:HandOutStraight                  plain  always
Sched                 Sched_slots.cfg                      PASS                                       plain  always
Sched                 Sched_sources.cfg                    PASS                                       plain  always
Sched                 Sched_broken_need_shortfall.cfg      VIOLATION:NeedExact                        plain  always
Sched                 Sched_broken_wake_no_period.cfg      VIOLATION:WakeAhead                        plain  always
Sched                 Sched_broken_mand_credit.cfg         VIOLATION:EveryUnitPaid                    plain  always
Sched                 Sched_broken_keep_queue.cfg          VIOLATION:MandatoryAnswers                 plain  always
Sched                 Sched_broken_quantum_short.cfg       VIOLATION:PollsApart                       plain  always
Sched                 Sched_broken_no_poll_cap.cfg         VIOLATION:PollDistance                     plain  always
Sched                 Sched_broken_keep_nofit.cfg          VIOLATION:Settled                          plain  always
Sched                 Sched_broken_pcur_stuck.cfg          VIOLATION:CursorPastLast                   plain  always
Sched                 Sched_broken_settle_observes.cfg     VIOLATION:OpportunityCommits               plain  always
Sched                 Sched_broken_remove_lazy.cfg         LIVENESS:LiveMarksRemoved                  plain  always
Sched                 Sched_broken_expire_lazy.cfg         LIVENESS:LiveExpiryReclaimed               plain  always
Sched                 Sched_broken_slot_passed_over.cfg    LIVENESS:LiveAppProgress                   plain  always
Sched                 Sched_broken_scur_stuck.cfg          LIVENESS:LiveSourceProgress                plain  always
Sched                 Sched_broken_keep_stop.cfg           VIOLATION:StopAnswers                      plain  always
Sched                 Sched_broken_poll_once.cfg           VIOLATION:StopWithinPoll                   plain  always
Sched                 Sched_churn.cfg                      PASS                                       plain  deep
Sched                 Sched_churn_mark.cfg                 PASS                                       plain  deep
Sched                 Sched_churn_small.cfg                PASS                                       plain  always
Sched                 Sched_cleanup.cfg                    PASS                                       plain  always
Sched                 Sched_witness_marks.cfg              LIVENESS:WitnessMarksRemoved               plain  deep
Sched                 Sched_witness_expiry.cfg             LIVENESS:WitnessExpiryReclaimed            plain  deep
Sched                 Sched_witness_app.cfg                LIVENESS:WitnessAppProgress                plain  always
Sched                 Sched_witness_source.cfg             LIVENESS:WitnessSourceProgress             plain  always
Sched                 Sched_witness_grants.cfg             VIOLATION:ScenarioGrants                   scenario always
Sched                 Sched_witness_deadline.cfg           VIOLATION:ScenarioExpiry                   scenario always
Sched                 Sched_witness_alarm.cfg              VIOLATION:ScenarioAlarmStop                scenario always
Sched                 Sched_broken_overdraw_deadline.cfg   VIOLATION:NoOverdraw                       fault  always
Sched                 Sched_broken_slot_passed_over_16.cfg LIVENESS:LiveAppProgress                   loop   always
Sched                 Sched_owes_short_grant.cfg           LIVENESS:OwedAppProgress                   owes   always
SchedPair             SchedPair.cfg                        PASS                                       plain  always
SchedPair             SchedPair_witness_reached.cfg        VIOLATION:PairReached                      plain  always
SchedPair             SchedPair_broken_credit_by_left.cfg  VIOLATION:SameSequence                     plain  always
SchedPair             SchedPair_broken_entry_acts.cfg      VIOLATION:SameAtSameSpend                  plain  always
EOF
)

# WHERE A RUN WRITES.  Everything a check produces -- its metadir, its private
# temp directory, its log -- goes under one work directory outside the source
# tree, removed when the run ends.  The logs are the part worth keeping: a
# counterexample is read from the log, and a run that deleted it would have to
# be repeated by hand to see why it failed.  So on exit the logs of this run
# are copied to LOG_DIR, also outside the tree, replacing those of the same
# checks from the run before.  Nothing but the verdict cache and the PlusCal
# translation itself is ever written beside the models.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/smlmicro-tla.XXXXXX")"
_tmp="${TMPDIR:-/tmp}"
LOG_DIR="${TLA_LOG_DIR:-${_tmp%/}/smlmicro-tla-logs}"
case "$LOG_DIR" in /*) ;; *) LOG_DIR="$(pwd)/$LOG_DIR" ;; esac
# The exported traces are build outputs: `make spec' puts them under the
# build tree, where the engine's tests read them.
TRACE_DIR="${TLA_TRACE_DIR:-${_tmp%/}/smlmicro-tla-traces}"
case "$TRACE_DIR" in /*) ;; *) TRACE_DIR="$(pwd)/$TRACE_DIR" ;; esac
RUBY="${RUBY:-ruby}"
save_logs() {
    ls "$WORK"/*.log >/dev/null 2>&1 || return 0
    mkdir -p "$LOG_DIR" 2>/dev/null && cp "$WORK"/*.log "$LOG_DIR"/ 2>/dev/null
}
trap 'save_logs; rm -rf "$WORK"' EXIT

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
ls ./*.cfg 2>/dev/null | sed 's|^\./||' | sort -u > "$WORK/ondisk"
orphans=$(comm -13 "$WORK/registered" "$WORK/ondisk")
if [ -n "$orphans" ]; then
    echo "run.sh: .cfg files in $(pwd) that no row names, so nothing runs them:" >&2
    printf '  %s\n' $orphans >&2
    echo "run.sh: add a row to the table in this script, or delete the file." >&2
    exit 2
fi

# A clock for the per-row times below, in seconds with a fraction.
#
# Whole seconds are not enough however long the suite runs: most rows cost
# between one and two seconds, so truncating them all to 1 understates the
# cheap bulk by a third or more -- and the by-module
# totals printed at the end, which are what a tuning decision would rest on,
# would be wrong in the flattering direction for exactly the models that make
# up the bulk.  bash 5 has EPOCHREALTIME; macOS ships bash 3.2, whose `date'
# has no sub-second format, so perl is the fallback (it is on every macOS and
# every Linux distribution).  Whole seconds are the last resort and say so.
if [ -n "${EPOCHREALTIME:-}" ]; then
    now_s() { printf '%s' "${EPOCHREALTIME/,/.}"; }
elif command -v perl >/dev/null 2>&1; then
    now_s() { perl -MTime::HiRes -e 'printf "%.3f", Time::HiRes::time()'; }
else
    echo "note: no sub-second clock (bash < 5, no perl); whole seconds" >&2
    now_s() { date +%s; }
fi

pass=0
fail=0
tool=0
cached=0
TIMES="$WORK/times"
: > "$TIMES"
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
        stage=$(mktemp "./.$module.tla.XXXXXX") &&
            cp "$WORK/pcal/$module.tla" "$stage" &&
            chmod 644 "$stage" && mv "$stage" "$module.tla" || {
            [ -n "${stage:-}" ] && rm -f "$stage"
            echo "error: could not put the translation back over $module.tla" \
                >> "$WORK/${module}.pcal.log"
            printf '%s\n' "$module" >> "$WORK/pcal_failed"
        }
        stage=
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
set -u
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

# THE CACHE KEY, and the one shape that must never be cached.
#
# A model that extends only the standard modules has its own text as its whole
# input.  One that extended a LOCAL module would have an input this key cannot
# see, and an edit there would leave a stale verdict standing.
# So the test is on the file rather than on a list of exceptions to remember:
# anything but standard names, or any INSTANCE at all, is never cached.
cache_key=""
if [ -n "${CACHE_DIR:-}" ]; then
	cacheable=yes
	grep -q "INSTANCE" "$module.tla" && cacheable=no
	for _n in $(grep '^EXTENDS' "$module.tla" | sed 's/^EXTENDS//' |
	    tr ',' ' '); do
		case "$_n" in
		Naturals|Integers|Reals|Sequences|FiniteSets|TLC|Bags) ;;
		*) cacheable=no ;;
		esac
	done
	[ -z "$trace" ] || cacheable=no
	if [ "$cacheable" = yes ]; then
		# This script's own text is in the key too: it is what turns a log
		# into a verdict, so a verdict an older reading produced (one that
		# took a crashed run for a pass, say) does not outlive the change.
		cache_key=$( { printf '%s\n%s\n%s\n' "$TOOL_ID" "$expect" \
		    "$JVM_ARGS $TLC_ARGS"
		    cat "$0" "$module.tla" "$cfg"; } | "$WORK/hash.sh" |
		    cut -d' ' -f1 )
	fi
fi
if [ -n "$cache_key" ] && [ -f "$CACHE_DIR/$cache_key" ]; then
	printf '1\t%s\tcached\n' "$(cat "$CACHE_DIR/$cache_key")" \
	    > "$WORK/res-$cfg"
	printf '  [cached] %s\n' "$cfg" >&2
	exit 0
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
java $JVM_ARGS -Djava.io.tmpdir="$md/tmp" -cp "$JAR" tlc2.TLC \
    $tlc_args -metadir "$md" -config "$cfg" "$module.tla" >"$log" 2>&1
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
            END { print out }' "$cfg" 2>/dev/null)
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
if [ "$ok" = 1 ] && [ -n "$trace" ]; then
	mkdir -p "$TRACE_DIR" &&
	    "$RUBY" export_trace.rb "$log" "$kind" "$trace.part" 2>>"$log" &&
	    mv "$trace.part" "$trace" || {
		rm -f "$trace.part"
		ok=0
		detail="no trace exported (see the end of the log)"
	}
fi
printf '%s\t%s\t%s\n' "$ok" "$secs" "$detail" > "$WORK/res-$cfg"
if [ "$ok" = 1 ] && [ -n "$cache_key" ]; then
	printf '%s' "$secs" > "$CACHE_DIR/$cache_key" 2>/dev/null || true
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

# A hasher, as a command, for the same reason as the clock below: the worker is
# a separate shell.  No weak fallback -- a key that can collide is a green
# nobody can account for -- so where neither tool exists the cache is simply
# off.
if command -v shasum >/dev/null 2>&1; then
    printf '#!/bin/sh\nexec shasum -a 256\n' > "$WORK/hash.sh"
elif command -v sha256sum >/dev/null 2>&1; then
    printf '#!/bin/sh\nexec sha256sum\n' > "$WORK/hash.sh"
else
    CACHE_DIR=""
    printf '#!/bin/sh\nexit 1\n' > "$WORK/hash.sh"
fi
chmod +x "$WORK/hash.sh"

# The clock, as a command the worker script can call.  A shell variable is no
# use here: each worker is a separate /bin/sh, so EPOCHREALTIME -- a bash
# builtin -- is not there to read.  Resolution matters for the same reason it
# does above: most checks cost one to two seconds.
if command -v perl >/dev/null 2>&1; then
    cat > "$WORK/now_s.sh" <<'CLK'
#!/bin/sh
perl -MTime::HiRes -e 'printf "%.3f", Time::HiRes::time()'
CLK
else
    cat > "$WORK/now_s.sh" <<'CLK'
#!/bin/sh
date +%s
CLK
fi
chmod +x "$WORK/now_s.sh"

export WORK JAR WORKERS JVM_ARGS TLC_ARGS TRACE_TLC_ARGS CACHE_DIR TOOL_ID TRACE_DIR RUBY

awk -F'\t' '{printf "%s\n%s\n%s\n%s\n", $1, $2, $3, $4}' "$WORK/rows" |
    xargs -P "$JOBS" -n 4 "$WORK/check_one.sh"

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
    IFS='	' read -r ok row_secs detail < "$WORK/res-$cfg"
    if [ "$detail" = cached ]; then
        printf '%-22s %-36s %-42s %-8s %ss\n' \
            "$module" "$cfg" "$expect" "CACHED" "$row_secs"
        pass=$((pass + 1))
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

printf '%s\n' "------------------------------------------------------------------------------------------------------------"
printf 'Total: %d passed, %d failed' "$pass" "$fail"
if [ "$tool" -gt 0 ]; then
    printf ', %d tool faults (TLC threw an exception: no verdict; see the log)' "$tool"
fi
if [ "$cached" -gt 0 ]; then
    printf '  (%d checked here, %d unchanged since a previous run)' \
        "$((pass - cached))" "$cached"
fi
printf '\n'
if [ -s "$WORK/deep_skipped" ]; then
    printf 'Not run: %d deep rows (SPEC_DEEP=1, or make spec-deep, runs them)\n' \
        "$(wc -l < "$WORK/deep_skipped" | tr -d ' ')"
fi

# WHERE THE TIME WENT.  The suite's cost is concentrated, not spread: without
# this it takes a separate investigation to learn which models are worth
# tuning and which are already free, and "the suite is slow" is not an
# actionable fact.  Printed every run, because a model that becomes expensive
# should be visible in the run that made it so rather than the one that
# finally provoked the question.
if [ -s "$TIMES" ]; then
    printf '\n%s\n' "Wall time by check (slowest 15, and totals by module):"
    sort -rn "$TIMES" | head -15 |
        awk '{printf "  %8.1fs  %-22s %s\n", $1, $2, $3}'
    printf '\n%s\n' "  by module:"
    awk '{t[$2]+=$1; n[$2]++}
         END{for (m in t) printf "  %8.1fs  %-22s (%d checks)\n", t[m], m, n[m]}' \
        "$TIMES" | sort -rn | head -12
    awk '{t+=$1} END{printf "\n  %8.1fs  TOTAL model checking\n", t}' "$TIMES"
fi

# Said last, where a reader who just saw a FAIL is looking.  Cached rows ran
# nothing, so they have no log from this run.
printf '\nLogs of this run: %s/<config>.log\n' "$LOG_DIR"
if grep -qE '	(scenario|fault|loop|owes)$' "$WORK/rows"; then
    printf 'Traces of this run: %s/<config>.trace\n' "$TRACE_DIR"
fi

[ "$fail" -eq 0 ] && [ "$tool" -eq 0 ] || exit 1
