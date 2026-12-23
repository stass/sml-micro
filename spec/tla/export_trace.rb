# frozen_string_literal: true

# Turns the counterexample in a TLC log of a model that names its steps into
# a trace file the engine's tests replay.  run.sh calls
# it for every row whose kind is a trace kind, once the row has met its
# expectation:
#
#   ruby export_trace.rb LOG KIND OUT
#
# The log comes from a check in which every state carries `act`, the name of
# the action that made it, and `arg`, a record of that action's parameters
# whose values are integers or strings: Sched's SpecTrace, or a script of
# Execution.  The trace
# file is plain text, one line each:
#
#   kind KIND                   scenario, fault, loop or owes
#   ACTION key=value ...        one line per state, the first one Init
#   end | loop N | stutter      how the behavior goes on: it stops at the
#                               last state (an invariant failed there), goes
#                               back to the Nth action line, or stays at the
#                               last state for ever
#
# A value never holds a space or an equals sign.  Anything else in the log
# is refused with a message, never guessed at.
module ExportTrace
  Error = Class.new(StandardError)

  KINDS = %w[scenario fault loop owes].freeze
  MAX_LOG_BYTES = 64 * 1024 * 1024
  MAX_STATES = 10_000

  State = Data.define(:act, :fields)

  def self.call(log_path, kind, out_path)
    raise Error, "unknown trace kind #{kind.inspect}" unless KINDS.include?(kind)
    raise Error, "#{log_path}: larger than #{MAX_LOG_BYTES} bytes" if File.size(log_path) > MAX_LOG_BYTES

    states, ending = parse(File.read(log_path, encoding: 'UTF-8'))
    File.write(out_path, render(kind, states, ending))
  end

  def self.parse(text)
    lines = text.lines(chomp: true)
    start = lines.index { |l| l.start_with?('Error: The behavior up to this point is:', 'Error: The following behavior constitutes a counter-example:') }
    raise Error, 'the log holds no counterexample' if start.nil?

    states = []
    ending = 'end'
    current = nil
    lines.drop(start + 1).each do |line|
      case line
      when /\A(?:State )?\d+: Stuttering/
        ending = 'stutter'
        break
      when /\ABack to state (\d+):/
        ending = "loop #{Regexp.last_match(1)}"
        break
      when /\AState \d+: /
        states << state_of(current) if current
        current = []
      when ''
        next
      else
        break if current.nil? || !(line.start_with?('/\\ ') || line.start_with?(' '))

        current << line
      end
      raise Error, "more than #{MAX_STATES} states" if states.size > MAX_STATES
    end
    states << state_of(current) if current
    raise Error, 'the counterexample has no state' if states.empty?

    [states, ending]
  end

  # One state: the variables `act` and `arg`, each of which TLC may wrap
  # over several lines.
  def self.state_of(lines)
    vars = lines.slice_before { |l| l.start_with?('/\\ ') }
                .to_h { |chunk| chunk.join(' ').match(%r{\A/\\ (\w+) = (.*)\z}m).then { |m| [m[1], m[2].strip] } }
    act = vars.fetch('act') { raise Error, 'a state without act' }
    arg = vars.fetch('arg') { raise Error, 'a state without arg: was the row checked with SpecTrace?' }
    State.new(act: string_value(act), fields: record_fields(arg))
  end

  def self.string_value(text)
    m = text.match(/\A"([A-Za-z0-9_:,-]*)"\z/)
    raise Error, "not a plain string: #{text[0, 80]}" if m.nil?

    m[1]
  end

  def self.record_fields(text)
    return [] if text == '<<>>' # an action with no parameters

    body = text.match(/\A\[(.*)\]\z/m)
    raise Error, "arg is not a record: #{text[0, 80]}" if body.nil?

    body[1].split(/,\s*(?=\w+ \|->)/).map do |field|
      m = field.strip.match(/\A(\w+) \|-> (-?\d+|"[A-Za-z0-9_:,-]*")\z/)
      raise Error, "arg field is not an integer or plain string: #{field[0, 80]}" if m.nil?

      [m[1], m[2].delete('"')]
    end
  end

  def self.render(kind, states, ending)
    body = states.map do |s|
      ([s.act] + s.fields.map { |k, v| "#{k}=#{v}" }).join(' ')
    end
    (["kind #{kind}"] + body + [ending]).join("\n") << "\n"
  end

  private_class_method :parse, :state_of, :string_value, :record_fields, :render
end

if $PROGRAM_NAME == __FILE__
  if ARGV.size != 3
    warn 'usage: ruby export_trace.rb LOG KIND OUT'
    exit 2
  end
  begin
    ExportTrace.call(*ARGV)
  rescue ExportTrace::Error, SystemCallError => e
    warn "export_trace: #{e.message}"
    exit 1
  end
end
