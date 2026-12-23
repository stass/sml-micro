# frozen_string_literal: true

# Holds the ring of a mailbox (mailbox.c) to spec/mailbox: every step that the
# specification takes on a ring in the scenarios below, a refused send among
# them, is taken by the built mailbox_steps on the same records.
#
#   ruby -I tools/strata/lib runtime/test/mailbox_replay.rb STEPS

require "open3"
require "strata"

class MailboxReplay
  SPEC = File.expand_path("../../spec/mailbox", __dir__)
  SCENARIOS = %w[full_refused messages_in_order end_discards].freeze
  # The kinds of step that change a ring or are refused by one. A firing that
  # finds its marker in the ring changes no record.
  KINDS = {
    send_ok: ->(step) { "P#{step.size}" }, send_full: ->(step) { "P#{step.size}" },
    fire_append: ->(step) { "M#{step.src}" },
    receive: ->(_) { "take" }, drop_dead: ->(_) { "take" }, cleanup: ->(_) { "clear" }
  }.freeze

  def initialize(steps)
    @steps = steps
    @program = Strata.program(files: %w[mailbox.dl monitor.dl].map { File.join(SPEC, _1) })
  end

  def run
    @absent = KINDS.keys
    lines = SCENARIOS.flat_map { transitions(_1) }.uniq
    abort "mailbox_replay: no scenario takes a step #{@absent.join(', ')}" if @absent.any?
    out, status = Open3.capture2e(@steps, stdin_data: "#{lines.join("\n")}\n")
    puts "mailbox_replay: #{out}"
    status.success? && out == "#{lines.length} steps\n"
  end

  private

  def transitions(scenario)
    cases = ["bounds", scenario].map { File.join(SPEC, "cases", "#{_1}.dl") }
    database = @program.database(files: cases).check!
    rings = database.rows(:st).to_h { [_1.id, records(_1.ring)] }
    steps = database.rows(:step).select { KINDS.key?(_1.kind) }
    @absent -= steps.map(&:kind)
    steps.map do |step|
      outcome = step.kind == :send_full ? "full" : "ok"
      [rings[step.from], KINDS[step.kind].call(step), outcome, rings[step.to]].join(" ")
    end
  end

  # The records of a ring without their arrival numbers.
  def records(ring)
    ring.empty? ? "-" : ring.scan(/([PM]\d)./).join
  end
end

abort "usage: mailbox_replay.rb STEPS" unless ARGV.length == 1
exit(MailboxReplay.new(ARGV.fetch(0)).run)
