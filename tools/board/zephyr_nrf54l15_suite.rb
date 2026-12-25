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
  def seed(name, firmware, check) = S.plain_case("seed: #{name}", "seed_#{firmware}", check, seconds: 10)

  CASES = [
    plain("clock"), plain("wake"), plain("post"), plain("tick"), plain("app", seconds: S::APP_SECONDS),
    *S::SCRIPTS.map { |name, *ends| S.plain_case("scripted #{name}", "script_#{name}", S.script(name, *ends)) },
    S.plain_case("scripted, seed: one record changed", "script_seed_changed", S.method(:script_seed)),
    S.plain_case("an undefined instruction", "fault", faulted(0x24)),
    S.plain_case("a stack overrun", "stack", faulted(2)),
    seed("an idle that never sees the doorbell", "idle", stuck_behind(nil)),
    seed("an idle that tests the doorbell and sleeps in two steps", "window", stuck_behind("thread_in_the_window")),
    seed("a handler's post dropped", "post", stuck_behind(nil)),
    seed("an alarm that drops a passed time", "alarm", failed_by(/\Apassed_time_stops: no stop/)),
    seed("a thread at the engine's priority", "thread", failed_by(/\Athread not in the list: seed/)),
    seed("the engine at another priority", "priority", failed_by(/\Athread not in the list: smlmicro/))
  ].freeze

  def main(argv)
    S.on_board(CASES, **S.suite_options(argv, "zephyr_nrf54l15_suite.rb"), prefix: "zephyr") ? 0 : 1
  end
end

exit ZephyrNrf54l15Suite.main(ARGV) if $PROGRAM_NAME == __FILE__
