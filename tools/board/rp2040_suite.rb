#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The KB2040's board cases: each one run of the runner (rp2040.rb) with the
# report the case expects, in order.
#
#   ruby tools/board/rp2040_suite.rb --config FILE --firmware DIR --logs DIR
#                                    --smlm PROGRAM
#
# DIR holds the port's test firmwares (rp2040_<case>.elf and their .build
# files). Every report is printed; the suite exits 1 when one is not what its
# case expects, and starts no case on a board that needs a hand. The first
# two cases are the way back itself, by the run deadline and on request.
#
# A case that expects no result asks for positive observations: what the
# firmware said or left in its record in SRAM before it stopped, and the
# board back in BOOTSEL the declared way within the declared seconds of its
# load. A firmware with no console leaves the record; its reset reason tells
# a watchdog's expiry from the fault handler's forced reset.
#
# The scripted cases compare the trace a block carries with the one smlm
# (PROGRAM, built for this host) writes for the same schedule.

require_relative "board_suite"
require_relative "measurements"
require_relative "rp2040"
require_relative "scripted_replay"

module Rp2040Suite
  # run: the runner's own arguments of the case (deadline, unasked, witness,
  # console); expect: a check of the report and the Context.
  Case = Data.define(:name, :firmware, :run, :expect)

  extend BoardSuite
  extend ScriptedReplay
  SCRIPTS = ScriptedReplay::SCRIPTS

  # The reset reasons the watchdog rule reads: the timer's expiry, and the
  # forced reset of the fault handler.
  EXPIRED = 1
  FORCED = 2

  # Seconds from a load within which each way back ends. A fault's comes
  # sooner than the 8.4 s of a watchdog's period, an expiry's after it. A
  # firmware with no console hangs at once, or feeds for its run deadline of
  # 3 s first; one with a console has run for up to a few seconds.
  AT_ONCE = (0.0..5.0)
  AFTER_A_PERIOD = (8.0..10.5)
  AFTER_A_SHORT_RUN = (11.0..14.0)
  AFTER_A_TEST = (8.0..16.0)
  # The same with the tick from the ring oscillator, which no figure states.
  EARLY = (8.0..30.0)
  # The console firmware's run deadline of 30 s and then a period.
  AFTER_THE_DEADLINE = (35.0..45.0)

  module_function

  # A board that did not come back is wrong whatever the run's result.
  def came_back(report)
    s = report.session
    return "the board is not in BOOTSEL: #{s.state}#{": #{s.why}" if s.why}" if s.state != :bootsel

    s.why
  end

  # A case whose board comes back when asked: one that came back before has
  # hung or faulted, whatever its test expected.
  def plain_case(name, firmware, expect, **run)
    returning_case(name, firmware, ->(r, c) { expect.call(r, c) || (r.session.back == :asked ? nil : "back with no request") }, **run)
  end

  def returning_case(name, firmware, expect, seconds: BoardRun::DEFAULT_DEADLINE, **run)
    Case.new(name:, firmware:, run: { deadline: seconds, **run }, expect: ->(r, c) { came_back(r) || expect.call(r, c) })
  end

  # The board back with no request, within the window.
  def unasked(report, window)
    s = report.session
    return "back only when asked" unless s.back == :unasked
    return nil if window.cover?(s.back_seconds)

    format("back after %.1f s, not within %s s", s.back_seconds, window)
  end

  # A firmware with no console: its last progress mark, its one start (none
  # when it hung before its third phase), the reason it was sent to BOOTSEL
  # for, and its value.
  def record_case(name, firmware, progress:, reason:, within:, starts: 1, value: nil)
    expect = lambda do |report, _|
      w = report.session.witness
      wrong = { starts: [w.starts, starts], progress: [w.progress, progress], "reset reason": [w.sent_for, reason] }
              .find { |_, (got, want)| got != want }
      next "#{wrong[0]} #{wrong[1][0].inspect}, not #{wrong[1][1]}" if wrong
      next format("value %08x", w.value) unless value.nil? || value.call(w.value)

      unasked(report, within)
    end
    returning_case(name, firmware, expect, witness: true)
  end

  # A run that must give no result and come back alone: its test ran as far
  # as the out line, and the block never closed.
  def hung_after(line, within)
    lambda do |report, _ = nil|
      outcome(:interrupted).call(report) || (outs(report).any?(line) ? nil : "it never wrote #{line.inspect}") ||
        unasked(report, within)
    end
  end

  def deadline(report, _context = nil) = outcome(:passed).call(report) || unasked(report, AFTER_THE_DEADLINE)

  def line_case(name, damage, want)
    plain_case("line #{name}", "console", not_run(want), seconds: 5,
                                                         console: replacing(:start, BoardSuite::DAMAGE.fetch(damage)))
  end

  # The cross-check of the clocks: SysTick's cycles at 125 MHz over 10000 us of
  # the timer, one of its ticks either way.
  CYCLES = 1_250_000
  TICK = 125

  # The long idle of the clock's test, and the compiled programs' runs.
  LONG = 40

  BOARD = "RP2040"

  # The dispatch strategies the core's build offers, and the events the
  # programs' firmware counts over a run: the flash cache's.
  STRATEGIES = %w[switch goto].freeze
  EVENTS = %w[cache_hits cache_misses].freeze

  def measured(expected) = Measurements.measured(BOARD, expected)

  CASES = [
    record_case("healthy to its run deadline", "healthy", progress: 1, reason: EXPIRED, within: AFTER_A_SHORT_RUN),
    plain_case("console", "console", outcome(:passed)),
    returning_case("console, to its run deadline", "console", method(:deadline), unasked: true),
    record_case("hang", "hang", progress: 1, reason: EXPIRED, within: AFTER_A_PERIOD),
    record_case("hang in a handler, interrupts masked", "handler_hang", progress: 3, reason: EXPIRED, within: AFTER_A_PERIOD),
    record_case("hang before the crystal's start", "early_hang", progress: 0, starts: 0, reason: EXPIRED, within: EARLY),
    record_case("fault", "fault", progress: 1, reason: FORCED, within: AT_ONCE),
    record_case("fault, seed: the load aligned", "fault_aligned", progress: 2, reason: EXPIRED, within: AFTER_A_PERIOD),
    record_case("read in the guard", "guard", progress: 1, reason: FORCED, within: AT_ONCE),
    record_case("read in the guard, seed: the guard off", "seed_guard_off", progress: 2, reason: EXPIRED, within: AFTER_A_PERIOD,
                                                                            value: :zero?.to_proc),
    record_case("stack overrun", "overrun", progress: 1, reason: FORCED, within: AT_ONCE),
    record_case("stack overrun, seed: the stack above data", "overrun_above", progress: 2, reason: EXPIRED, within: AFTER_A_PERIOD,
                                                                              value: :positive?.to_proc),
    record_case("clock rate", "clocks", progress: 2, reason: EXPIRED, within: AFTER_A_SHORT_RUN,
                                        value: ->(v) { (v - CYCLES).abs <= TICK }),
    line_case("truncated", :truncated, :no_block),
    line_case("with a wrong CRC-32", :wrong_crc, :refused),
    line_case("second in its boot", :second_line, :refused),
    line_case("after stale bytes", :stale_bytes, :refused),
    plain_case("doorbell, idle and host loop", "loop", outcome(:passed)),
    plain_case("posting", "post", outcome(:passed)),
    plain_case("clock, alarm and a long idle", "clock", outcome(:passed), seconds: LONG),
    plain_case("clock, seed: a passed time unseen", "seed_passed_unseen", failed_at("passed_time: no stop"), seconds: LONG),
    plain_case("clock, seed: a lap unseen", "seed_lap_unseen", failed_at("lap_ahead: not armed again"), seconds: LONG),
    returning_case("long idle, seed: the sleep unbounded", "seed_sleep_unbounded", hung_after(/\Areplaced ok\z/, AFTER_A_TEST), unasked: true),
    plain_case("the stop's exchange", "exchange", outcome(:passed), seconds: LONG),
    plain_case("the stop's exchange, seed: interrupts on", "seed_exchange_unmasked", failed_at("exchange_keeps_request: stop lost"), seconds: LONG),
    plain_case("float vectors through the runtime's steps", "float_steps", outcome(:passed)),
    plain_case("float vectors, seed: another word expected", "seed_float_word", failed_at("float_steps: holds")),
    plain_case("compiled programs", "app", outcome(:passed), seconds: LONG),
    plain_case("compiled programs, seed: another word expected", "app_seed_wrong_word", failed_at("list: returned")),
    plain_case("compiled programs, seed: the apps never started", "app_seed_no_start", failed_at("list: not ended")),
    plain_case("compiled programs, seed: a heap with room enough", "app_seed_room_enough",
               failed_at("heap_limit_beside_return: ended by"), seconds: LONG),
    plain_case("a blinking pin and its end policies", "blink", outcome(:passed)),
    plain_case("what programs that state no size take", "default_memory", outcome(:passed)),
    plain_case("a blinking pin, seed: a policy that holds the level", "blink_seed_held", failed_at("board_led: changes, not")),
    plain_case("every pin of the board's table", "pins", outcome(:passed)),
    plain_case("every pin, seed: one driven in another's place", "seed_wrong_pin", failed_at("board_pins: with one high")),
    plain_case("the color LED's signal and the rainbow", "color_led", outcome(:passed)),
    plain_case("the color LED, seed: pulses too short", "seed_fast_pulses", failed_at("alone: a pulse out of tolerance")),
    plain_case("the color LED, seed: a latch time cut short", "seed_short_latch", failed_at("alone: the latch cut short")),
    plain_case("PWM outputs, every pulse measured", "pwm", outcome(:passed)),
    plain_case("PWM outputs, seed: a high time one count longer", "seed_high_one_off", failed_at("board_pwm: asked, period")),
    plain_case("PWM outputs, seed: a period written under a pulse", "seed_wave_at_once",
               failed_at("board_pwm: a pulse of neither wave, cycles", "board_pwm: a period cut short, cycles")),
    plain_case("input pins, driven by their own pads", "input", outcome(:passed)),
    plain_case("input pins, seed: a handler that rings no doorbell", "seed_input_unrung",
               failed_at("board_input: woken late, us")),
    plain_case("analog inputs at the rails", "analog", outcome(:passed)),
    plain_case("analog inputs, seed: the converter's own count", "seed_analog_count", failed_at("board_analog: a rail read as")),
    plain_case("analog inputs, seed: another board's reference", "seed_analog_reference",
               failed_at("board_analog: a rail in microvolts")),
    plain_case("analog inputs, seed: a wait for the converter's flag", "seed_analog_unbounded",
               failed_at("board_analog: an overdue read takes, cycles")),
    plain_case("analog inputs, seed: a start while another conversion runs", "seed_analog_overdue",
               failed_at("board_analog: another input's answer")),
    returning_case("compiled programs, seed: the engine hangs", "seed_engine_hang", hung_after(/\Alist ok\z/, AFTER_A_TEST)),
    *SCRIPTS.map { |name, *ends| plain_case("scripted #{name}", "script_#{name}", script(name, *ends)) },
    plain_case("scripted, seed: one record changed", "script_seed_changed", method(:script_seed))
  ].freeze

  def main(argv) = on_board(CASES, **suite_options(argv, "rp2040_suite.rb")) ? 0 : 1

  # The cases run on the attached board; whether each was as expected.
  def on_board(cases, config:, firmware:, logs:, smlm: nil)
    config = Rp2040.config(BoardRun.config_text(config))
    run_cases(cases, prefix: "rp2040_", firmware:, smlm:, logs:) do |c, elf|
      Rp2040::Run.new(config:, elf:, logs:, **c.run).call.tap { puts Rp2040.describe(_1) }
    end
  rescue BoardRun::Refusal, Errno::ENOENT, Errno::EACCES, Errno::EISDIR => e
    puts Rp2040.describe(BoardRun::Report.not_run(Rp2040::Session.refused(e.message)))
    false
  end
end

exit Rp2040Suite.main(ARGV) if $PROGRAM_NAME == __FILE__
