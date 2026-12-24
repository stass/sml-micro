# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
#
# SPDX-License-Identifier: BSD-2-Clause

# The scheduler model's exported traces as
# C test data: smlm_sched_traces.h, one array of lines per trace, for the
# scheduler's replay test (runtime/test/test_sched_replay.c).
#
#   ruby tools/gen/sched_traces.rb TRACE_DIR OUT_DIR ROW...
#
# Each ROW names TRACE_DIR/ROW.trace, written by spec/tla/run.sh.  A trace
# is read whole and strictly: an action outside the model's vocabulary, a
# parameter an action does not carry or lacks, or a value out of range
# refuses the trace, so nothing reaches the test unread.  Which actions the
# scheduler takes, and how, is the test's: every action of the vocabulary
# reaches it.

require_relative "gen"

module Gen
  module SchedTraces
    module_function

    KINDS = %w[scenario fault loop owes].freeze

    # The actions a trace may hold and the parameters each carries: the model's
    # (spec/tla/Sched.tla, TraceArg).
    UNIT = %w[w cost effect pend mand].freeze
    MAND = %w[p cost pend mand].freeze
    STOP = %w[inrun spent].freeze
    DISPATCH = %w[kind own w credit quantum].freeze
    TURN_END = %w[kind own back phase pend].freeze
    RETURN = %w[spent need wake].freeze
    ACTIONS = {
      "Init" => %w[pend q poll maxstep step period sources owner weight cap svccap],
      "Enter" => %w[grant deadline phase pend],
      "Step" => UNIT, "Cleanup" => UNIT, "Clear" => UNIT, "Tranche" => UNIT,
      "Release" => UNIT,
      "EndHalted" => MAND, "StartReset" => MAND,
      "RequestStop" => STOP, "AlarmFire" => STOP,
      "Dispatch" => DISPATCH, "RoundDispatch" => DISPATCH,
      "HandOut" => %w[w quantum],
      "Pass" => %w[w],
      "TurnEnd" => TURN_END, "TurnEndObs" => TURN_END,
      "YieldEnd" => TURN_END, "YieldEndObs" => TURN_END,
      "Poll" => %w[spent],
      # A worker's poll inside its call: the flag clear, or set.
      "Draw" => %w[w spent], "Stopped" => %w[w spent],
      "ReturnSTOP" => RETURN, "ReturnDEADLINE" => RETURN,
      "ReturnIDLE" => RETURN, "ReturnGRANT" => RETURN,
      "Publish" => %w[s],
      "StopApp" => %w[app mand],
      "Change" => %w[p pend],
      "NoSettle" => [], "Settle" => [], "EndCall" => [], "Tick" => []
    }.freeze

    # The effects a unit may carry (StepEffects, CleanEffs, TrEffs) and none.
    EFFECTS = %w[none more yield wait end halt spawn send withdraw
                 cmore cdone tmore tlast].freeze

    # The test's arrays: workers (slots and sources) and apps.
    MAX_WORKERS = 8
    MAX_LINES = 1_000
    MAX_VALUE = 1 << 20

    Line = Struct.new(:act, :number, :fields)

    def read(path)
      raise Error, "#{path}: larger than 64 KiB" if File.size(path) > 65_536

      text = File.binread(path)
      raise Error, "#{path}: not ASCII" unless text.ascii_only?

      rows = text.lines(chomp: true)
      kind = rows.shift.to_s[/\Akind (\w+)\z/, 1]
      raise Error, "#{path}: line 1 is not a known kind" unless KINDS.include?(kind)

      ending = rows.pop.to_s
      raise Error, "#{path}: no ending line" unless ending.match?(/\A(end|stutter|loop \d+)\z/)
      raise Error, "#{path}: more than #{MAX_LINES} lines" if rows.size > MAX_LINES

      lines = rows.each_with_index.map { |row, i| parse(path, row, i + 2) }
      raise Error, "#{path}: line 2 is not Init" unless lines.first&.act == "Init"

      loop_to = ending[/\Aloop (\d+)\z/, 1]&.to_i
      if loop_to && !(1..lines.size).cover?(loop_to)
        raise Error, "#{path}: loop #{loop_to} is not a state of the trace"
      end

      { kind:, lines:, loop_to:, stutter: ending == "stutter" }
    end

    def parse(path, row, number)
      act, *pairs = row.split(" ")
      keys = ACTIONS.fetch(act) { raise Error, "#{path}:#{number}: unknown action #{act}" }
      fields = pairs.to_h do |pair|
        m = pair.match(/\A(\w+)=([A-Za-z0-9_:,-]*)\z/)
        raise Error, "#{path}:#{number}: not key=value: #{pair}" if m.nil?

        [m[1], m[2]]
      end
      unless fields.keys.sort == keys.sort && fields.size == pairs.size
        raise Error, "#{path}:#{number}: #{act} carries #{fields.keys.join(',')}, not #{keys.join(',')}"
      end

      Line.new(act, number, fields)
    end

    def int(line, key, min: 0)
      text = line.fields.fetch(key)
      raise Error, "line #{line.number}: #{key}=#{text} is not an integer" unless text.match?(/\A-?\d+\z/)

      value = text.to_i
      raise Error, "line #{line.number}: #{key}=#{value} out of range" unless (min...MAX_VALUE).cover?(value)

      value
    end

    def list(line, key, count)
      values = line.fields.fetch(key).split(",", -1)
      raise Error, "line #{line.number}: #{key} has #{values.size} entries, not #{count}" unless values.size == count

      values.map do |v|
        raise Error, "line #{line.number}: #{key} entry #{v} is not a number" unless v.match?(/\A\d+\z/)

        v.to_i
      end
    end

    # The costs of every worker's pending unit, 0 for none.
    def pend(line, workers)
      units = line.fields.fetch("pend").split(",", -1)
      raise Error, "line #{line.number}: pend has #{units.size} units, not #{workers}" unless units.size == workers

      units.map do |unit|
        m = unit.match(/\A(\d+):(\w+)\z/)
        raise Error, "line #{line.number}: unit #{unit} is not cost:effect" if m.nil?
        raise Error, "line #{line.number}: unknown effect #{m[2]}" unless EFFECTS.include?(m[2])
        raise Error, "line #{line.number}: unit #{unit}: cost 0 is none" unless (m[1] == "0") == (m[2] == "none")

        m[1].to_i
      end
    end

    def config(path, init)
      procs = init.fields.fetch("owner").split(",", -1).size
      sources = int(init, "sources")
      owner = list(init, "owner", procs)
      apps = owner.max.to_i
      weight = list(init, "weight", init.fields.fetch("weight").split(",", -1).size)
      raise Error, "#{path}: #{weight.size} weights for #{apps} apps" unless weight.size == apps
      raise Error, "#{path}: an owner outside 1..#{apps}" unless owner.all? { (1..apps).cover?(_1) }
      raise Error, "#{path}: more than #{MAX_WORKERS} workers" if procs + sources > MAX_WORKERS

      { procs:, sources:, apps:, owner:, weight:, cap: list(init, "cap", apps),
        q: int(init, "q"), poll: int(init, "poll"), maxstep: int(init, "maxstep"),
        step: int(init, "step"), period: int(init, "period"), svccap: int(init, "svccap") }
    end

    def c_ident(text)
      text.gsub(/(?<=[a-z])(?=[A-Z])/, "_").downcase
    end

    def act_enum(act)
      "SMLM_TRACE_#{c_ident(act).upcase}"
    end

    def array(values, width = MAX_WORKERS)
      "{ #{(values + [0] * (width - values.size)).join(', ')} }"
    end

    # One line's initializer: the parameters it carries, the rest 0.
    def render_line(line, workers)
      f = line.fields
      items = [".act = #{act_enum(line.act)}", ".number = #{line.number}"]
      w = f["w"] || f["p"]
      items << ".w = #{int(line, f.key?('w') ? 'w' : 'p')}" if w
      %w[cost quantum credit own back need spent grant phase].each do |key|
        items << ".#{key} = #{int(line, key)}" if f.key?(key)
      end
      %w[deadline wake s app].each { int(line, _1, min: -1) if f.key?(_1) }
      items << ".svc = true" if f["kind"] == "svc"
      if f.key?("kind") && !%w[app svc].include?(f["kind"])
        raise Error, "line #{line.number}: turn kind #{f['kind']}"
      end
      if f.key?("effect")
        raise Error, "line #{line.number}: unknown effect #{f['effect']}" unless EFFECTS.include?(f["effect"])

        items << ".effect = SMLM_TRACE_#{f['effect'].upcase}"
      end
      items << ".inrun = #{int(line, 'inrun') == 1}" if f.key?("inrun")
      items << ".has_pend = true, .pend = #{array(pend(line, workers))}" if f.key?("pend")
      items << ".has_mand = true, .mand = #{int(line, 'mand')}" if f.key?("mand")
      "\t{ #{items.join(', ')} },"
    end

    def render_trace(row, trace)
      init = trace[:lines].first
      c = config(row, init)
      workers = c[:procs] + c[:sources]
      lines = trace[:lines].map { render_line(_1, workers) }
      ident = "trace_#{row.downcase}"
      body = <<~C
        static const smlm_trace_line_t #{ident}_lines[] = {
        #{lines.join("\n")}
        };
      C
      entry = <<~C.chomp
        \t{ .name = "#{row}", .kind = SMLM_TRACE_KIND_#{trace[:kind].upcase},
        \t    .q = #{c[:q]}, .poll = #{c[:poll]}, .maxstep = #{c[:maxstep]},
        \t    .single_step = #{c[:step] == 1}, .period = #{c[:period]},
        \t    .apps = #{c[:apps]}, .procs = #{c[:procs]}, .sources = #{c[:sources]},
        \t    .owner = #{array(c[:owner])}, .weight = #{array(c[:weight])},
        \t    .cap = #{array(c[:cap])}, .svccap = #{c[:svccap]},
        \t    .lines = #{ident}_lines,
        \t    .line_count = sizeof(#{ident}_lines) /
        \t        sizeof(#{ident}_lines[0]),
        \t    .loop_to = #{trace[:loop_to] ? trace[:loop_to] - 1 : -1},
        \t    .stutter = #{trace[:stutter]} },
      C
      [body, entry]
    end

    def render(dir, rows)
      parts = rows.map do |row|
        raise Error, "#{row}: not a trace row name" unless row.match?(/\A\w+\z/)

        path = File.join(dir, "#{row}.trace")
        begin
          render_trace(row, read(path))
        rescue Error => e
          raise Error, "#{path}: #{e.message}"
        end
      end
      acts = ACTIONS.keys.map { "\t#{act_enum(_1)}," }.join("\n")
      names = ACTIONS.keys.map { "\t[#{act_enum(_1)}] = \"#{_1}\"," }.join("\n")
      effects = EFFECTS.map { "\tSMLM_TRACE_#{_1.upcase}," }.join("\n")
      { "smlm_sched_traces.h" => <<~C }
        /* Generated by tools/gen/sched_traces.rb from the G2 model's traces. */

        #ifndef SMLM_SCHED_TRACES_H
        #define SMLM_SCHED_TRACES_H

        #include <stdbool.h>
        #include <stddef.h>
        #include <stdint.h>

        #define SMLM_TRACE_WORKERS\t#{MAX_WORKERS}u

        /* The model's actions (spec/tla/Sched.tla, TraceArg). */
        typedef enum smlm_trace_act {
        #{acts}
        } smlm_trace_act_t;

        static const char *const smlm_trace_act_names[] = {
        #{names}
        };

        /* The effects of a unit. */
        typedef enum smlm_trace_effect {
        #{effects}
        } smlm_trace_effect_t;

        typedef enum smlm_trace_kind {
        \tSMLM_TRACE_KIND_SCENARIO = 1,
        \tSMLM_TRACE_KIND_FAULT,
        \tSMLM_TRACE_KIND_LOOP,
        \tSMLM_TRACE_KIND_OWES,
        } smlm_trace_kind_t;

        /*
         * One state of a trace: the action that made it and the parameters it
         * carries, the rest 0.  w is a worker of the model (slots 1 to procs,
         * then the sources; 0 the mandatory queue); pend[i], if has_pend, is
         * the cost of worker i + 1's pending unit, 0 for none; and mand, if
         * has_mand, that of the mandatory queue's next tranche, 0 while it has
         * no work.  number is the line of the trace file.
         */
        typedef struct {
        \tsmlm_trace_act_t\tact;
        \tuint32_t\t\tnumber;
        \tuint32_t\t\tw, cost, quantum, credit, own, back, need;
        \tuint32_t\t\tspent, grant, phase, mand;
        \tsmlm_trace_effect_t\teffect;
        \tbool\t\t\tsvc, inrun, has_pend, has_mand;
        \tuint32_t\t\tpend[SMLM_TRACE_WORKERS];
        } smlm_trace_line_t;

        /*
         * A trace and the constants of its configuration: owner[p - 1] is the
         * app of slot p, weight and cap are per app (1 to apps).  The trace
         * goes on from its last line at lines[loop_to], if loop_to is not -1.
         */
        typedef struct {
        \tconst char\t\t\t*name;
        \tsmlm_trace_kind_t\t\t kind;
        \tuint32_t\t\t\t q, poll, maxstep, period;
        \tbool\t\t\t\t single_step;
        \tuint32_t\t\t\t apps, procs, sources, svccap;
        \tuint32_t\t\t\t owner[SMLM_TRACE_WORKERS];
        \tuint32_t\t\t\t weight[SMLM_TRACE_WORKERS];
        \tuint32_t\t\t\t cap[SMLM_TRACE_WORKERS];
        \tconst smlm_trace_line_t\t\t*lines;
        \tsize_t\t\t\t\t line_count;
        \tint32_t\t\t\t\t loop_to;
        \tbool\t\t\t\t stutter;
        } smlm_trace_t;

        #{parts.map(&:first).join("\n")}
        static const smlm_trace_t smlm_traces[] = {
        #{parts.map(&:last).join("\n")}
        };

        #endif /* SMLM_SCHED_TRACES_H */
      C
    end

    def main(argv, err:)
      if argv.size < 3
        err.puts "usage: sched_traces.rb TRACE_DIR OUT_DIR ROW..."
        return 2
      end

      dir, out, *rows = argv
      Gen.write(out, render(dir, rows))
      0
    rescue Error, SystemCallError => e
      err.puts "sched_traces.rb: #{e.message}"
      1
    end
  end
end

exit Gen::SchedTraces.main(ARGV, err: $stderr) if $PROGRAM_NAME == __FILE__
