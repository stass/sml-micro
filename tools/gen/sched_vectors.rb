#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The scheduler vectors: for each case of spec/sched that runs processes
# (every case file, and the cap sweep), its configuration and every state its model
# reaches, as a C header of test data for the runtime's scheduler test.
#
#   ruby tools/gen/sched_vectors.rb DIR   smlm_sched_vectors.h
#
# DIR is owned as gen.rb owns its directories. The specification is the
# oracle: the generator computes no state. It projects the rows of `reach`
# onto the columns the scheduler keeps (the books, the ready masks, the
# cursors, the worker and the credit) and onto the ghosts the test's
# processes can keep themselves: `l`, the slot of each app's last unit, `q`,
# the period cap less what the turns of the period spent, and `ex`, what a
# turn of an earlier period spent in this one. They tie the books to the
# units and periods that happened. The other ghosts, the hand-out position,
# the asked cost and the phase `:end`, which falls inside a step of the
# scheduler's loop, are dropped. App 0 is the case's `boot` app, the first
# in the ring.

$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require "strata"
require_relative "gen"

module Gen
  module SchedVectors
    module_function

    ROOT = File.expand_path("../..", __dir__)
    SPEC = File.join(ROOT, "spec/sched/sched.dl")
    LIMITS = Strata::Limits.new(rows: 100_000, steps: 20_000_000)

    CASES_DIR = File.join(ROOT, "spec/sched/cases")

    # The events the test's host schedules; a case that allows another, or
    # runs in single-step mode only, is refused rather than replayed without
    # it (the test runs every case in both modes).
    EVENTS = %i[cutoff period kill].freeze

    # The cap sweep, as spec/sched's test states it: cap_sweep with each cap
    # from MAXSTEP to MAXSTEP + 16 on its app :a, one case each.
    SWEEP = "cap_sweep"
    SWEEP_SPAN = 16

    PHASES = { pick: 0, run: 1, host: 2 }.freeze
    COLUMNS = %i[dx ax mx kx lx qx dy ay my ky ly qy px cr ex].freeze
    MAX_COSTS = 4
    # The test keeps one word of ready bits and per-slot arrays this long.
    MAX_SLOTS = 3

    def database(program, name)
      program.database(files: [File.join(CASES_DIR, "#{name}.dl")])
    end

    # Each case's name and its model, the sweep's caps last. A case with
    # no process (halt_20_slots) has nothing to run.
    def models(program)
      names = Dir.glob("*.dl", base: CASES_DIR).map { File.basename(_1, ".dl") }
      cases = (names.sort - [SWEEP]).map do |name|
        [name, database(program, name).check!(limits: LIMITS)]
      end
      cases.select { |_, m| m.rows(:app).any? { _1.procs.positive? } } + sweep(program)
    end

    def sweep(program)
      base = database(program, SWEEP)
      base = base.without(base.fetch(:cap, app: :a))
      maxstep = base.fetch(:maxstep).fuel
      (maxstep..maxstep + SWEEP_SPAN).map do |cap|
        ["#{SWEEP}_#{cap}",
         base.with(text: "cap(app: :a, fuel: #{cap}).").check!(limits: LIMITS)]
      end
    end

    # The configuration of one case, as a C initializer.
    def config(name, m)
      boot = m.rows(:boot).first.app
      apps = m.rows(:app).sort_by { _1.id == boot ? 0 : 1 }
      raise Error, "#{name}: not two apps" unless apps.size == 2

      allow = m.rows(:allow).map(&:event)
      raise Error, "#{name}: allows #{allow - EVENTS}" unless (allow - EVENTS).empty?
      raise Error, "#{name}: states a mode" if m.rows(:stepping).any?

      cut_at = m.rows(:cut_at).first&.credit || 0
      app_text = apps.map { app_config(name, m, _1) }.join(",\n")
      [apps.map(&:id),
       "\t\t.name = \"#{name}\",\n" \
       "\t\t.quantum = #{one(m, :quantum)}, .maxstep = #{one(m, :maxstep)}, " \
       ".poll = #{one(m, :poll)},\n" \
       "\t\t.cutoffs = #{allow.include?(:cutoff)}, .cut_at = #{cut_at}, " \
       ".periods = #{allow.include?(:period)}, " \
       ".kills = #{allow.include?(:kill)},\n" \
       "\t\t.apps = {\n#{app_text}\n\t\t},\n"]
    end

    def one(m, relation) = m.rows(relation).first.fuel

    def app_config(name, m, app)
      costs = m.rows(:step_cost).select { _1.app == app.id }.map(&:fuel).sort
      raise Error, "#{name}: more than #{MAX_COSTS} costs" if costs.size > MAX_COSTS
      raise Error, "#{name}: more than #{MAX_SLOTS} processes" if app.procs > MAX_SLOTS

      cap = m.rows(:cap).find { _1.app == app.id }&.fuel || 0
      collect = m.rows(:collecting).find { _1.app == app.id }
      flag = ->(rel) { m.rows(rel).any? { _1.app == app.id } }
      "\t\t\t{ .weight = #{app.weight}, .procs = #{app.procs}, .cap = #{cap},\n" \
        "\t\t\t  .costs = { #{costs.join(', ')} }, .cost_count = #{costs.size},\n" \
        "\t\t\t  .collect_fuel = #{collect&.fuel || 0}, " \
        ".collect_cost = #{collect&.cost || 0},\n" \
        "\t\t\t  .blocks = #{flag.(:blocks)}, .yields = #{flag.(:yields)}, " \
        ".wakes = #{flag.(:wakes)} }"
    end

    # Every reachable state but those of `:end`, projected, with the app
    # `me` as its index; sorted, so the test can search them.
    def states(m, ids)
      m.rows(:reach).filter_map do |r|
        next unless PHASES.key?(r.ph)

        values = COLUMNS.map { r.public_send(_1) }
        raise Error, "negative value in #{r}" if values.any?(&:negative?)

        [PHASES[r.ph], ids.index(r.me), *values]
      end.uniq.sort
    end

    def render
      program = Strata.program(files: [SPEC])
      cases = models(program).map do |name, m|
        ids, text = config(name, m)
        [name, text, states(m, ids)]
      end
      { "smlm_sched_vectors.h" => header(cases) }
    end

    def header(cases)
      tables = cases.map do |name, _, rows|
        body = rows.map { "\t{ #{_1.join(', ')} }," }.join("\n")
        "static const smlm_sched_state_t smlm_sched_states_#{name}[] = {\n#{body}\n};\n"
      end
      entries = cases.map do |name, text, rows|
        "\t{\n#{text}\t\t.states = smlm_sched_states_#{name},\n" \
          "\t\t.state_count = #{rows.size},\n\t},\n"
      end
      [PREAMBLE, *tables,
       "static const smlm_sched_case_t smlm_sched_cases[] = {\n#{entries.join}};\n",
       "#endif /* !SMLM_SCHED_VECTORS_H */\n"].join("\n")
    end

    PREAMBLE = <<~C
      /*
       * Generated by tools/gen/sched_vectors.rb from spec/sched.  Do not edit.
       *
       * Each case of spec/sched that runs processes: its configuration and the
       * states its model reaches, projected on the scheduler's own state and
       * sorted by every column in order.
       */

      #ifndef SMLM_SCHED_VECTORS_H
      #define\tSMLM_SCHED_VECTORS_H

      #include <stdbool.h>
      #include <stddef.h>
      #include <stdint.h>

      #define\tSMLM_SCHED_CASE_COSTS\t#{MAX_COSTS}
      #define\tSMLM_SCHED_CASE_SLOTS\t#{MAX_SLOTS}

      /* The phases of spec/sched that the test samples. */
      enum {
      \tSMLM_SCHED_PICK = #{PHASES[:pick]},\t/* no turn in flight */
      \tSMLM_SCHED_RUN = #{PHASES[:run]},\t/* a turn in flight, between calls */
      \tSMLM_SCHED_HOST = #{PHASES[:host]},\t/* returned; cr > 0 is a saved turn */
      };

      /* Their names in spec/sched, by number. */
      static const char *const smlm_sched_phase_names[] = {
      #{PHASES.map { "\t[#{_2}] = \"#{_1}\"," }.join("\n")}
      };

      /*
       * A state: the phase, the app `me` (the owner of the turn, else the app
       * at the ring cursor), then for `me` and the other app the deficit, the
       * allowance (Q when it has no cap), the ready mask, the cursor, the slot
       * of its last unit (the model's ghost `l`; its last slot before any) and
       * the ghost `q`; then the worker and the credit of the turn and its ghost
       * `ex` (all 0 when there is none).
       */
      typedef struct {
      \tuint32_t\tph, me;
      \tuint32_t\tdx, ax, mx, kx, lx, qx;
      \tuint32_t\tdy, ay, my, ky, ly, qy;
      \tuint32_t\tpx, cr, ex;
      } smlm_sched_state_t;

      /*
       * An app of a case: cap 0 is none.  The first collect_fuel units it
       * spends in each round are collector steps of collect_cost each.
       */
      typedef struct {
      \tuint32_t\tweight, procs, cap;
      \tuint32_t\tcosts[SMLM_SCHED_CASE_COSTS];
      \tuint32_t\tcost_count;
      \tuint32_t\tcollect_fuel, collect_cost;
      \tbool\t\tblocks, yields, wakes;
      } smlm_sched_case_app_t;

      /*
       * A case: cut_at 0 lets the host cut a turn at any credit; kills lets
       * it end the worker of a saved turn, which changes its pending unit.
       */
      typedef struct {
      \tconst char\t\t\t*name;
      \tuint32_t\t\t\t quantum, maxstep, poll;
      \tbool\t\t\t\t cutoffs, periods, kills;
      \tuint32_t\t\t\t cut_at;
      \tsmlm_sched_case_app_t\t\t apps[2];
      \tconst smlm_sched_state_t\t*states;
      \tsize_t\t\t\t\t state_count;
      } smlm_sched_case_t;
    C

    def main(argv, err:)
      unless argv.size == 1
        err.puts "usage: sched_vectors.rb DIR"
        return 2
      end

      Gen.write(argv.first, render)
      0
    rescue Strata::Rejected => e
      e.findings.each { err.puts(_1) }
      1
    rescue Error, Strata::Error, SystemCallError => e
      err.puts "sched_vectors.rb: #{e.message}"
      1
    end
  end
end

exit Gen::SchedVectors.main(ARGV, err: $stderr) if $PROGRAM_NAME == __FILE__
