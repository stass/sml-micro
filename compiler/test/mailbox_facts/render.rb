# frozen_string_literal: true

# The tables of time and tokens and the steps of a mailbox that the
# specification of a mailbox gives, as lines of words, for the evaluator's
# mailbox to be compared with.
#
#   ruby -I STRATA_LIB render.rb SPEC_DIR > OUT
#
# One line for each row of a table, its name and its columns:
#
#   ticks US HZ TICKS                  period US HZ TICKS
#   instant CLOCK US HZ AT             first_due CLOCK US HZ AT
#   late CLOCK DUE PERIOD COUNT NEXT   pending HELD MORE COUNT MISSED
#   receive_by HEAD CLOCK DEADLINE DOES
#   next_token SLOTS BITS TOKEN NEXT
#
# Then each scenario of one process that ends once and watches no other, as the
# steps between its states. A state is an id and what a mailbox shows of it: the records of the
# ring, each a message's units or M and its slot, and each slot, `free`, `waits`
# or the firings it holds. The first state named is where the scenario starts.
# Left out are the steps of a process that ends or has ended, and those that
# change nothing, but for a reply that finds nobody waiting. ADDR is the serial of
# the target that a step names, 0 for none.
#
#   scenario NAME
#   state ID [RECORDS] SLOT SLOT
#   step FROM KIND SRC ADDR SIZE COUNT TO

require "strata"

class MailboxFacts
  TABLES = {
    ticks: %i[us hz ticks], period: %i[us hz ticks], instant: %i[clock us hz at],
    first_due: %i[clock us hz at], late: %i[clock due period count next],
    pending: %i[held more count missed], receive_by: %i[head clock deadline does],
    next_token: %i[slots bits token next]
  }.freeze
  LIMITS = Strata::Limits.new(rows: 200_000, steps: 20_000_000)

  def initialize(spec)
    @spec = spec
  end

  def lines = tables + scenarios.flat_map { steps(_1) }

  private

  def tables
    model = Strata.program(files: [path("timer.dl")]).database(files: [path("timer_cases.dl")]).check!(limits: LIMITS)
    TABLES.flat_map do |name, columns|
      model.rows(name).map { |row| [name, *columns.map { row.public_send(_1) }].join(" ") }.sort
    end
  end

  def scenarios
    Dir[path("cases/*.dl")].sort.map { File.basename(_1, ".dl") }.reject do |name|
      %w[bounds monitor_only monitor_overtakes_reply kept_address].include?(name)
    end
  end

  def steps(name)
    @program ||= Strata.program(files: [path("mailbox.dl"), path("monitor.dl")])
    database = @program.database(files: [path("cases/bounds.dl"), path("cases/#{name}.dl")]).check!
    states = database.rows(:st).to_h { [_1.id, _1] }
    start = database.rows(:start).first.id
    taken = database.rows(:step).select do |step|
      (step.from != step.to || step.kind == :reply_closed) && live?(states[step.from]) && live?(states[step.to])
    end
    ids = [start] | taken.flat_map { [_1.from, _1.to] }
    ["scenario #{name}"] + ids.map { "state #{_1} #{shown(states[_1])}" } +
      taken.map { "step #{_1.from} #{_1.kind} #{_1.src} #{_1.addr} #{_1.size} #{_1.count} #{_1.to}" }
  end

  def live?(state) = state.e.zero?

  def shown(state)
    records = state.ring.scan(/([PM])(\d)./).map { |kind, n| kind == "P" ? n : "M#{n.to_i - 1}" }
    ["[#{records.join(',')}]", slot(state.v1, state.c1), slot(state.v2, state.c2)].join(" ")
  end

  def slot(status, count) = ["free", "waits", count.to_s].fetch(status)

  def path(name) = File.join(@spec, name)
end

abort "usage: render.rb SPEC_DIR" unless ARGV.length == 1
puts MailboxFacts.new(ARGV.fetch(0)).lines
