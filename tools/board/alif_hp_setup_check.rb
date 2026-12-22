#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The Alif DevKit's setup check: whether the board a host's configuration
# names boots the park image on its HP core, the state its test runs start
# from.
#
#   ruby tools/board/alif_hp_setup_check.rb --config FILE --park BIN --logs DIR
#
# BIN is the park image as the port's build wrote it. The check makes a
# run's refusals and holds a run's locks. Then one debugger process halts
# the core, saves as many bytes from the base of ITCM as the image has, and
# lets the core run on: it loads nothing and asks for no reset. Only bytes
# equal to the image are a board that is set up, and they are compared only
# when the debugger's output reads clean. After any other output the chip
# may have been reset, by the debugger's own doing, and the report says so
# and gives no verdict. An HP that answers proves nothing by itself, since a
# board that ran any other image answers too: a test run leaves its own
# image in ITCM until the next cold boot.
#
# There is one attempt and no pulse. The program exits 0 only for a board
# that is set up.

require "optparse"
require_relative "alif_hp_command"

module AlifHp
  # The check's report. verdict: :set_up, :other_image, or :none when the
  # check ended before it could tell; why, nil when there is nothing to say;
  # predecessor, whether an earlier command left its mark; reading, the
  # JLink::Reading of the debugger's output, nil when no debugger process
  # was started; and the log of that output.
  SetupReport = Data.define(:verdict, :why, :predecessor, :reading, :debugger_log) do
    def self.none(why, predecessor: false, reading: nil)
      new(verdict: :none, why:, predecessor:, reading:, debugger_log: nil)
    end

    def set_up? = verdict == :set_up
  end

  OTHER_IMAGE = "the HP's memory does not hold the park image, which a test run also leaves so: " \
                "if one ran since the last cold boot, cold-boot the board and check again"

  # One check. park: the path of the park image. The rest is a command's.
  class SetupCheck < Command
    def initialize(park:, **command)
      super(name: "setup-check", **command)
      @park = park
      @reading = nil
    end

    private

    def work(tool)
      park = park_image
      checked = check_host(tool)
      held = nil
      outcome = debug("check") do |dir|
        File.binwrite(File.join(dir, JLink::SETUP), checked.setup)
        @reading = JLink::Reading::UNKNOWN
        start(tool, dir, park.bytesize).tap { held = read_check(_1, checked.qualification, dir, park) }
      end
      if outcome.missing
        @reading = nil
        raise Refusal, NOT_STARTED
      end
      verdict(held)
    end

    def start(tool, dir, bytes) = @config.jlink.check(serial: @config.probe, dir:, tool:, bytes:)

    # The comparison of the bytes saved with the park image, nil when the
    # output does not read clean.
    def read_check(outcome, qualification, dir, park)
      @reading = reading_of(outcome, qualification, checked: park.bytesize)
      compare(File.join(dir, JLink::READ_BACK), park) if @reading.clean?
    end

    def verdict(held)
      case held
      when nil then none("the debugger's output does not read clean: #{AlifHp.cause(@reading)}")
      when :verified then none(nil).with(verdict: :set_up)
      when :failed then none(OTHER_IMAGE).with(verdict: :other_image)
      else none("the debugger saved no whole copy of the HP's memory")
      end
    end

    def park_image
      bytes = read(@park, "the park image", ITCM.size)
      raise Refusal, "the park image #{@park} is empty or larger than ITCM" unless (1..ITCM.size).cover?(bytes.bytesize)

      bytes
    end

    def none(why) = SetupReport.none(why, predecessor: @predecessor, reading: @reading)
    def ended(why, **) = none(why)
    def interrupted = none("the check was interrupted")
    def with_log(report, path) = report.with(debugger_log: path)
  end

  module_function

  VERDICTS = { set_up: "set up: the HP holds the park image", other_image: "not set up", none: "no verdict on the board" }.freeze

  # The report as text; what the debugger printed is never in it.
  def describe_setup(report)
    out = ["setup: #{VERDICTS.fetch(report.verdict)}#{": #{report.why}" if report.why}"]
    out << PREDECESSOR if report.predecessor
    out << "check: #{report.reading ? AlifHp.reading_text(report.reading) : 'no debugger process was started'}"
    out << "debugger's output: #{report.debugger_log}" if report.debugger_log
    out.join("\n")
  end

  # Written out before it returns, as a run's report is.
  def print_setup(report)
    $stdout.puts describe_setup(report)
    $stdout.flush
  end

  def setup_status(report) = report.set_up? ? 0 : 1

  def setup_check(argv)
    options = {}
    OptionParser.new do |o|
      %i[config park logs].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } }
    end.parse!(argv)
    abort "alif_hp_setup_check.rb: give --config, --park and --logs" unless options.size == 3

    config = AlifHp.config(BoardRun.config_text(options[:config]))
    setup_status(SetupCheck.new(config:, park: options[:park], logs: options[:logs]).call { print_setup(_1) })
  rescue Refusal, Errno::ENOENT, Errno::EACCES, Errno::EISDIR => e
    print_setup(SetupReport.none(e.message))
    1
  end
end

exit AlifHp.setup_check(ARGV) if $PROGRAM_NAME == __FILE__
