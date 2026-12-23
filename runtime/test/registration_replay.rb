# frozen_string_literal: true

# Holds the registration slots of a process (registrations.c) and the markers of
# its ring to spec/mailbox: every state that the scenarios below reach by sends,
# registrations, firings, cancellations, receives and the end of the process is
# reached by the built registration_steps on a shortest path, and every such step
# from it is taken there; and so is every row of the tables of tokens and of
# counted firings.
#
#   ruby -I tools/strata/lib runtime/test/registration_replay.rb STEPS

require "open3"
require "strata"

class RegistrationReplay
  SPEC = File.expand_path("../../spec/mailbox", __dir__)
  SCENARIOS = %w[a1_takeover_larger a4_dead_markers_ahead merged_counts].freeze
  # The kinds of step that this build takes, as registration_steps reads them.
  KINDS = {
    send_ok: ->(s, _) { "S#{s.size}#{s.stamp}" }, register: ->(s, to) { "R#{s.src}#{to.dig(s.src, 2)}" },
    fire_append: ->(s, _) { "F#{s.src}#{s.stamp}" }, fire_reuse: ->(s, _) { "F#{s.src}#{s.stamp}" },
    merge: ->(s, _) { "F#{s.src}#{s.stamp}" }, cancel: ->(s, _) { "C#{s.src}" }, drop_dead: ->(_, _) { "D" },
    receive: ->(s, _) { "T#{s.src}#{s.stamp}#{s.count}#{s.size}" }, cleanup: ->(_, _) { "E" }
  }.freeze
  # Steps with nothing to do here: the room that a receive reserves is the
  # heap's, and the detachment and the cleanup are one step.
  SILENT = %i[reserve detach].freeze
  RING_WORDS = 10
  WORD_BITS = 32
  LIMITS = Strata::Limits.new(rows: 400_000, steps: 40_000_000)

  def initialize(steps)
    @steps = steps
    @program = Strata.program(files: %w[mailbox.dl monitor.dl].map { File.join(SPEC, _1) })
  end

  def run
    @absent = KINDS.keys
    lines = (SCENARIOS.flat_map { paths(_1) } + tables).uniq
    abort "registration_replay: no scenario takes a step #{@absent.join(', ')}" if @absent.any?
    out, status = Open3.capture2e(@steps, stdin_data: "#{lines.join("\n")}\n")
    puts "registration_replay: #{out}"
    status.success? && out == "#{lines.length} lines\n"
  end

  private

  # A line for each step from each state reached, on the path that first
  # reaches the state.
  def paths(scenario)
    cases = ["bounds", scenario].map { File.join(SPEC, "cases", "#{_1}.dl") }
    database = @program.database(files: cases).check!(limits: LIMITS)
    states = database.rows(:st).to_h { [_1.id, view(_1)] }
    steps = database.rows(:step).select { KINDS.key?(_1.kind) || SILENT.include?(_1.kind) }.group_by(&:from)
    start = database.rows(:start).first.id
    walk(start, steps, states).each_with_index.map { |path, i| "path #{i % RING_WORDS} #{path.join(' ')}" }
  end

  def walk(start, steps, states)
    reached = { start => [] }
    queue = [start]
    found = []
    while (from = queue.shift)
      steps.fetch(from, []).each do |step|
        path = reached.fetch(from) + taken(step, states.fetch(step.to))
        found << path unless path.empty?
        next if reached.key?(step.to)

        reached[step.to] = path
        queue << step.to
      end
    end
    found.uniq
  end

  # The step and the state it leaves; none for a silent one.
  def taken(step, state)
    return [] unless KINDS.key?(step.kind)

    @absent -= [step.kind]
    ring, *slots = state
    ["#{KINDS.fetch(step.kind).call(step, state)}=#{ring}/#{slots.map(&:join).join('/')}"]
  end

  # The ring without its arrival numbers, and each slot: its state, its count,
  # the units of its message and its arrival.
  def view(row)
    [row.ring.scan(/([PM]\d)./).join, [row.v1, row.c1, row.z1, row.a1], [row.v2, row.c2, row.z2, row.a2]]
  end

  def tables
    files = [File.join(SPEC, "timer.dl"), File.join(SPEC, "timer_cases.dl")]
    model = Strata.program(files: files.take(1)).database(files: files.drop(1)).check!(limits: LIMITS)
    strides = model.rows(:stride).to_h { [_1.slots, _1.stride] }
    tokens(model, strides) + words(model) +
      model.rows(:pending).map { "pending #{_1.held} #{_1.more} #{_1.missed}" }
  end

  # A row for a narrower word is taken at both ends of the runtime's: at its low
  # end where the token does not come round, and at its high end, where every
  # generation is so much greater that it comes round as in the narrow one.
  def tokens(model, strides)
    model.rows(:next_token).flat_map do |row|
      slot = row.token % strides.fetch(row.slots)
      high = (1 << WORD_BITS) - (1 << row.bits)
      round = row.next < row.token
      ends = [[row.token + high, row.next + (round ? 0 : high)]]
      ends << [row.token, row.next] unless round
      slot < row.slots ? ends.map { |token, following| "token #{row.slots} #{slot} #{token} #{following}" } : []
    end
  end

  def words(model)
    model.rows(:word_reads).map { "word #{_1.slots} #{_1.word} #{_1.slot} #{_1.generation}" }
  end
end

abort "usage: registration_replay.rb STEPS" unless ARGV.length == 1
exit(RegistrationReplay.new(ARGV.fetch(0)).run)
