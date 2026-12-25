#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The Zephyr port's board cases on the nRF54L15-PDK: each one run of the
# board's runner (nrf54l15.rb) with the report the case expects.
#
#   ruby tools/board/zephyr_nrf54l15_suite.rb --config FILE --firmware DIR
#                                             --logs DIR --smlm PROGRAM
#
# DIR holds the port's test firmwares (zephyr_<case>.elf and their .build
# files). Everything else is as the bare-metal port's suite has it
# (nrf54l15_suite.rb). A seed is a firmware with one part of the port or of
# its configuration broken, which its case must refuse, and for its reason.

require_relative "nrf54l15_suite"

module ZephyrNrf54l15Suite
  S = Nrf54l15Suite

  module_function

  # The run failed, and by the line that pattern matches.
  def failed_by(pattern)
    lambda do |report, _context|
      wrong = S.outcome(:failed).call(report)
      wrong || (S.outs(report).any?(pattern) ? nil : "no line #{pattern.inspect}")
    end
  end

  # The block began and never ended, and the last case to pass was the one
  # named, or none: an engine that sleeps through its wake writes nothing more.
  def stuck_behind(name)
    lambda do |report, _context|
      wrong = S.outcome(:interrupted).call(report)
      return wrong if wrong

      last = S.outs(report).filter_map { _1[/\A(\w+) ok\z/, 1] }.last
      last == name ? nil : "stuck behind #{last.inspect}, not #{name.inspect}"
    end
  end

  # Faulted, with the kernel's reason.
  def faulted(reason)
    lambda do |report, _context|
      S.outcome(:faulted).call(report) ||
        (S.word(report, "fault reason") == reason ? nil : "not the kernel's reason #{reason}")
    end
  end

  def plain(name, seconds: 20) = S.plain_case(name, name, S.outcome(:passed), seconds:)

  # Passed, and the engine thread's stack never deeper than the bound that the
  # build wrote beside the firmware.
  def bounded(name, seconds: 20)
    check = lambda do |report, context|
      wrong = S.outcome(:passed).call(report)
      next wrong if wrong

      stack = "#{context.elf}.stack"
      bound = File.file?(stack) && File.read(stack)[/bound (\d+) bytes/, 1]
      deepest = S.outs(report).filter_map { _1[/\Astack: deepest (\h{8})\z/, 1] }.first
      next "no bound or no mark of the stack" unless bound && deepest

      deepest.hex <= bound.to_i ? nil : "the stack went #{deepest.hex} bytes deep, past its bound of #{bound}"
    end
    S.plain_case(name, name, check, seconds:)
  end

  # The run says that the core let it, and did not fault.
  def let_pass(line)
    ->(report, _context) { S.outcome(:failed).call(report) || (S.outs(report).include?(line) ? nil : "no line #{line.inspect}") }
  end
  def seed(name, firmware, check) = S.plain_case("seed: #{name}", "seed_#{firmware}", check, seconds: 10)

  # A seed in what the runtime's compiler builds, not in the firmware around it.
  def broken(name, firmware, check) = S.plain_case("seed: #{name}", firmware, check, seconds: 60)

  # The same cases in firmwares that advertise while each runs.
  RADIO = [
    plain("radio_clock"), plain("radio_wake"), plain("radio_post"), plain("radio_tick"),
    bounded("radio_app", seconds: S::APP_SECONDS), bounded("radio_float", seconds: 60), bounded("radio_lights", seconds: 60),
    bounded("radio_pins", seconds: 60), bounded("radio_analog", seconds: 60),
    *S::SCRIPTS.map { |name, *ends| S.plain_case("scripted #{name}, on air", "radio_script_#{name}", S.script(name, *ends)) },
    plain("radio_masked", seconds: 90), plain("radio_stop", seconds: 320),
    S.plain_case("an undefined instruction, on air", "radio_fault", faulted(0x24)),
    S.plain_case("seed: a clock that masks interrupts for longer than the radio allows", "radio_seed_lock", faulted(3), seconds: 10),
    S.plain_case("seed: a clock that leaves the radio too little", "radio_seed_hold",
                 failed_by(/\Amasked: longer than the radio allows/), seconds: 90),
    S.plain_case("seed: settings in a loaded program's range", "radio_seed_settings",
                 failed_by(/\Aradio: settings outside of the storage/), seconds: 10)
  ].freeze

  CASES = [
    plain("clock"), plain("wake"), plain("post"), plain("tick"), bounded("app", seconds: S::APP_SECONDS),
    bounded("float", seconds: 60),
    *S::SCRIPTS.map { |name, *ends| S.plain_case("scripted #{name}", "script_#{name}", S.script(name, *ends)) },
    S.plain_case("scripted, seed: one record changed", "script_seed_changed", S.method(:script_seed)),
    S.plain_case("an undefined instruction", "fault", faulted(0x24)),
    *RADIO,
    S.plain_case("a stack overrun", "stack", faulted(2)),
    S.plain_case("a store into the loop", "loop_store", faulted(0x13)),
    S.plain_case("a call of data", "data_run", faulted(0x14)),
    S.plain_case("seed: a store into the loop, no protection", "seed_unprotected_loop_store",
                 let_pass("the code in RAM was written"), seconds: 10),
    S.plain_case("seed: a call of data, no protection", "seed_unprotected_data_run", let_pass("data was run"), seconds: 10),
    seed("a handler that changes a register", "registers", failed_by(/\Aregisters_hold: changed, register 00000014/)),
    seed("a routine of the library that flushes", "helper", failed_by(/\Afloat_steps: holds/)),
    seed("an idle that never sees the doorbell", "idle", stuck_behind(nil)),
    seed("an idle that tests the doorbell and sleeps in two steps", "window", stuck_behind("thread_in_the_window")),
    seed("a handler's post dropped", "post", stuck_behind(nil)),
    seed("an alarm that drops a passed time", "alarm", failed_by(/\Apassed_time_stops: no stop/)),
    bounded("lights", seconds: 60),
    broken("a wave's period and pulse exchanged", "lights_exchanged", faulted(4)),
    broken("a level one step short of its period", "lights_level_short", failed_by(/\A(beat|levels): an edge lost/)),
    broken("a new period written under a wave", "lights_period_at_once", failed_by(/\Aperiod_sweep: /)),
    bounded("pins", seconds: 60),
    broken("a change behind the look, not told", "pins_change_untold", failed_by(/\Achange_in_a_read: not told/)),
    broken("an input's end that leaves its asking", "pins_reset_keeps", failed_by(/\Asignals: asked after the end/)),
    broken("a report that rings no doorbell", "pins_unrung", failed_by(/\Afollows: woken late/)),
    bounded("analog", seconds: 60),
    seed("a converter connected to another pad", "input", failed_by(/\Arails: (ground|the supply) read as/)),
    seed("a thread at the engine's priority", "thread", failed_by(/\Athread not in the list: seed/)),
    seed("the engine at another priority", "priority", failed_by(/\Athread not in the list: smlmicro/))
  ].freeze

  def main(argv)
    S.on_board(CASES, **S.suite_options(argv, "zephyr_nrf54l15_suite.rb"), prefix: "zephyr") ? 0 : 1
  end
end

exit ZephyrNrf54l15Suite.main(ARGV) if $PROGRAM_NAME == __FILE__
