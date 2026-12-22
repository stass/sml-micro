#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The nRF54L15-PDK's board cases: each one run of the runner (nrf54l15.rb)
# with the report the case expects, in order, since a case may rely on
# the image the one before it left.
#
#   ruby tools/board/nrf54l15_suite.rb --config FILE --firmware DIR --logs DIR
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

require "optparse"
require "securerandom"
require_relative "nrf54l15"

module Nrf54l15Suite
  LOCKUP = "00000080" # RESETREAS with the LOCKUP bit alone

  # console: nil for the runner's own, else a lambda from the console's
  # path to the console the run uses.
  Case = Data.define(:name, :firmware, :device, :console, :expect)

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

  # The console with DTR cleared after it is opened, which the debugger's
  # serial port needs asserted before it drives the lines.
  class WithoutDtr < Nrf54l15::SerialConsole
    TIOCCDTR = 0x2000_7478 # _IO('t', 120), macOS and FreeBSD
    TIOCMBIC = 0x5417      # Linux, with the modem bits to clear
    TIOCM_DTR = 0x002

    def self.open(path) = super.tap(&:clear_dtr)

    def clear_dtr
      if RUBY_PLATFORM.include?("linux")
        @io.ioctl(TIOCMBIC, [TIOCM_DTR].pack("i"))
      else
        @io.ioctl(TIOCCDTR)
      end
    end
  end

  module_function

  def replacing(kind, damage)
    ->(path) { Replacing.new(Nrf54l15::SerialConsole.open(path), kind, damage) }
  end

  # The runner's line with the last digit of its CRC-32 changed.
  def wrong_crc(line) = line.sub(/.(?=\n\z)/) { _1 == "0" ? "1" : "0" }

  DAMAGE = {
    truncated: ->(line) { line.byteslice(0, line.bytesize - 4) },
    wrong_crc: method(:wrong_crc),
    second_line: ->(line) { wrong_crc(line) + line },
    stale_bytes: ->(line) { "xx#{line}" }
  }.freeze

  def outcome(want) = ->(r) { r.outcome == want ? nil : "#{r.outcome}, not #{want}" }

  def parsed(report) = report.shown.filter_map { RunFormat.parse(_1.escaped) }

  def shown(report) = parsed(report).select { _1.kind == :ready }

  def began?(report) = report.block.any? { RunFormat.parse(_1.escaped.delete_suffix('\x0A'))&.kind == :begin }

  # A damaged line is refused or never read, and the test does not run:
  # no begin line arrives.
  def not_run(want) = ->(r) { outcome(want).call(r) || (began?(r) ? "the test ran" : nil) }

  # The seed's run: the firmware that skips the checksum runs its test on
  # the damaged line, which the case's own check finds wrong.
  def seed(check) = ->(r) { began?(r) && check.call(r) ? nil : "the seed went unnoticed: #{r.outcome}" }

  # The watchdog's own reset, shown after the boot that found it running.
  def watchdog(report)
    readies = shown(report)
    running = readies.index { _1.values[:watchdog] == "1" }
    return "no ready line reported a watchdog running" if running.nil?
    return "no ready line after it reported the watchdog stopped" if readies[running..].none? { _1.values[:watchdog] == "0" }

    nil
  end

  # The restart's own ready line, after the one the start line followed.
  def restart(report)
    lines = parsed(report)
    ack = lines.rindex { _1.kind == :ack }
    readies = ack ? lines[ack..].count { _1.kind == :ready } : 0
    outcome(:restart).call(report) || (readies >= 2 ? nil : "the extra ready line was not shown")
  end

  def lockup(report)
    case report.outcome
    when :restart
      shown(report).last&.values&.fetch(:reasons) == LOCKUP ? nil : "a restart not reporting the lockup"
    when :interrupted then nil # the begin line, and nothing after it
    else "#{report.outcome}, not a restart or a block begun and never ended"
    end
  end

  def held(report)
    outcome(:passed).call(report) || (report.session.load_attempted ? "the held image was loaded again" : nil)
  end

  def other_chip(report)
    session = report.session
    session.state == :needs_hand && !session.load_attempted ? nil : "#{session.state}, load attempted #{session.load_attempted}"
  end


  def line_case(name, damage, want, firmware: "pass")
    Case.new("line #{name}", firmware, nil, replacing(:start, DAMAGE.fetch(damage)), not_run(want))
  end

  WATCHDOG_START = ->(_) { RunFormat.line(:start, execution: SecureRandom.hex(8)) }

  CASES = [
    Case.new("pass", "pass", nil, nil, outcome(:passed)),
    Case.new("pass, image held", "pass", nil, nil, method(:held)),
    Case.new("DTR not asserted", "pass", nil, WithoutDtr.method(:open), outcome(:no_ready)),
    line_case("truncated", :truncated, :no_block),
    line_case("with a wrong CRC-32", :wrong_crc, :refused),
    line_case("second in its boot", :second_line, :refused),
    line_case("after stale bytes", :stale_bytes, :refused),
    Case.new("line with a wrong CRC-32, seed", "seed_line_unchecked", nil,
             replacing(:start, DAMAGE.fetch(:wrong_crc)), seed(not_run(:refused))),
    Case.new("restart after the start line", "restart", nil, nil, method(:restart)),
    Case.new("reset before the first ready line", "early_reset", nil, nil, outcome(:passed)),
    Case.new("watchdog running", "watchdog", nil, nil, ->(r) { outcome(:watchdog_running).call(r) || watchdog(r) }),
    Case.new("start line with a watchdog running", "watchdog", nil, replacing(:reset, WATCHDOG_START), not_run(:refused)),
    Case.new("fault", "fault", nil, nil, outcome(:faulted)),
    Case.new("lockup", "lockup", nil, nil, method(:lockup)),
    Case.new("another chip configured", "pass", "0000000000000000", nil, method(:other_chip))
  ].freeze

  def main(argv)
    options = {}
    OptionParser.new do |o|
      o.on("--config FILE") { options[:config] = _1 }
      o.on("--firmware DIR") { options[:firmware] = _1 }
      o.on("--logs DIR") { options[:logs] = _1 }
    end.parse!(argv)
    abort "nrf54l15_suite.rb: give --config, --firmware and --logs" unless options.size == 3

    config = Nrf54l15.config(File.binread(options[:config], Nrf54l15::CONFIG_BYTES + 1) || "")
    failures = CASES.count do |c|
      elf = File.join(options[:firmware], "nrf54l15_#{c.firmware}.elf")
      report = Nrf54l15::Run.new(config: c.device ? config.with(device: c.device) : config,
                                 elf:, logs: options[:logs],
                                 console: c.console || Nrf54l15::SerialConsole.method(:open)).call
      wrong = c.expect.call(report)
      puts "== #{c.name}: #{wrong ? "WRONG: #{wrong}" : 'as expected'}"
      puts Nrf54l15.describe(report)
      !wrong.nil?
    end
    puts "#{CASES.size - failures} of #{CASES.size} cases as expected"
    failures.zero? ? 0 : 1
  end
end

exit Nrf54l15Suite.main(ARGV) if $PROGRAM_NAME == __FILE__
