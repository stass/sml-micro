#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The nRF54L15-PDK's board cases: each one run of the runner (nrf54l15.rb)
# with the report the case expects, in order, since a case may rely on
# the image or the memory the one before it left.
#
#   ruby tools/board/nrf54l15_suite.rb --config FILE --firmware DIR --logs DIR
#                                      --smlm PROGRAM --nm PROGRAM
#
# DIR holds the port's test firmwares (nrf54l15_<case>.elf and their
# .build files). Every report is printed; the suite exits 1 when one is
# not what its case expects. The lockup case accepts either way the board
# can answer, a restart reporting the lockup or a block begun and never
# ended, and says which it saw: whether the chip resets after probe-rs's
# teardown is what the case measures.
#
# The firmware's line cases run the runner over a console that replaces
# one of its lines with a damaged one, so what the case sees is the
# firmware's own check of the line; their seed is the firmware built to
# skip the line's checksum, which runs its test on the damaged line.
#
# A case that needs bytes from the runner inside its block (dma, quiet)
# runs over a console that answers the firmware's out line asking for
# them. The scripted cases compare the trace a block carries with the one
# smlm (PROGRAM, built for this host) writes for the same schedule. The
# fault case compares the record's return address with the address
# llvm-nm (PROGRAM) reads from the firmware's ELF.
#
# The measurement cases print the figures of a block that passed, each
# labeled nRF54L15; no other run's figures are printed.

require "digest"
require "fileutils"
require "optparse"
require "securerandom"
require_relative "nrf54l15"

module Nrf54l15Suite
  LOCKUP = "00000080" # RESETREAS with the LOCKUP bit alone

  # The fault status bits the fault cases look for.
  HARD_FAULT = 3            # IPSR: the HardFault exception
  UNDEFINSTR = 0x0001_0000  # CFSR: an undefined instruction
  STKOF = 0x0010_0000       # CFSR: a stack-limit violation
  FORCED = 0x4000_0000      # HFSR: a fault escalated to HardFault

  # What the dma firmware checks it received, and what the quiet firmware's
  # stopped receive must not take.
  ANSWER = "0123456789abcdef"

  SCHEDULES = File.join(Nrf54l15::TREE, "runtime/ports/scripted/schedules")
  TOOL_SECONDS = 30 # smlm's replay of a schedule; llvm-nm's read of an ELF

  # console: nil for the runner's own, else a lambda from the console's
  # path to the console the run uses. expect: a lambda from the report and
  # the Context to nil, or to what was wrong.
  Case = Data.define(:name, :firmware, :device, :console, :expect)

  # What a case's check may use besides its report: the reports of the
  # cases before it by name, its firmware's ELF, smlm and llvm-nm for this
  # host, and the directory where smlm's traces are kept.
  Context = Data.define(:earlier, :elf, :smlm, :nm, :logs)

  # The console with each runner line of one kind replaced by what damage
  # makes of it; every other line and every read pass through.
  class Replacing
    def initialize(console, kind, damage)
      @console = console
      @kind = kind
      @damage = damage
    end

    def read(seconds) = @console.read(seconds)
    def close = @console.close

    def write(bytes)
      @console.write(RunFormat.parse(bytes.delete_suffix("\n"))&.kind == @kind ? @damage.call(bytes) : bytes)
    end
  end

  # The console that writes answer once, when the firmware's out line ask
  # arrives; every read and every other write pass through.
  class Answering
    def initialize(console, ask, answer)
      @console = console
      @ask = ask
      @answer = answer
      @lines = Nrf54l15::Lines.new(RunFormat::CONSTANTS.fetch(:line_bytes))
    end

    def read(seconds)
      bytes = @console.read(seconds)
      @lines.feed(bytes) { |text, long| answer(text) unless long } if bytes
      bytes
    end

    def write(bytes) = @console.write(bytes)
    def close = @console.close
    def answered? = @answer.nil?

    private

    def answer(text)
      line = RunFormat.parse(text.delete_suffix("\n"))
      return unless @answer && line&.kind == :out && line.values[:text] == @ask

      @console.write(@answer)
      @answer = nil
    end
  end

  module_function

  def replacing(kind, damage)
    ->(path) { Replacing.new(Nrf54l15::SerialConsole.open(path), kind, damage) }
  end

  # A case over the console answering ask, whose check runs only once the
  # answer was written, so a firmware that never asked, or an ask whose
  # text drifted, fails the case instead of passing it unexercised.
  def answering_case(name, firmware, ask, check)
    console = nil
    open = ->(path) { console = Answering.new(Nrf54l15::SerialConsole.open(path), ask, ANSWER) }
    expect = ->(r, context) { console&.answered? ? check.call(r, context) : "the firmware's \"#{ask}\" went unanswered" }
    Case.new(name, firmware, nil, open, expect)
  end

  # The runner's line with the last digit of its CRC-32 changed.
  def wrong_crc(line) = line.sub(/.(?=\n\z)/) { _1 == "0" ? "1" : "0" }

  DAMAGE = {
    truncated: ->(line) { line.byteslice(0, line.bytesize - 4) },
    wrong_crc: method(:wrong_crc),
    second_line: ->(line) { wrong_crc(line) + line },
    stale_bytes: ->(line) { "xx#{line}" }
  }.freeze

  def outcome(want) = ->(r, _ = nil) { r.outcome == want ? nil : "#{r.outcome}, not #{want}" }

  def parsed(report) = report.shown.filter_map { RunFormat.parse(_1.escaped) }

  def shown(report) = parsed(report).select { _1.kind == :ready }

  # The block's lines as the format reads them; a line with a byte the
  # funnel escaped reads as no line of the format, or as one carrying the
  # escape, never as the bytes it stands for.
  # Lines before the begin line, which no checksum covers, are left out.
  def block_lines(report)
    report.block.filter_map { RunFormat.parse(_1.escaped.delete_suffix('\x0A')) }.drop_while { _1.kind != :begin }
  end

  def began?(report) = block_lines(report).any? { _1.kind == :begin }

  # The text of each of the block's out lines.
  def outs(report) = block_lines(report).select { _1.kind == :out }.map { _1.values[:text] }

  # The value of the block's first out line "PREFIX HHHHHHHH", or nil.
  def word(report, prefix) = outs(report).filter_map { _1[/\A#{prefix} ([0-9a-f]{8})\z/, 1]&.hex }.first

  # A damaged line is refused or never read, and the test does not run:
  # no begin line arrives.
  def not_run(want) = ->(r, _ = nil) { outcome(want).call(r) || (began?(r) ? "the test ran" : nil) }

  # A seed's run: its test runs, and the check of the case it seeds finds
  # it wrong. For the line's seed, the firmware that skips the checksum
  # runs its test on the damaged line.
  def seed(check) = ->(r, c = nil) { began?(r) && check.call(r, c) ? nil : "the seed went unnoticed: #{r.outcome}" }

  # The watchdog's own reset, shown after the boot that found it running.
  def watchdog(report, _context = nil)
    readies = shown(report)
    running = readies.index { _1.values[:watchdog] == "1" }
    return "no ready line reported a watchdog running" if running.nil?
    return "no ready line after it reported the watchdog stopped" if readies[running..].none? { _1.values[:watchdog] == "0" }

    nil
  end

  # The restart's own ready line, after the one the start line followed.
  def restart(report, _context = nil)
    lines = parsed(report)
    ack = lines.rindex { _1.kind == :ack }
    readies = ack ? lines[ack..].count { _1.kind == :ready } : 0
    outcome(:restart).call(report) || (readies >= 2 ? nil : "the extra ready line was not shown")
  end

  def lockup(report, _context = nil)
    case report.outcome
    when :restart
      shown(report).last&.values&.fetch(:reasons) == LOCKUP ? nil : "a restart not reporting the lockup"
    when :interrupted then nil # the begin line, and nothing after it
    else "#{report.outcome}, not a restart or a block begun and never ended"
    end
  end

  def held(report, _context = nil)
    outcome(:passed).call(report) || (report.session.load_attempted ? "the held image was loaded again" : nil)
  end

  def other_chip(report, _context = nil)
    session = report.session
    session.state == :needs_hand && !session.load_attempted ? nil : "#{session.state}, load attempted #{session.load_attempted}"
  end

  # ---- faults ---------------------------------------------------------------

  # The address llvm-nm gives the label of the fault firmware's undefined
  # instruction, or nil.
  def undefined_address(context)
    run = ToolRun.run([context.nm, "--defined-only", context.elf], TOOL_SECONDS)
    return nil unless run.ok?

    run.output.lines.filter_map { _1[/\A([0-9a-f]{8}) \S smlm_nrf54l15_undefined\n\z/, 1]&.hex }.first
  end

  # The undefined instruction's fault, escalated to HardFault, with the
  # instruction's address from the ELF as the frame's return address.
  def fault(report, context)
    wrong = outcome(:faulted).call(report)
    return wrong if wrong

    at = undefined_address(context)
    return "llvm-nm gave no address for smlm_nrf54l15_undefined" if at.nil?
    return "exception #{word(report, 'fault exception').inspect}, not HardFault" if word(report, "fault exception") != HARD_FAULT
    return "cfsr shows no undefined instruction" if (word(report, "fault cfsr") || 0) & UNDEFINSTR == 0
    return "hfsr shows no escalation" if (word(report, "fault hfsr") || 0) & FORCED == 0

    pc = word(report, "fault pc")
    pc == at ? nil : format("return address %s, not the instruction's %08x", pc ? format("%08x", pc) : "missing", at)
  end

  # A fault on a stack outside the main stack's range: the frame is
  # reported missing, never read.
  def frame_outside(report, _context = nil)
    outcome(:faulted).call(report) ||
      (outs(report).include?("fault frame missing") && word(report, "fault pc").nil? ? nil : "the frame was not reported missing")
  end

  # The overrun stopped by the limit: a stack-limit fault, the guard below
  # the stack intact.
  def stack_limit(report, _context = nil)
    wrong = outcome(:faulted).call(report)
    return wrong if wrong
    return "cfsr shows no stack-limit fault" if (word(report, "fault cfsr") || 0) & STKOF == 0
    return "the limit was not set" unless outs(report).include?("stack limit set")

    outs(report).include?("stack guard intact") ? nil : "the guard below the stack was not intact"
  end

  # ---- memory kept across runs ----------------------------------------------

  # The run after another upper_ram run finds the generation that run
  # wrote, so a whole loss of the range, which a run alone takes for a
  # fresh start, fails here.
  def upper_ram_kept(first)
    lambda do |report, context|
      wrote = word(context.earlier.fetch(first), "upper ram wrote")
      kept = word(report, "upper ram kept")
      outcome(:passed).call(report) ||
        (wrote && kept == wrote ? nil : "kept #{kept.inspect}, the run before wrote #{wrote.inspect}")
    end
  end

  def upper_ram_lost(report, _context = nil)
    outcome(:failed).call(report) || (word(report, "upper ram lost at") ? nil : "no loss reported")
  end

  # ---- the scripted mode ----------------------------------------------------

  # The trace the block carries, its untagged lines' records in order, as
  # bytes; nil when the report has no result, since only the end line's
  # checksum vouches for the block's lines, or may list fewer lines than
  # the block had.
  def device_trace(report)
    return nil unless %i[passed failed].include?(report.outcome) && report.block.size < Nrf54l15::BLOCK_LINES

    block_lines(report).select { _1.kind == :trace }.map { [_1.values[:record]].pack("H*") }.join.b
  end

  # smlm's replay of the schedule on this host: [exit status, its trace].
  def smlm_trace(context, name)
    path = File.join(context.logs, "smlm_#{name}.trace")
    File.delete(path) if File.exist?(path) # raises when it cannot, so no old trace is read as new
    run = ToolRun.run([context.smlm, "--schedule", File.join(SCHEDULES, "#{name}.sched"), "--trace", path], TOOL_SECONDS)
    [run.status, File.exist?(path) ? File.binread(path) : "".b]
  end

  def described(trace) = "#{trace.bytesize} bytes, SHA-256 #{Digest::SHA256.hexdigest(trace)}"

  # The schedule's replay on the board ends as the AN547's does (result:
  # [outcome, status]) and smlm's with smlm_status, and the two traces are
  # the same bytes. The comparison is whole, init's build identifier
  # included, since both builds write 0 there; the suite prints both
  # traces' sizes and digests for the record.
  def script(name, result, smlm_status)
    lambda do |report, context|
      status, expected = smlm_trace(context, name)
      got = device_trace(report)
      puts "trace of #{name}: board #{got ? described(got) : 'none'}; smlm #{described(expected)}"
      return "#{[report.outcome, report.status]}, not #{result}" if [report.outcome, report.status] != result
      return "smlm ended with #{status.inspect}, not #{smlm_status}" if status != smlm_status
      return "the block may list fewer lines than it had" if got.nil?
      return "the replay wrote no schedule: line" if outs(report).none? { _1.start_with?("schedule: ") }

      got == expected ? nil : "the traces differ (board #{got.bytesize} bytes, smlm #{expected.bytesize})"
    end
  end

  # The seed: a firmware replaying the follow schedule with one record
  # changed writes a trace other than smlm's of the follow schedule.
  # The changed schedule still follows, so the firmware passes, and smlm
  # replays the follow schedule whole: only the changed record can make
  # the traces differ.
  def script_seed(report, context)
    status, expected = smlm_trace(context, "follow")
    got = device_trace(report)
    return "#{report.outcome}, not passed" if report.outcome != :passed || got.nil?
    return "smlm ended with #{status.inspect} and #{expected.bytesize} bytes" if status != 0 || expected.empty?

    got == expected ? "the changed schedule's trace equals smlm's" : nil
  end

  # ---- measurements ---------------------------------------------------------

  # A figure line's fields: samples counts, each the cost of per units of
  # work, in unit; sum is over the samples.
  Figure = Data.define(:name, :unit, :samples, :per, :min, :max, :sum) do
    def self.parse(text)
      m = /\Afigure (\w+) (cycles|ticks|bytes)((?: \h{8}){4}) (\h{16})\z/.match(text)
      return nil if m.nil?

      samples, per, min, max = m[3].split.map(&:hex)
      figure = new(name: m[1], unit: m[2], samples:, per:, min:, max:, sum: m[4].hex)
      figure.sound? ? figure : nil
    end

    def sound? = samples.positive? && per.positive? && sum.between?(min * samples, max * samples)

    def to_s
      each = per == 1 ? "" : format("; %.3f per unit of %d", sum.fdiv(samples * per), per)
      format("nRF54L15 %s: min %d, mean %.1f, max %d %s over %d samples%s", name, min, sum.fdiv(samples), max, unit, samples, each)
    end
  end

  # A window's line: the GRTC's ticks and the counter's cycles across it.
  Window = Data.define(:name, :ticks, :cycles) do
    def self.parse(text)
      m = /\Awindow (\w+) (\h{8}) (\h{8})\z/.match(text)
      m && new(name: m[1], ticks: m[2].hex, cycles: m[3].hex)
    end

    def to_s = "nRF54L15 window #{name}: #{ticks} ticks, #{cycles} cycles"
  end

  MEASURED = { "figure" => Figure, "window" => Window }.freeze

  # The records each firmware writes, a window before the figures taken in it.
  COSTS = ["window wait_1ms", "window wait_10ms", "window wait_50ms",
           "window readings", "figure timestamp", "figure now",
           "window interrupt", "figure compare_to_handler", "figure edge_late",
           "figure idle_wake", "figure idle_device_wake",
           "window transmit", "figure transmit",
           "window receive_arm", "figure receive_arm", "window receive", "figure receive",
           "figure stack_engine"].freeze
  LOOPS = %w[step_charged_rram block_charged_rram step_charged_ram block_charged_ram].freeze
  DISPATCH = [*LOOPS.flat_map { ["window #{_1}", "figure #{_1}"] },
              "figure stack_admit", "figure stack_interpret"].freeze

  # A passed run whose figure and window lines are the expected ones, each
  # given as its kind and name, in order and well formed.
  def measured(expected)
    lambda do |report, _context|
      wrong = outcome(:passed).call(report)
      return wrong if wrong

      lines = outs(report).select { MEASURED.key?(_1[/\A\w+/]) }
      records = lines.map { MEASURED.fetch(_1[/\A\w+/]).parse(_1) }
      bad = lines.zip(records).find { |_, record| record.nil? }
      return "not a measurement record: #{bad.first}" if bad

      names = lines.map { _1.split.first(2).join(" ") }
      return "the records are #{names}, not #{expected}" if names != expected

      puts records
      nil
    end
  end

  # A seed's run that ends failed with status, its last line what, and
  # reports no figure.
  def refused(status, what)
    lambda do |report, _context|
      lines = outs(report)
      return "#{[report.outcome, report.status]}, not #{[:failed, status]}" if [report.outcome, report.status] != [:failed, status]
      return "the last line is #{lines.last.inspect}, not #{what.inspect}" if lines.last != what

      lines.any? { _1.start_with?("figure ") } ? "a figure was reported" : nil
    end
  end

  # A seed of the cycle counter: the first window is the one refused.
  def refused_window(report, _context = nil)
    refused(3, "window refused").call(report, nil) ||
      (outs(report).grep(/\Awindow /).first&.start_with?("window wait_1ms refused ") ? nil : "another window was refused")
  end

  def dispatch_case(strategy)
    Case.new("measurements, dispatch by #{strategy}", "dispatch_#{strategy}", nil, nil, measured(DISPATCH))
  end

  def line_case(name, damage, want, firmware: "pass")
    Case.new("line #{name}", firmware, nil, replacing(:start, DAMAGE.fetch(damage)), not_run(want))
  end

  WATCHDOG_START = ->(_) { RunFormat.line(:start, execution: SecureRandom.hex(8)) }

  CASES = [
    Case.new("pass", "pass", nil, nil, outcome(:passed)),
    Case.new("pass, image held", "pass", nil, nil, method(:held)),
    line_case("truncated", :truncated, :no_block),
    line_case("with a wrong CRC-32", :wrong_crc, :refused),
    line_case("second in its boot", :second_line, :refused),
    line_case("after stale bytes", :stale_bytes, :refused),
    Case.new("line with a wrong CRC-32, seed", "seed_line_unchecked", nil,
             replacing(:start, DAMAGE.fetch(:wrong_crc)), seed(not_run(:refused))),
    Case.new("restart after the start line", "restart", nil, nil, method(:restart)),
    Case.new("reset before the first ready line", "early_reset", nil, nil, outcome(:passed)),
    Case.new("watchdog running", "watchdog", nil, nil, ->(r, _) { outcome(:watchdog_running).call(r) || watchdog(r) }),
    Case.new("start line with a watchdog running", "watchdog", nil, replacing(:reset, WATCHDOG_START), not_run(:refused)),
    Case.new("fault", "fault", nil, nil, method(:fault)),
    Case.new("fault, seed: the frame read from the handler's stack", "seed_frame_own_stack", nil, nil, seed(method(:fault))),
    Case.new("fault outside the main stack", "fault_outside", nil, nil, method(:frame_outside)),
    Case.new("fault outside the main stack, seed: no range check", "seed_frame_range", nil, nil,
             seed(method(:frame_outside))),
    Case.new("lockup", "lockup", nil, nil, method(:lockup)),
    Case.new("stack limit", "stack_limit", nil, nil, method(:stack_limit)),
    Case.new("stack limit, seed: no limit set", "seed_no_stack_limit", nil, nil, seed(method(:stack_limit))),
    Case.new("another chip configured", "pass", "0000000000000000", nil, method(:other_chip)),
    Case.new("clock and alarm", "clock", nil, nil, outcome(:passed)),
    Case.new("clock and alarm, seed: high half first", "seed_high_first", nil, nil, seed(outcome(:passed))),
    Case.new("clock and alarm, seed: times cut to 52 bits", "seed_cut_time", nil, nil, seed(outcome(:passed))),
    Case.new("doorbell, idle and host loop", "loop", nil, nil, outcome(:passed)),
    Case.new("posting", "post", nil, nil, outcome(:passed)),
    answering_case("startup quiescence", "quiet", "quiet send", outcome(:passed)),
    answering_case("startup quiescence, seed: receive kept", "seed_keep_receive", "quiet send",
                   seed(outcome(:passed))),
    answering_case("dma", "dma", "dma send", outcome(:passed)),
    Case.new("dma fed nothing", "dma", nil, nil,
             ->(r, _) { outcome(:failed).call(r) || (outs(r).include?("dma deadline") ? nil : "no deadline reported") }),
    Case.new("trace line bound", "trace_line", nil, nil, outcome(:passed)),
    Case.new("upper ram", "upper_ram", nil, nil, outcome(:passed)),
    Case.new("upper ram kept", "upper_ram", nil, nil, upper_ram_kept("upper ram")),
    Case.new("upper ram, seed: last word lost", "seed_ram_lost", nil, nil, outcome(:passed)),
    Case.new("upper ram after the seed", "upper_ram", nil, nil, method(:upper_ram_lost)),
    Case.new("scripted follow", "script_follow", nil, nil, script("follow", [:passed, nil], 0)),
    Case.new("scripted malformed", "script_malformed", nil, nil, script("malformed", [:failed, 2], 118)),
    Case.new("scripted ring_full", "script_ring_full", nil, nil, script("ring_full", [:failed, 2], 118)),
    Case.new("scripted diverge", "script_diverge", nil, nil, script("diverge", [:failed, 4], 120)),
    Case.new("scripted load", "script_load", nil, nil, script("load", [:failed, 2], 118)),
    Case.new("scripted, seed: one record changed", "script_seed_changed", nil, nil, method(:script_seed)),
    answering_case("measurements, costs", "costs", "measure send", measured(COSTS)),
    dispatch_case("switch"),
    dispatch_case("goto"),
    dispatch_case("tail"),
    Case.new("measurements, seed: the counter off for ten ticks", "seed_counter_paused", nil, nil,
             method(:refused_window)),
    Case.new("measurements, seed: the counter disabled in Secure state", "seed_cycdiss", nil, nil,
             method(:refused_window)),
    Case.new("measurements, seed: the core at 64 MHz", "seed_half_speed", nil, nil, method(:refused_window)),
    Case.new("measurements, seed: a stack never painted", "seed_unpainted", nil, nil,
             refused(5, "the stack mark misses a frame"))
  ].freeze

  def main(argv)
    options = {}
    OptionParser.new do |o|
      %i[config firmware logs smlm nm].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } }
    end.parse!(argv)
    abort "nrf54l15_suite.rb: give --config, --firmware, --logs, --smlm and --nm" unless options.size == 5

    config = Nrf54l15.config(File.binread(options[:config], Nrf54l15::CONFIG_BYTES + 1) || "")
    reports = {}
    failures = CASES.count do |c|
      elf = File.join(options[:firmware], "nrf54l15_#{c.firmware}.elf")
      report = Nrf54l15::Run.new(config: c.device ? config.with(device: c.device) : config,
                                 elf:, logs: options[:logs],
                                 console: c.console || Nrf54l15::SerialConsole.method(:open)).call
      context = Context.new(earlier: reports.dup.freeze, elf:, smlm: options[:smlm], nm: options[:nm],
                            logs: options[:logs])
      wrong = c.expect.call(report, context)
      puts "== #{c.name}: #{wrong ? "WRONG: #{wrong}" : 'as expected'}"
      puts Nrf54l15.describe(report)
      reports[c.name] = report
      !wrong.nil?
    end
    puts "#{CASES.size - failures} of #{CASES.size} cases as expected"
    failures.zero? ? 0 : 1
  end
end

exit Nrf54l15Suite.main(ARGV) if $PROGRAM_NAME == __FILE__
