# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the Alif DevKit's setup check, with the debugger replaced by
# a stand-in that saves the bytes and prints the output a case names; the
# clean output is the recorded transcript of a check. Seeded checks and an
# invocation, each with one rule broken, show that the cases catch it.

require "minitest/autorun"
require_relative "alif_hp_host"
require_relative "alif_hp_setup_check"

class TestAlifHpSetupCheck < Minitest::Test
  include AlifHpHost

  PARK = ("park" * 17 + "\0\1").b.freeze

  # A debugger that saves these bytes, none when nil, and answers so.
  def saving(bytes, output: CHECKED, status: 0)
    lambda do |dir, _|
      File.binwrite(File.join(dir, JLink::READ_BACK), bytes) if bytes
      [status, output]
    end
  end

  def check(load: saving(PARK), park: PARK, check_class: AlifHp::SetupCheck, **handed)
    path = File.join(@dir, "park.bin").tap { File.binwrite(_1, park) }
    tool = @calls = Tool.new(load:, **handed.slice(:list))
    options = { config: config, park: path, logs: @logs, tool:, locks: File.join(@dir, "locks") }
    check_class.new(**options, **handed.except(:list)).call do |report|
      @text = AlifHp.describe_setup(report)
      yield if block_given?
    end
  end

  def test_only_the_park_image_is_a_board_set_up
    report = check
    assert_equal [:set_up, nil, true], [report.verdict, report.why, report.reading.clean?]
    assert_equal "setup: set up: the HP holds the park image\n" \
                 "check: clean, the debugger's output names no reset\ndebugger's output: #{report.debugger_log}", @text
    other = check(load: saving(PARK.sub("p", "q")))
    assert_equal [:other_image, true], [other.verdict, other.reading.clean?]
    assert_match(/^setup: not set up/, @text)
    [nil, PARK[..-2], "#{PARK}\0"].each { |bytes| assert_equal :none, check(load: saving(bytes)).verdict }
    assert check(load: saving(PARK.sub("p", "q")), check_class: AnsweringCheck).set_up?, "the seed went unnoticed"
  end

  # Takes an HP that answered for a board that is set up.
  class AnsweringCheck < AlifHp::SetupCheck
    def compare(...) = :verified
  end

  # The bytes saved are the park image's, whatever the output says.
  def test_no_verdict_on_an_output_that_is_not_clean
    { saving(PARK, output: FAILED, status: 1) => /did not answer on the expected debug port/,
      saving(PARK, status: 1) => /cause is unknown/,
      saving(PARK, output: CHECKED.lines.first(40).join) => /cause is unknown/,
      saving(PARK, output: CHECKED.sub("Reading 70", "Reading 71")) => /cause is unknown/,
      ->(_, _) { :timeout } => /cause is unknown/,
      ->(_, _) { :unreaped } => /did not exit/ }.each do |load, why|
      report = check(load:)
      assert_equal [:none, false], [report.verdict, report.reading.clean?]
      assert_match why, report.why
      assert_match(/^check: the chip may have been reset$/, @text)
      assert_equal 1, @calls.debugger.size, "one attempt and no pulse"
    end
    seeded = check(load: saving(PARK, status: 1), check_class: UnreadCheck)
    assert seeded.set_up?, "the seed went unnoticed"
  end

  # Compares whatever the output says.
  class UnreadCheck < AlifHp::SetupCheck
    def read_check(_outcome, _qualification, dir, park) = compare(File.join(dir, JLink::READ_BACK), park)
  end

  def test_refusals_touch_nothing
    absent = File.join(@dir, "none")
    { { park: "" } => /empty or larger than ITCM/, { park: "\0" * (AlifHp::ITCM.size + 1) } => /empty or larger/,
      { config: config(jlink: nil) } => /software is missing/, { setup_file: absent } => /setup file .* is absent/,
      { config: config(qualification: absent) } => /qualification record .* is absent/,
      { config: config(AbsentConfig) } => /console .* is absent/, { list: [0, ""] } => /is not attached/,
      { logs: __dir__ } => /inside the tree/ }.each do |changed, why|
      report = check(**changed)
      assert_equal [:none, nil], [report.verdict, report.reading]
      assert_match why, report.why
      assert_empty @calls.debugger
      assert_match(/^check: no debugger process was started$/, @text)
    end
  end

  def test_a_debugger_that_could_not_start_touched_nothing
    listing = Tool.new
    missing = lambda do |argv, *rest, **options|
      next listing.call(argv, *rest, **options) if argv.first == "ioreg"

      ToolRun::Outcome.new(argv:, status: nil, timed_out: false, missing: true, output: "".b, truncated: false)
    end
    report = check(tool: missing)
    assert_equal [:none, nil], [report.verdict, report.reading]
    assert_match(/could not be started/, report.why)
    refute check.predecessor
  end

  def test_the_program_succeeds_only_for_a_board_that_is_set_up
    file = File.join(@dir, "board.conf")
    argv = ["--config", file, "--park", File.join(@dir, "none"), "--logs", @logs]
    status = nil
    out, = capture_io { status = AlifHp.setup_check(argv.dup) }
    assert_equal 1, status
    assert_match(/^setup: no verdict on the board/, out)
    { PARK => 0, PARK.sub("p", "q") => 1, nil => 1 }.each { |bytes, want| assert_equal want, AlifHp.setup_status(check(load: saving(bytes))) }
  end

  def test_the_locks_of_a_run_are_held
    config.devices.each do |device|
      BoardLocks.hold([device], dir: File.join(@dir, "locks")) { assert_match(/lock on #{device}/, check.why) }
      assert_empty @calls.debugger
    end
    check
    assert_equal config.devices.sort, @calls.options.first.fetch(:inherit).map { File.basename(_1.path) }.sort
  end

  def assert_loads_nothing(commands)
    assert_equal ["connect", "halt", "savebin readback.bin 0x0 0x46", "go", "exit"], commands.lines(chomp: true)
  end

  def test_the_check_is_started_one_way
    check
    assert_equal 1, @calls.debugger.size
    assert_connecting(@calls.debugger.first, "check.jlink")
    assert_loads_nothing(@calls.files.first.fetch("check.jlink"))
    assert_equal File.binread(AlifHp::SETUP_FILE), @calls.files.first.fetch(JLink::SETUP)
    check(check_class: LoadingCheck)
    assert_raises(Minitest::Assertion) { assert_connecting(@calls.debugger.first, "check.jlink") }
    assert_raises(Minitest::Assertion) { assert_loads_nothing(@calls.files.first.fetch("load.jlink")) }
  end

  # Starts the debugger with a load's command file.
  class LoadingCheck < AlifHp::SetupCheck
    def start(tool, dir, _bytes) = @config.jlink.load(serial: @config.probe, dir:, tool:)
  end

  def test_a_check_marks_that_it_has_begun
    assert_raises(Errno::EPIPE) { check { raise Errno::EPIPE } }
    assert check.predecessor
    assert_match(/^an earlier command left no report/, @text)
    refute check.predecessor
    assert_raises(Interrupt) { check(load: ->(_, _) { raise Interrupt }) }
    assert_match(/^setup: no verdict on the board: the check was interrupted$/, @text)
    assert_match(/^check: the chip may have been reset$/, @text)
    assert check.predecessor
  end

  def test_what_the_debugger_printed_reaches_its_log_alone
    check(load: saving(PARK, output: CHECKED.sub("J-Link>halt\n", "J-Link>halt\nMARKER \e[2J\n")))
    refute_match(/MARKER/, @text)
    assert_includes Dir[File.join(@logs, "*.debugger.log")].map { File.read(_1) }.join, "MARKER \\x1B[2J\\x0A"
  end

  def test_neither_command_reads_the_others_output_as_clean
    read = ->(output, form) { JLink::Reading.of(AlifHpFuzz.outcome(output, 0), **AlifHpFuzz::NAMES, **form).kind }
    load, saved = AlifHpFuzz::FORMS
    assert_equal %i[clean unknown unknown clean], [read[LOADED, load], read[CHECKED, load], read[LOADED, saved], read[CHECKED, saved]]
  end
end
