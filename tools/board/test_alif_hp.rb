# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the Alif DevKit runner, with the debugger replaced by a
# stand-in that saves the bytes and prints the output a case names, and the
# board by a firmware that answers with the token of the image the stand-in
# was given. The outputs are the recorded transcripts of a clean load (its
# floating-point registers and most debug components left out) and of a
# connect that failed, and outputs built from their lines. Seeded runners,
# readers and invocations, each with one rule broken, show that the cases
# catch it. The fuzz target's promises are checked over its seeds and
# committed findings.

require "minitest/autorun"
require "tmpdir"
require_relative "fuzz_alif_hp"
require_relative "stand_in"

class TestAlifHp < Minitest::Test
  BUILD = "a36657bb"
  RESET = "00000000"
  PROBE = "852002742"
  LOADED = AlifHpFuzz::LOADED
  FAILED = AlifHpFuzz::FAILED
  NAMES = AlifHpFuzz::NAMES
  FELL_BACK = "Connect failed. Resetting via Reset pin and trying again.\n"
  TOKEN_PLACE = 0x48

  # The debugger as told: load is given the run's directory and returns
  # [status, output], :timeout or :unreaped, or is the output of a load that
  # saves the image it wrote; an array of them answers one load after the
  # other. pulse is the answer of the pulse's process. Every call is
  # recorded, with the directory's files as the process found them.
  class Tool
    attr_reader :debugger, :options, :files, :lost

    def initialize(list: [0, "      \"USB Serial Number\" = \"000#{PROBE}\"\n"], load: LOADED, pulse: [0, ""], &loaded)
      @list = list
      @loads = [*load]
      @pulse = pulse
      @loaded = loaded
      @debugger = []
      @options = []
      @files = []
      @lost = []
    end

    def call(argv, _seconds, **options)
      return outcome(argv, *@list) if argv.first == "ioreg"

      dir = options.fetch(:chdir)
      @debugger << argv
      @options << options
      paths = argv.each_cons(2).filter_map { |option, path| path if option.end_with?("File") }
      @lost.concat(paths.reject { File.file?(File.expand_path(_1, dir)) })
      @files << Dir.children(dir).to_h { [_1, File.binread(File.join(dir, _1))] }
      return answered(argv, @pulse) if pulse?(argv)

      image = @files.last.fetch(JLink::IMAGE)
      load = @loads.size > 1 ? @loads.shift : @loads.first
      answer = load.is_a?(String) ? saved(dir, image, load) : load.call(dir, image)
      @loaded&.call(format("%016x", image.byteslice(TOKEN_PLACE, 8).unpack1("Q<")))
      answered(argv, answer)
    end

    def pulse?(argv) = !argv.include?("-device")
    def loads = @debugger.reject { pulse?(_1) }
    def pulses = @debugger.select { pulse?(_1) }

    def answered(argv, answer)
      raise ToolRun::Unreaped, "the debugger: process 1 did not exit" if answer == :unreaped

      answer == :timeout ? outcome(argv, nil, "", timed_out: true) : outcome(argv, *answer)
    end

    def saved(dir, image, output)
      File.binwrite(File.join(dir, JLink::READ_BACK), image)
      [0, output]
    end

    def outcome(argv, status, output, timed_out: false)
      ToolRun::Outcome.new(argv:, status:, timed_out:, missing: false, output: output.b, truncated: false)
    end
  end

  def setup
    @dir = Dir.mktmpdir("alif-hp-test")
    @logs = File.join(@dir, "logs").tap { Dir.mkdir(_1) }
    @elf = File.join(@dir, "case.elf")
    write_elf
    File.write("#{@elf}.build", "#{BUILD}\n")
    @record = File.join(@dir, "qualification.txt")
    write_record
    @program = install("V10.14", "libjlinkarm.10.14.0.dylib")
    @clock = StandIn::Clock.new
  end

  def teardown = FileUtils.rm_rf(@dir)

  # An ELF of 64 bytes of code and a 16-byte data segment that runs in DTCM
  # and holds the token's field.
  def write_elf(code: 0, token: "\0" * 8)
    File.binwrite(@elf, StandIn.elf([[code, code, 0x40, 0x40], [0x2000_0000, 0x40, 0x10, 0x100]],
                                    contents: ["code" * 16, ("d" * 8) + token],
                                    symbols: [[AlifHp::TOKEN_FIELD, 0x2000_0008, 8]]))
  end

  def write_record(**changes)
    lines = AlifHpFuzz::RECORD.lines.to_h { _1.chomp.split(" ", 2) }
    lines["setup-file"] = Digest::SHA256.file(AlifHp::SETUP_FILE).hexdigest
    lines = lines.merge(changes.transform_keys { _1.to_s.tr("_", "-") }).compact
    File.write(@record, lines.map { "#{_1} #{_2}\n" }.join)
  end

  # A program in a directory of its own beside a library of this name.
  def install(name, library)
    dir = File.join(@dir, name).tap { FileUtils.mkdir_p(_1) }
    FileUtils.touch(File.join(dir, library))
    File.join(dir, "debugger").tap { |path| File.write(path, "#!/bin/sh\n", perm: 0o755) }
  end

  # A configuration whose console is a device every host has, and one whose
  # console is absent.
  class HostConfig < AlifHp::Config
    def console = "/dev/null"
  end

  class AbsentConfig < AlifHp::Config
    def console = "/dev/smlm-absent"
  end

  def config(kind = HostConfig, **changes)
    kind.new(probe: PROBE, bridge: "usbmodem220", jlink: JLink.at(@program), qualification: @record).with(**changes)
  end

  def ready(token, build = BUILD) = "ready #{build} #{RESET} 0 #{token}\n"

  def passed(execution, **values) = RunFormat.block(build: BUILD, execution:, reasons: RESET, result: "passed", **values)

  # A run whose firmware sends its ready line as the load ends, unless told
  # what to send for the token it was loaded with.
  def run_board(load: LOADED, list: nil, pulse: [0, ""], held: "", on_token: ->(token) { "\0\n#{ready(token)}" }, on_start: ->(e) { passed(e) },
                run_class: AlifHp::Run, ids: %w[1111111111111111 2222222222222222 3333333333333333 4444444444444444], **handed)
    @board = StandIn::Console.new(@clock, start: held, start_line: on_start)
    @tool ||= Tool.new(load:, pulse:, **(list ? { list: } : {})) { |token| @board.later(0, on_token.call(token)) }
    @opened = []
    console = ->(path, **) { @opened << path and @board }
    ids = ids.dup
    options = { config: config, elf: @elf, logs: @logs, deadline: 10, tool: @tool, console:, clock: @clock,
                random: -> { ids.shift }, pause: ->(s) { @clock.now += s }, locks: File.join(@dir, "locks") }
    run_class.new(**options, **handed).call do |report|
      @text = AlifHp.describe(report)
      yield if block_given?
    end
  ensure
    @calls = @tool
    @tool = nil
  end

  def logs(kind) = Dir[File.join(@logs, "case-*.log")].select { _1.end_with?(".debugger.log") == (kind == :debugger) }

  def wait_until
    ends = ToolRun.now + 20
    until yield
      flunk "nothing came in 20 s" if ToolRun.now > ends
      sleep 0.05
    end
  end

  # ---- results -------------------------------------------------------------

  def test_pass_reports_three_things_apart
    report = run_board
    assert_equal [:passed, "2222222222222222"], [report.outcome, report.execution]
    assert_equal [:ready, nil, :verified], [report.session.state, report.session.why, report.session.programming]
    assert_equal [true], report.session.loads.map(&:clean?)
    assert_equal [RunFormat.line(:start, execution: "2222222222222222")], @board.written
    assert_equal ["ready #{BUILD} #{RESET} 0 1111111111111111"], report.shown.map(&:escaped)
    assert_match(/^result: passed$/, @text)
    assert_match(/^session: ready for the next run$/, @text)
    assert_match(/^load 1: clean, the debugger's output names no reset$/, @text)
    assert_match(/^programming: verified$/, @text)
    assert_equal 1, @calls.debugger.size
    assert_empty Dir[File.join(@logs, "load-*")]
  end

  def test_each_other_result
    report = run_board(on_start: ->(e) { passed(e, result: "failed", status: "00000004") })
    assert_equal [:failed, 4], [report.outcome, report.status]
    assert_equal :faulted, run_board(on_start: ->(e) { passed(e, result: "faulted") }).outcome
  end

  def test_each_reason_for_no_result
    reason = ->(**board) { run_board(**board).outcome }
    assert_equal :no_ready, reason[on_token: ->(_) { "" }]
    assert_equal :other_build, reason[on_token: ->(t) { ready(t, "00000000") }]
    assert_equal :line_too_long, reason[on_token: ->(_) { "x" * 300 }]
    assert_equal :refused, reason[on_start: ->(_) { "refused form\n" }]
    assert_equal :no_block, reason[on_start: ->(_) { "" }]
    assert_equal :interrupted, reason[on_start: ->(e) { passed(e).lines.first }]
    assert_equal :run_too_large, reason[on_token: ->(_) { "#{"x" * 199}\n" * (RunFormat::CONSTANTS.fetch(:run_bytes) / 199) }]
    assert_equal :other_execution, reason[on_start: ->(_) { passed("9999999999999999") }]
    assert_equal :restart, reason[on_start: ->(e) { passed(e).lines.first + ready("1" * 16) }]
    assert_equal :malformed, reason[on_start: ->(e) { passed(e, body: ["out ok\n"]).sub("out ok", "out\e[2Jk") }]
    refute_includes @text, "\e"
    assert_equal :checksum, reason[on_start: ->(e) { passed(e, body: ["out abc\n"]).sub("abc", "abd") }]
  end

  # A console that goes away: before the load, before the ready line, and
  # as the start line is written.
  def test_a_console_that_goes_away
    lost_after = lambda do |reads|
      ->(token) { @board.define_singleton_method(:read) { |s| (reads -= 1).negative? ? nil : super(s) } && ready(token) }
    end
    assert_equal :console_lost, run_board(on_token: lost_after[0]).outcome
    report = run_board(on_token: ->(t) { @board.define_singleton_method(:write) { |_| raise IOError, "gone" } && ready(t) })
    assert_equal [:console_lost, "2222222222222222", 1, :needs_hand],
                 [report.outcome, report.execution, report.shown.size, report.session.state]
    gone = StandIn::Console.new(@clock).tap { |c| c.define_singleton_method(:read) { |_| nil } }
    refused(/went away/, console: ->(*, **) { @opened = [] and gone })
  end

  # ---- the load token ------------------------------------------------------

  def test_the_image_loaded_carries_a_fresh_token_and_nothing_else_changed
    run_board(ids: ["0" * 16, "00000000000000ab", "2222222222222222"])
    image = @calls.files.first.fetch(JLink::IMAGE)
    assert_equal 0x4_0000, image.bytesize
    assert_equal "\xab#{"\0" * 7}".b, image.byteslice(TOKEN_PLACE, 8)
    built = ElfImage.new(File.binread(@elf)).loaded(AlifHp::ITCM)
    assert_equal built, image.dup.tap { _1[TOKEN_PLACE, 8] = "\0" * 8 }
  end

  def test_another_token_starts_nothing
    other = ->(_) { ready("9" * 16) }
    assert_equal :other_token, run_board(on_token: other).outcome
    assert_empty @board.written
    assert_equal :passed, run_board(on_token: other, on_start: ->(e) { passed(e) }, run_class: BuildAloneRun).outcome,
                 "the seed went unnoticed"
  end

  # Accepts a ready line by its build alone.
  class BuildAloneRun < AlifHp::Run
    def opening(build:, token:, execution:)
      super.tap { |o| o.define_singleton_method(:step) { |line| line.kind == :ready ? super(line.with(values: line.values.merge(token:))) : nil } }
    end
  end

  def test_what_the_console_held_is_dropped
    assert_equal :passed, run_board(held: ready("9" * 16)).outcome
  end

  # ---- refusals ------------------------------------------------------------

  def refused(why, **handed)
    report = run_board(**handed)
    assert_equal [:not_run, :refused], [report.outcome, report.session.state], @text
    assert_match why, report.session.why
    assert_empty @calls.debugger
    assert_empty @opened
    assert_empty report.session.loads
    assert_match(/^load: no debugger process was started$/, @text)
  end

  def test_refusals_of_the_software_and_the_record
    refused(/J-Link software is missing/, config: config(jlink: JLink.at(File.join(@dir, "none"))))
    refused(/is V10\.12, not the qualified V10\.14/, config: config(jlink: JLink.at(install("V10.12", "libjlinkarm.10.12.0.dylib"))))
    refused(/of no release/, config: config(jlink: JLink.at(install("odd", "libother.dylib"))))
    refused(/setup file .* is absent/, setup_file: File.join(@dir, "none"))
    other = File.join(@dir, "other.jlinkscript").tap { File.write(_1, "int InitTarget(void) { return 0; }\n") }
    refused(/not the one the qualification record names/, setup_file: other)
    refused(/qualification record .* is absent/, config: config(qualification: File.join(@dir, "none")))
    AlifHp::FINDINGS.each do |finding|
      write_record(finding => nil)
      refused(/names each of .* once/)
      write_record(finding => "not shown")
      refused(/#{finding} is not of its form/)
    end
  end

  def test_refusals_of_the_board_and_the_firmware
    refused(/probe #{PROBE} is not attached/, list: [0, "\"USB Serial Number\" = \"001057752740\"\n"])
    refused(/could not be listed/, list: [1, ""])
    refused(/console .* is absent/, config: config(AbsentConfig))
    refused(/inside the tree/, logs: __dir__)
    write_elf(code: 0x3_FFD0)
    refused(/segment 0 .* lies outside ITCM/)
    write_elf(token: "\1" * 8)
    refused(/does not hold the placeholder/)
    File.write(@elf, "no ELF")
    refused(/not a 32-bit little-endian ELF/)
  end

  def test_the_configuration_names_no_channel_of_the_bridge
    text = "probe #{PROBE}\nbridge usbmodem220\njlink #{@program}\nqualification #{@record}\n"
    assert_equal "/dev/cu.usbmodem2203", AlifHp.config(text).console
    assert_raises(BoardRun::Refusal) { AlifHp.config(text.sub("usbmodem220", "/dev/cu.usbmodem2201")) }
    assert_raises(BoardRun::Refusal) { AlifHp.config(text.sub("probe 8", "probe 08")) }
    assert_raises(BoardRun::Refusal) { AlifHp.config(text.lines.reject { _1.start_with?("qualification") }.join) }
  end

  # ---- the load and its reading --------------------------------------------

  # A load that prints output and saves bytes, the image itself unless a
  # block changes it; nil saves no file.
  def saving(output: LOADED, status: 0)
    lambda do |dir, image|
      bytes = block_given? ? yield(image) : image
      File.binwrite(File.join(dir, JLink::READ_BACK), bytes) if bytes
      [status, output]
    end
  end

  def session_after(load, **handed)
    report = run_board(load:, **handed)
    assert_equal :not_run, report.outcome
    assert_empty @board.written
    assert_equal 1, @calls.debugger.size
    [report.session.state, report.session.programming, report.session.loads.last.clean?]
  end

  def test_no_start_line_without_a_verified_load
    assert_equal [:ready, :failed, true], session_after(saving { |i| i.dup.tap { _1.setbyte(0x3_FFFF, 1) } })
    assert_equal [:ready, :unknown, true], session_after(saving { _1.byteslice(0, 100) })
    assert_equal [:ready, :unknown, true], session_after(saving { "#{_1}\0" })
    assert_equal [:ready, :unknown, true], session_after(saving { nil })
    run_board(load: saving { _1.byteslice(0, 100) }, run_class: TrustingRun)
    refute_empty @board.written, "the seed went unnoticed"
  end

  # Takes the debugger's exit status for the comparison.
  class TrustingRun < AlifHp::Run
    def compare(_path, _image) = :verified
  end

  def test_a_load_that_does_not_read_clean_needs_a_hand
    { saving(output: LOADED.lines.first(40).join) => /cause is unknown/,
      saving(output: LOADED, status: 1) => /cause is unknown/,
      ->(_, _) { :timeout } => /cause is unknown/,
      ->(_, _) { :unreaped } => /did not exit/ }.each do |load, why|
      assert_equal [:needs_hand, :unknown, false], session_after(load)
      assert_match why, @text
      assert_match(/^load 1: the chip may have been reset$/, @text)
      refute_match(/pulse/, @text)
    end
  end

  def test_a_debugger_that_could_not_start_touched_nothing
    missing = lambda do |argv, *rest, **options|
      next Tool.new.call(argv, *rest, **options) if argv.first == "ioreg"

      ToolRun::Outcome.new(argv:, status: nil, timed_out: false, missing: true, output: "".b, truncated: false)
    end
    session = run_board(tool: missing).session
    assert_equal [:refused, [], nil], [session.state, session.loads, session.programming]
    assert_match(/could not be started/, session.why)
    loads = 0
    second = lambda do |argv, *rest, **options|
      next Tool.new(load: FAILS).call(argv, *rest, **options) unless argv.include?("-device") && (loads += 1) == 2

      missing.call(argv, *rest, **options)
    end
    session = run_board(tool: second).session
    assert_equal [:needs_hand, 1, :made, :unknown], [session.state, session.loads.size, session.pulse, session.programming]
  end

  # ---- recovery --------------------------------------------------------------

  FAILS = ->(_, _) { [1, FAILED] }

  def test_an_unreachable_hp_is_recovered_by_one_pulse
    report = run_board(load: [FAILS, LOADED])
    assert_equal [:passed, :recovered, :made, :verified],
                 [report.outcome, report.session.state, report.session.pulse, report.session.programming]
    assert_equal [2, 1], [@calls.loads.size, @calls.pulses.size]
    assert_match(/^session: recovered, ready for the next run$/, @text)
    assert_match(/^load 1: the chip may have been reset$/, @text)
    assert_match(/^load 2: clean/, @text)
    assert_match(/^pulse of the reset line: made/, @text)
    tokens = @calls.files.filter_map { _1[JLink::IMAGE]&.byteslice(TOKEN_PLACE, 8) }
    assert_equal 2, tokens.uniq.size
  end

  def test_a_second_failed_connect_needs_a_hand
    report = run_board(load: FAILS)
    assert_equal [:not_run, :needs_hand, :made, :unknown],
                 [report.outcome, report.session.state, report.session.pulse, report.session.programming]
    assert_equal [2, 1], [@calls.loads.size, @calls.pulses.size]
    assert_match(/did not answer on the expected debug port/, report.session.why)
    assert_match(/^load 2: the chip may have been reset$/, @text)
    assert_empty @board.written
  end

  def test_a_pulse_that_did_not_complete_is_reported_as_attempted
    [:timeout, [1, ""], :unreaped].each do |pulse|
      report = run_board(load: FAILS, pulse:)
      assert_equal [:needs_hand, :attempted], [report.session.state, report.session.pulse]
      assert_match(/^pulse of the reset line: attempted, its completion unknown$/, @text)
      assert_equal pulse == :unreaped ? 1 : 2, @calls.loads.size
    end
    report = run_board(load: [FAILS, LOADED], pulse: :timeout)
    assert_equal [:passed, :ready, :attempted], [report.outcome, report.session.state, report.session.pulse]
  end

  def test_only_a_failed_connect_on_the_expected_port_is_pulsed
    other_kind = FAILED.gsub(/^hp_setup: access port.*?as expected\n/m, "hp_setup: refused: unexpected debug port identification\n")
    no_port = FAILED.lines.reject { _1.start_with?("hp_setup:") }.join
    save_failed = LOADED[/\A.*^J-Link>savebin[^\n]*\n/m]
    [other_kind, no_port, save_failed].each do |output|
      load = ->(_, _) { [1, output] }
      assert_equal [:needs_hand, :unknown, false], session_after(load)
      assert_match(/cause is unknown/, @text)
      run_board(load:, run_class: PulsingRun)
      assert_equal 1, @calls.pulses.size, "the seed went unnoticed"
    end
  end

  # Pulses after any load that does not read clean.
  class PulsingRun < AlifHp::Run
    def load(...)
      super
      @loads[-1] = JLink::Reading::UNREACHABLE unless @loads.last.clean?
    end
  end

  # The first load leaves a ready line on the console with a token of its
  # own; the run after the pulse must not end on it.
  def test_a_line_left_by_the_first_load_does_not_end_the_second
    sent = 0
    on_token = ->(token) { (sent += 1) == 1 ? ready("9" * 16) : ready(token) }
    assert_equal :passed, run_board(load: [FAILS, LOADED], on_token:).outcome
    sent = 0
    assert_equal :other_token, run_board(load: [FAILS, LOADED], on_token:, run_class: KeepingRun).outcome, "the seed went unnoticed"
  end

  # Drops nothing the console held.
  class KeepingRun < AlifHp::Run
    def drop_held(_console) = nil
  end

  def test_an_invocation_stops_at_a_board_that_needs_a_hand
    count = [0, 0]
    out = StringIO.new
    invoke = lambda do |load|
      AlifHp.run_all(%w[first second], out:) do |_elf|
        run_board(load:).tap { count = [count[0] + @calls.loads.size, count[1] + @calls.pulses.size] }
      end
    end
    refute invoke.call(FAILS)
    assert_equal [2, 1], count
    assert_equal "not run, since the board needs a hand: second\n", out.string
    assert invoke.call(LOADED)
  end

  # Each with one rule of the recovery broken.
  class NeverPulsingRun < AlifHp::Run
    def recover(...) = nil
  end

  class ThirdAttemptRun < AlifHp::Run
    def recover(prepared, tool, console) = super.tap { load(prepared, tool) }
  end

  class RecoveredByPulseRun < AlifHp::Run
    def session(_state, why) = super(@pulse ? :recovered : :ready, why)
  end

  class QuietPulseRun < AlifHp::Run
    def session(...) = super.with(pulse: nil)
  end

  class QuietReadingRun < AlifHp::Run
    def session(...) = super.then { |s| s.with(loads: s.loads.select(&:clean?)) }
  end

  def test_seeded_recoveries_are_caught
    refute_equal :passed, run_board(load: [FAILS, LOADED], run_class: NeverPulsingRun).outcome
    run_board(load: FAILS, run_class: ThirdAttemptRun)
    assert_equal 3, @calls.loads.size
    assert_equal :recovered, run_board(load: FAILS, pulse: :timeout, run_class: RecoveredByPulseRun).session.state
    run_board(load: [FAILS, LOADED], run_class: QuietPulseRun)
    refute_match(/pulse/, @text)
    run_board(load: FAILS, run_class: QuietReadingRun)
    refute_match(/may have been reset/, @text)
  end

  # ---- a command that left no report -----------------------------------------

  # Runs a command in a process of its own and kills it once its debugger
  # process, the load's or the pulse's, has begun.
  def killed_during(kind)
    begun = File.join(@dir, "begun-#{kind}")
    stop = ->(*) { File.write(begun, "x") && sleep(60) }
    runner = fork do
      kind == :load ? run_board(load: stop) : run_board(load: FAILS, tool: hanging_pulse(stop))
    end
    wait_until { File.size?(begun) }
    Process.kill(:KILL, runner)
    Process.wait(runner)
  end

  def hanging_pulse(stop)
    stand_in = Tool.new(load: FAILS)
    ->(argv, seconds, **options) { argv.first != "ioreg" && stand_in.pulse?(argv) ? stop.call : stand_in.call(argv, seconds, **options) }
  end

  def test_a_killed_command_is_named_by_the_next_report_and_no_later_one
    %i[load pulse].each do |kind|
      killed_during(kind)
      report = run_board
      assert_equal [:passed, true], [report.outcome, report.session.predecessor]
      assert_match(/^an earlier command left no report, or did not see its debugger exit: the chip may have been reset by it/, @text)
      refute run_board.session.predecessor
      refute_match(/earlier command/, @text)
    end
  end

  # Keeps no mark of a begun command.
  class UnmarkedRun < AlifHp::Run
    def debug(name) = super.tap { BoardLocks.finish(@mark) }
  end

  def test_a_run_that_keeps_no_mark_is_caught
    raising = ->(run_class) { assert_raises(Errno::EPIPE) { run_board(run_class:) { raise Errno::EPIPE } } }
    raising[AlifHp::Run]
    assert run_board.session.predecessor
    raising[UnmarkedRun]
    refute run_board.session.predecessor, "the seed went unnoticed"
  end

  def test_the_mark_stands_until_the_report_is_written
    run = AlifHp::Run.new(config:, elf: @elf, logs: @logs, tool: Tool.new(load: ->(_, _) { :timeout }),
                          console: ->(*, **) { StandIn::Console.new(@clock) }, clock: @clock, locks: File.join(@dir, "locks"))
    reader, sink = IO.pipe
    reader.close
    assert_raises(Errno::EPIPE) { run.call { AlifHp.print_report(_1, out: sink) } }
    sink.reopen(File::NULL, "w").close
    assert run_board.session.predecessor
    assert_equal :refused, run_board(setup_file: File.join(@dir, "none")).session.state
    refute run_board.session.predecessor, "a refused command touched nothing"
  end

  def test_an_interrupted_run_reports_and_then_ends_interrupted
    assert_raises(Interrupt) { run_board(load: ->(_, _) { raise Interrupt }) }
    assert_match(/^session: needs a hand: the run was interrupted$/, @text)
    assert_match(/^load 1: the chip may have been reset$/, @text)
    assert_match(/^starting the debugger for a load, which may reset the chip$/, File.read(logs(:transcript).first))
    assert run_board.session.predecessor, "the debugger was not seen to exit"
    assert_raises(Interrupt) { run_board(on_start: ->(_) { raise Interrupt }) }
    assert_match(/^result: none: runner_interrupted$/, @text)
    assert_match(/^execution: 2222222222222222$/, @text)
    assert_match(/^board showed:\n  ready #{BUILD}/, @text)
    assert_match(/^session: ready for the next run: the run was interrupted$/, @text)
    refute run_board.session.predecessor
  end

  def test_an_interrupt_that_leaves_the_debugger_running_is_not_lost
    unreaped = lambda do |_, _|
      raise Interrupt
    ensure
      raise ToolRun::Unreaped, "process 1 did not exit"
    end
    assert_raises(Interrupt) { run_board(load: unreaped) }
    assert_match(/^session: needs a hand: a tool did not exit/, @text)
    assert run_board.session.predecessor
  end

  def test_debugger_output_reaches_its_log_alone
    marked = LOADED.sub("J-Link>halt\n", "J-Link>halt\nMARKER \e[2J\n")
    run_board(load: saving(output: marked))
    text = File.read(logs(:debugger).first)
    assert_includes text, "MARKER \\x1B[2J\\x0A"
    refute_match(/MARKER/, @text + File.read(logs(:transcript).first))
    run_board(load: saving(output: marked), run_class: CopyingRun)
    assert_match(/MARKER/, logs(:transcript).map { File.read(_1) }.join, "the seed went unnoticed")
  end

  # Copies the debugger's output into the transcript.
  class CopyingRun < AlifHp::Run
    def log_debugger(outcome) = super.tap { @transcript.say TargetText.new(outcome.output).escaped }
  end

  # ---- the connect's reader ------------------------------------------------

  def reading(text, status = 0, **changes)
    read = JLink::Reading.of(AlifHpFuzz.outcome(text.b, status), **NAMES, **changes)
    read.kind
  end

  # The clean load with its first attempt refused, as the debugger's
  # fallback would leave it: refused, reset, and attached at the second.
  def fell_back
    refused = FAILED[/^ConfigTargetSettings\(\) start\n.*?#{Regexp.escape(FELL_BACK)}/m]
    LOADED.sub("ConfigTargetSettings() start\n") { "#{refused}#{_1}" }
  end

  def test_only_the_recorded_forms_are_read
    assert_equal :clean, reading(LOADED)
    assert_equal :unreachable, reading(FAILED, 1)
    assert_equal :unknown, reading(LOADED, 1)
    assert_equal :unknown, reading(FAILED, 0)
    assert_equal :unknown, reading(fell_back)
    assert_equal :unknown, reading(fell_back, 1)
    assert_equal :unknown, reading(LOADED[/\A.*^J-Link>savebin[^\n]*\n/m], 1), "attached, then the save failed"
    assert_equal :unknown, reading(LOADED.sub("0x00200000", "0x00300000")), "another port"
    assert_equal :unknown, reading(LOADED, firmware: "J-Link V12 compiled Jan  1 2027 00:00:00")
    assert_equal :unknown, reading(LOADED, serial: "1057752740")
    assert_equal :unknown, reading("")
    other_kind = FAILED.gsub(/^hp_setup: access port.*?as expected\n/m, "hp_setup: refused: unexpected debug port identification\n")
    assert_equal :unknown, reading(other_kind, 1)
    no_port = FAILED.lines.reject { _1.start_with?("hp_setup:") }.join
    assert_equal :unknown, reading(no_port, 1)
    late = JLink::Reading.of(AlifHpFuzz.outcome(LOADED, 0).with(timed_out: true), **NAMES)
    refute late.clean?
    assert_raises(ArgumentError) { JLink::Reading.new(kind: :other) }
  end

  # The lines the committed transcript leaves out, in their places.
  def test_the_whole_register_and_component_lists_read_clean
    registers = (0..31).each_slice(4).map { |row| "#{row.map { format('FPS%-2d= 00000000', _1) }.join(', ')}\n" }.join + "FPSCR= 00040000\n"
    components = (2..7).map { "[0][#{_1}]: E0002000 CID B105900D PID 000BBD22 DEVARCH 47701A03 DEVTYPE 00 ???\n" }.join
    whole = LOADED.sub("J-Link>loadbin") { "#{registers}#{_1}" }.sub("I-Cache L1") { "#{components}#{_1}" }
    assert_equal :clean, reading(whole)
  end

  # An output is clean only whole: no line may be missing, added or doubled.
  def test_every_line_of_the_clean_form_counts
    lines = LOADED.lines
    optional = lines.index { _1.start_with?("[0][0]") }..lines.index { _1.start_with?("[0][1]") }
    registers = (lines.index("J-Link>halt\n") + 2)...lines.index { _1.start_with?("J-Link>loadbin") }
    lines.each_index do |i|
      next if optional.cover?(i) || registers.cover?(i)

      assert_equal :unknown, reading((lines[0...i] + lines[i + 1..]).join), "without #{lines[i].inspect}"
    end
    lines.each_index { |i| assert_equal :unknown, reading((lines[0..i] + [FELL_BACK] + lines[i + 1..]).join) }
  end

  # Looks only for the fallback's message.
  module MessageReading
    def self.of(outcome, **) = outcome.output.include?(FELL_BACK) ? JLink::Reading::UNKNOWN : JLink::Reading::CLEAN
  end

  # Takes any failure on an expected debug port for a failed connect.
  module AnyFailureReading
    def self.of(outcome, **)
      outcome.output.include?("DPIDR 0x4C013477") && !outcome.ok? ? JLink::Reading::UNREACHABLE : JLink::Reading::UNKNOWN
    end
  end

  def test_seeded_readers_are_caught
    cut = LOADED.lines.first(40).join
    assert_raises(RunFuzz::Broken) { AlifHpFuzz.check(cut, reading: MessageReading) }
    assert_raises(RunFuzz::Broken) { AlifHpFuzz.check(LOADED[/\A.*^J-Link>savebin[^\n]*\n/m], reading: AnyFailureReading) }
  end

  # ---- the debugger's invocation -------------------------------------------

  def assert_invocation(argv)
    assert_equal File.realpath(@program), argv.first
    pairs = argv.drop(1).each_slice(2).to_h
    assert_equal({ "-USB" => PROBE, "-device" => "AE302F80F55D5_HP", "-if" => "SWD", "-ExitOnError" => "1" },
                 pairs.slice("-USB", "-device", "-if", "-ExitOnError"))
    assert_equal JLink::SETUP, File.basename(pairs.fetch("-JLinkScriptFile"))
    assert_equal "load.jlink", File.basename(pairs.fetch("-CommandFile"))
  end

  # Halts, writes, saves, then resets, and runs only after the reset.
  def assert_load_order(commands)
    assert_equal %w[connect halt loadbin savebin r go exit], commands.lines.map { _1.split.first }
  end

  def test_the_load_is_started_one_way
    run_board
    assert_invocation(@calls.debugger.first)
    assert_load_order(@calls.files.first.fetch("load.jlink"))
    assert_equal File.binread(AlifHp::SETUP_FILE), @calls.files.first.fetch(JLink::SETUP)
    assert_equal %w[bridge-usbmodem220 probe-852002742], @calls.options.first.fetch(:inherit).map { File.basename(_1.path) }.sort
    refute_respond_to JLink.at(@program), :program
  end

  # The process runs in another directory than the runner.
  def test_a_relative_log_directory_loses_no_file
    Dir.chdir(@dir) { assert_equal :passed, run_board(logs: "logs").outcome }
    assert_empty @calls.lost
    assert_raises(ArgumentError) { JLink.at(@program).send(:start, @calls, PROBE, [], "load.jlink", JLink::LOAD, "logs", 1) }
  end

  def test_the_pulse_names_no_device_and_makes_no_connect
    run_board(load: FAILS)
    argv = @calls.pulses.first
    pairs = argv.drop(1).each_slice(2).to_h
    assert_equal({ "-USB" => PROBE, "-ExitOnError" => "1", "-NoGui" => "1" }, pairs.except("-CommandFile"))
    commands = @calls.files.find { _1.key?("pulse.jlink") }.fetch("pulse.jlink")
    assert_equal ["r0", "sleep 200", "r1", "sleep 500", "exit"], commands.lines(chomp: true)
  end

  def test_seeded_invocations_are_caught
    run_board
    argv = @calls.debugger.first
    at = argv.index("-ExitOnError")
    assert_raises(Minitest::Assertion) { assert_invocation(argv[...at] + argv[at + 2..]) }
    early = JLink::LOAD.sub("savebin", "go\nsavebin")
    assert_raises(Minitest::Assertion) { assert_load_order(early) }
  end

  def test_the_release_is_read_from_the_library_beside_the_program
    release = ->(*names) { JLink.at(install("r#{names.hash.abs}", names[0]).tap { |p| names[1..].each { FileUtils.touch(File.join(File.dirname(p), _1)) } }).release }
    assert_equal "V10.14a", release["libjlinkarm.so.10.14.1"]
    assert_nil release["libjlinkarm.10.14.0.dylib", "libjlinkarm.10.12.0.dylib"]
    assert_nil release["libjlinkarm.10.dylib"]
  end

  # A real process in place of the debugger, started by the runner's own
  # tool in the run's directory.
  def test_a_run_through_a_real_process
    output = File.join(@dir, "output.txt").tap { File.binwrite(_1, LOADED) }
    File.write(@program, "#!/bin/sh\ncp #{JLink::IMAGE} #{JLink::READ_BACK}\ncat '#{output}'\n")
    stand_in = Tool.new
    tool = lambda do |argv, seconds, **options|
      next stand_in.call(argv, seconds, **options) if argv.first == "ioreg"

      ToolRun.run(argv, seconds, **options).tap do
        image = File.binread(File.join(options.fetch(:chdir), JLink::IMAGE))
        @board.later(0, ready(format("%016x", image.byteslice(TOKEN_PLACE, 8).unpack1("Q<"))))
      end
    end
    assert_equal :passed, run_board(tool:).outcome
  end

  # ---- locks ---------------------------------------------------------------

  def test_a_second_command_on_the_same_probe_or_bridge_refuses
    locks = File.join(@dir, "locks")
    BoardLocks.hold(["probe-#{PROBE}"], dir: locks) do
      refused(/another command holds the lock on probe-#{PROBE}/, config: config(bridge: "usbmodem999"))
    end
    BoardLocks.hold(["bridge-usbmodem220"], dir: locks) { refused(/lock on bridge-usbmodem220/, config: config(probe: "1")) }
    assert_equal :passed, run_board.outcome
  end

  # Whether a second command gets the lock while a process that a killed
  # command started still lives, and once it has exited.
  def lock_after_a_kill(first, second)
    locks = File.join(@dir, "locks")
    pid_file = File.join(@dir, "pid")
    runner = fork do
      BoardLocks.hold([first], dir: locks) { |held| ToolRun.run(["sh", "-c", "echo $$ > '#{pid_file}'; exec sleep 30"], 60, inherit: held) }
    end
    wait_until { File.size?(pid_file) }
    Process.kill(:KILL, runner)
    Process.wait(runner)
    try = -> { BoardLocks.hold([second], dir: locks) { :free } rescue :held }
    alive = try.call
    Process.kill(:KILL, Integer(File.read(pid_file)))
    wait_until { try.call == :free }
    alive
  end

  def test_a_lock_outlives_a_killed_command_until_its_process_exits
    assert_equal :held, lock_after_a_kill("probe-#{PROBE}", "probe-#{PROBE}")
  end

  def test_a_lock_per_configuration_is_caught
    assert_equal :free, lock_after_a_kill("config-a", "config-b"), "the seed went unnoticed"
  end

  # ---- the fuzz target -----------------------------------------------------

  def test_fuzz_promises_hold_over_seeds_and_findings
    inputs = AlifHpFuzz.seeds + Dir[File.join(AlifHpFuzz::FINDINGS, "*")].sort.map { File.binread(_1) }
    inputs.each_with_index { |input, i| AlifHpFuzz.check(input, Random.new(i)) }
  end

  # Starts on any ready line.
  class EagerOpening < AlifHp::Opening
    def step(line)
      return nil unless line.kind == :ready

      @state = :started
      RunFormat.line(:start, execution: @execution)
    end
  end

  def test_seeded_opening_without_the_token_is_caught
    assert_raises(RunFuzz::Broken) { AlifHpFuzz.check(AlifHpFuzz.ready("1" * 16), opening: EagerOpening) }
  end
end
