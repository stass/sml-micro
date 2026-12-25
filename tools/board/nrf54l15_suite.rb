#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The nRF54L15-PDK's board cases: each one run of the runner (nrf54l15.rb)
# with the report the case expects, in order, since a case may rely on
# the image or the memory the one before it left.
#
#   ruby tools/board/nrf54l15_suite.rb --config FILE --firmware DIR --logs DIR
#                                      --smlm PROGRAM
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
# fault case compares the record's return address with the
# instruction's address in the firmware's ELF.
#
# The measurement cases print the figures of a block that passed, each
# labeled nRF54L15; no other run's figures are printed.

require "fileutils"
require "securerandom"
require_relative "board_suite"
require_relative "measurements"
require_relative "nrf54l15"
require_relative "scripted_replay"

module Nrf54l15Suite
  LOCKUP = "00000080" # RESETREAS with the LOCKUP bit alone

  # What the dma firmware checks it received, and what the quiet firmware's
  # stopped receive must not take.
  ANSWER = "0123456789abcdef"

  # console: nil for the runner's own, else a lambda from the console's
  # path to the console the run uses. expect: a lambda from the report and
  # the Context to nil, or to what was wrong.
  Case = Data.define(:name, :firmware, :device, :console, :expect, :seconds) do
    def initialize(seconds: BoardRun::DEFAULT_DEADLINE, **rest) = super
  end

  # What a case's check may use besides its report: the reports of the
  # cases before it by name, its firmware's ELF, smlm for this host, and the directory where smlm's traces are kept.
  Context = Data.define(:earlier, :elf, :smlm, :logs)

  # The console that writes answer once, when the firmware's out line ask
  # arrives; every read and every other write pass through.
  class Answering
    def initialize(console, ask, answer)
      @console = console
      @ask = ask
      @answer = answer
      @lines = Conversation::Lines.new(RunFormat::CONSTANTS.fetch(:line_bytes))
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

  extend BoardSuite
  extend ScriptedReplay
  SCRIPTS = ScriptedReplay::SCRIPTS

  module_function

  # A case over the console answering ask, whose check runs only once the
  # answer was written, so a firmware that never asked, or an ask whose
  # text drifted, fails the case instead of passing it unexercised.
  def answering_case(name, firmware, ask, check)
    console = nil
    open = ->(path) { console = Answering.new(SerialConsole.open(path), ask, ANSWER) }
    expect = ->(r, context) { console&.answered? ? check.call(r, context) : "the firmware's \"#{ask}\" went unanswered" }
    Case.new(name, firmware, nil, open, expect)
  end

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

  # ---- measurements ---------------------------------------------------------

  # The records each firmware writes, a window before the figures taken in it.
  COSTS = ["window wait_1ms", "window wait_10ms", "window wait_50ms",
           "window readings", "figure timestamp", "figure now",
           "window interrupt", "figure compare_to_handler", "figure edge_late",
           "figure idle_wake", "figure idle_device_wake",
           "window transmit", "figure transmit",
           "window receive_arm", "figure receive_arm", "window receive", "figure receive",
           "figure stack_engine"].freeze
  DISPATCH = Measurements.loops("rram", "ram").freeze

  BOARD = "nRF54L15"

  # The events the programs' firmware counts over a run: the RRAM cache's.
  EVENTS = %w[cache_hits cache_misses].freeze

  STRATEGIES = %w[switch goto tail].freeze

  def measured(expected) = Measurements.measured(BOARD, expected)

  def plain_case(name, firmware, expect, seconds: BoardRun::DEFAULT_DEADLINE)
    Case.new(name:, firmware:, device: nil, console: nil, expect:, seconds:)
  end

  def dispatch_case(strategy)
    Case.new("measurements, dispatch by #{strategy}", "dispatch_#{strategy}", nil, nil, measured(DISPATCH))
  end

  def line_case(name, damage, want, firmware: "pass")
    Case.new("line #{name}", firmware, nil, replacing(:start, BoardSuite::DAMAGE.fetch(damage)), not_run(want))
  end

  # The compiled programs' deadline: richards and binary-trees take most of
  # the test, over 6 s each.
  APP_SECONDS = 30

  WATCHDOG_START = ->(_) { RunFormat.line(:start, execution: SecureRandom.hex(8)) }

  CASES = [
    Case.new("pass", "pass", nil, nil, outcome(:passed)),
    Case.new("pass, image held", "pass", nil, nil, method(:held)),
    line_case("truncated", :truncated, :no_block),
    line_case("with a wrong CRC-32", :wrong_crc, :refused),
    line_case("second in its boot", :second_line, :refused),
    line_case("after stale bytes", :stale_bytes, :refused),
    Case.new("line with a wrong CRC-32, seed", "seed_line_unchecked", nil,
             replacing(:start, BoardSuite::DAMAGE.fetch(:wrong_crc)), seed(not_run(:refused))),
    Case.new("restart after the start line", "restart", nil, nil, method(:restart)),
    Case.new("reset before the first ready line", "early_reset", nil, nil, outcome(:passed)),
    Case.new("watchdog running", "watchdog", nil, nil, ->(r, _) { outcome(:watchdog_running).call(r) || watchdog(r) }),
    Case.new("start line with a watchdog running", "watchdog", nil, replacing(:reset, WATCHDOG_START), not_run(:refused)),
    Case.new("fault", "fault", nil, nil, method(:fault)),
    Case.new("fault, seed: the frame read from the handler's stack", "seed_frame_own_stack", nil, nil, seed(method(:fault), /not the instruction's/)),
    Case.new("fault outside the main stack", "fault_outside", nil, nil, method(:frame_outside)),
    Case.new("fault outside the main stack, seed: no range check", "seed_frame_range", nil, nil,
             seed(method(:frame_outside), /not reported missing/)),
    Case.new("lockup", "lockup", nil, nil, method(:lockup)),
    Case.new("stack limit", "stack_limit", nil, nil, method(:stack_limit)),
    Case.new("stack limit, seed: no limit set", "seed_no_stack_limit", nil, nil, method(:overwritten)),
    Case.new("store into the loop in RAM", "loop_store", nil, nil, method(:loop_store)),
    Case.new("store into the loop in RAM, seed: no regions", "seed_loop_store", nil, nil, passed_access("the code in RAM was written")),
    Case.new("call of data", "data_run", nil, nil, method(:data_run)),
    Case.new("call of data, seed: no regions", "seed_data_run", nil, nil, passed_access("data was run")),
    Case.new("another chip configured", "pass", "0000000000000000", nil, method(:other_chip)),
    Case.new("clock and alarm", "clock", nil, nil, outcome(:passed)),
    Case.new("clock and alarm, seed: high half first", "seed_high_first", nil, nil, seed(outcome(:passed))),
    Case.new("clock and alarm, seed: times cut to 52 bits", "seed_cut_time", nil, nil, seed(outcome(:passed))),
    Case.new("doorbell, idle and host loop", "loop", nil, nil, outcome(:passed)),
    Case.new("posting", "post", nil, nil, outcome(:passed)),
    plain_case("compiled programs", "app", outcome(:passed), seconds: APP_SECONDS),
    plain_case("compiled programs, seed: another word expected", "app_seed_wrong_word", failed_at("list: returned")),
    plain_case("compiled programs, seed: the apps never started", "app_seed_no_start", failed_at("list: not ended")),
    plain_case("compiled programs, seed: a heap with room enough", "app_seed_room_enough",
               failed_at("heap_limit_beside_return: ended by"), seconds: APP_SECONDS),
    plain_case("every pin of the board's table", "pins", outcome(:passed), seconds: 15),
    plain_case("every pin, seed: one driven in another's place", "seed_wrong_pin", failed_at("board_pins: with one high"), seconds: 15),
    plain_case("input pins, held by their own pads", "input", outcome(:passed), seconds: 15),
    plain_case("input pins, seed: a handler that rings no doorbell", "seed_input_unrung",
               failed_at("board_input: woken late, us"), seconds: 15),
    plain_case("input pins, seed: the port's other pins left out", "seed_input_alone",
               failed_at("board_input: both changed, one untold"), seconds: 15),
    plain_case("a blinking pin and its end policies", "blink", outcome(:passed), seconds: 15),
    plain_case("a blinking pin, seed: a policy that holds the level", "blink_seed_held",
               failed_at("board_led: changes, not"), seconds: 15),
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
    *SCRIPTS.map { |name, *ends| Case.new("scripted #{name}", "script_#{name}", nil, nil, script(name, *ends)) },
    Case.new("scripted, seed: one record changed", "script_seed_changed", nil, nil, method(:script_seed)),
    answering_case("measurements, costs", "costs", "measure send", measured(COSTS)),
    dispatch_case("switch"),
    dispatch_case("goto"),
    dispatch_case("tail"),
    Case.new("measurements, seed: the counter off for ten ticks", "seed_counter_paused", nil, nil,
             Measurements.method(:refused_window)),
    Case.new("measurements, seed: the counter disabled in Secure state", "seed_cycdiss", nil, nil,
             Measurements.method(:refused_window)),
    Case.new("measurements, seed: the core at 64 MHz", "seed_half_speed", nil, nil, Measurements.method(:refused_window)),
    Case.new("measurements, seed: a stack never painted", "seed_unpainted", nil, nil,
             Measurements.refused(5, "the stack mark misses a frame"))
  ].freeze

  def main(argv)
    on_board(CASES, **suite_options(argv, "nrf54l15_suite.rb")) ? 0 : 1
  end

  # The cases run in order on the board config names, each its firmware
  # PREFIX_<case>.elf; whether each was as expected.
  def on_board(cases, config:, firmware:, logs:, smlm: nil, prefix: "nrf54l15")
    config = Nrf54l15.config(BoardRun.config_text(config))
    reports = {}
    failures = cases.count do |c|
      elf = File.join(firmware, "#{prefix}_#{c.firmware}.elf")
      report = Nrf54l15::Run.new(config: c.device ? config.with(device: c.device) : config, elf:, logs:, deadline: c.seconds,
                                 console: c.console || SerialConsole.method(:open)).call
      context = Context.new(earlier: reports.dup.freeze, elf:, smlm:, logs:)
      wrong = c.expect.call(report, context)
      puts verdict(c.name, wrong)
      puts Nrf54l15.describe(report)
      reports[c.name] = report
      !wrong.nil?
    end
    puts "#{cases.size - failures} of #{cases.size} cases as expected"
    failures.zero?
  end
end

exit Nrf54l15Suite.main(ARGV) if $PROGRAM_NAME == __FILE__
