# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the nRF54L15 runner (nrf54l15.rb), with probe-rs replaced
# by a stand-in that answers each subcommand as told and the board by a
# fake firmware that answers the reset and start lines on a fake clock: a
# case per report the runner gives, the run frame's runner cases, the
# console's damage, the refusals, and two seeded runners (an opening that
# starts on any ready line after its reset line, a run that takes the
# block's begin line on trust) that the cases catch. The fuzz target's
# promises are checked over its seeds and committed findings.

require "minitest/autorun"
require "tmpdir"
require_relative "fuzz_nrf54l15"

class TestNrf54l15 < Minitest::Test
  BUILD = "e45ae48c"
  SOFT = Nrf54l15::SOFT_RESET
  NO_TOKEN = RunFormat::TOKEN_PLACEHOLDER
  DEVICE = "d17205cdfd39d464"
  PROBE = "1366:1069:001057752740"
  CONFIG = Nrf54l15::Config.new(probe: PROBE, device: DEVICE, console: "/dev/null")

  # A clock that moves only when the fake console waits.
  class Clock
    attr_accessor :now

    def initialize = @now = 0.0
    def call = @now
  end

  # The board's side of the console: bytes queued at a time, a reply to
  # each runner line, and every line the runner wrote.
  class Board
    attr_reader :written
    attr_writer :log

    def initialize(clock, start: "", on_reset: nil, on_start: nil)
      @clock = clock
      @queue = []
      @written = []
      @on_reset = on_reset || ->(v) { "ack #{v}\n" + "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n" }
      @on_start = on_start || ->(e) { RunFormat.block(build: BUILD, execution: e, reasons: SOFT, result: "passed") }
      later(0, start)
    end

    def later(delay, bytes) = (@queue << [@clock.now + delay, bytes.b] unless bytes.empty?)

    def read(seconds)
      due = @queue.find { _1[0] <= @clock.now }
      return @queue.delete(due)[1] if due

      @clock.now += seconds
      "".b
    end

    def write(bytes)
      @log&.push([:write])
      @written << bytes
      line = RunFormat.parse(bytes.delete_suffix("\n"))
      reply = case line&.kind
              when :reset then @on_reset.call(line.values[:reset_value])
              when :start then @on_start.call(line.values[:execution])
              end
      reply.is_a?(Array) ? later(*reply) : later(0, reply.to_s)
    end

    def close = nil
  end

  # probe-rs as told: each subcommand's [status, output] or :missing or
  # :timeout, with every call recorded in order.
  class Tool
    attr_reader :calls

    OK = { "--version" => [0, "probe-rs 0.32.0 (git commit: crates.io)\n"],
           "list" => [0, "[0]: J-Link -- 1366:1020:000852002742 (J-Link)\n[1]: J-Link -- #{PROBE} (J-Link)\n"],
           "read" => [0, "00ffc304: d17205cd fd39d464\n"],
           "verify" => [[0, "Verification failed: contents do not match\n"], [0, "Verification successful\n"]],
           "download" => [0, "     Finished in 1.09s\n"],
           "reset" => [0, ""] }.freeze

    def initialize(log, **answers)
      @log = log
      @answers = OK.merge(answers.transform_keys { _1 == :version ? "--version" : _1.to_s })
      @calls = []
      @verifies = 0
    end

    def call(argv, _seconds)
      @calls << argv
      @log << [:tool, argv[1]]
      answer = @answers.fetch(argv[1])
      if argv[1] == "verify" && answer.is_a?(Array) && answer.first.is_a?(Array)
        answer = answer[[@verifies, answer.size - 1].min]
        @verifies += 1
      end
      outcome(argv, answer)
    end

    def outcome(argv, answer)
      case answer
      when :missing then ToolRun::Outcome.new(argv:, status: nil, timed_out: false, missing: true, output: "".b, truncated: false)
      when :timeout then ToolRun::Outcome.new(argv:, status: nil, timed_out: true, missing: false, output: "".b, truncated: false)
      else ToolRun::Outcome.new(argv:, status: answer[0], timed_out: false, missing: false, output: answer[1].b, truncated: false)
      end
    end

    def subcommands = @calls.map { _1[1] }
  end

  def setup
    @dir = Dir.mktmpdir("nrf54l15-test")
    @elf = File.join(@dir, "case.elf")
    File.binwrite(@elf, elf([[0x0, 0x0, 0x400, 0x400], [0x2000_0060, 0x400, 0x20, 0x100]]))
    File.write("#{@elf}.build", "#{BUILD}\n")
    @log = []
    @clock = Clock.new
  end

  def teardown = FileUtils.rm_rf(@dir)

  # A 32-bit little-endian Arm ELF whose PT_LOAD segments are given as
  # [vaddr, paddr, filesz, memsz].
  def elf(segments)
    header = "\x7fELF\x01\x01\x01".b + ("\0" * 9) + [2, 40, 1, 0, 52, 0, 0, 52, 32, segments.size, 40, 0, 0].pack("vvVVVVVvvvvvv")
    header + segments.map { |v, p, f, m| [1, 0, v, p, f, m, 5, 4].pack("V8") }.join
  end

  def run_board(board: nil, tool: nil, config: CONFIG, run_class: Nrf54l15::Run, deadline: 10, ids: nil)
    @board = board || Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n")
    @tool = tool || Tool.new(@log)
    ids = (ids || %w[1111111111111111 2222222222222222]).dup
    console = lambda do |_path|
      @log << [:console_open]
      @board.log = @log
      @board
    end
    run_class.new(config:, elf: @elf, logs: @dir, deadline:, tool: @tool, console:, clock: @clock,
                  random: -> { ids.shift }).call
  end

  def block(execution = "2222222222222222", **values)
    RunFormat.block(build: BUILD, execution:, reasons: SOFT, result: "passed", **values)
  end

  # ---- results -------------------------------------------------------------

  def test_pass_reports_three_things_apart
    report = run_board
    assert_equal :passed, report.outcome
    assert_equal "2222222222222222", report.execution
    assert_equal :ready, report.session.state
    assert_equal :verified, report.session.programming
    assert report.session.load_attempted
    assert_equal [RunFormat.line(:reset, reset_value: "1111111111111111"),
                  RunFormat.line(:start, execution: "2222222222222222")], @board.written
    text = Nrf54l15.describe(report)
    assert_match(/^result: passed$/, text)
    assert_match(/^session: ready for the next run$/, text)
    assert_match(/^programming: verified; load attempted: yes$/, text)
  end

  def test_no_debugger_operation_after_the_console_is_written
    run_board
    first_write = @log.index([:write])
    assert first_write
    assert @log[first_write..].none? { _1[0] == :tool }, @log.inspect
    assert_equal "reset", @log[...first_write].select { _1[0] == :tool }.last[1]
  end

  def test_held_image_is_not_loaded
    report = run_board(tool: Tool.new(@log, verify: [[0, "Verification successful\n"]]))
    assert_equal :passed, report.outcome
    refute report.session.load_attempted
    refute_includes @tool.subcommands, "download"
  end

  def test_two_runs_have_their_own_executions
    first = run_board(ids: %w[1111111111111111 2222222222222222])
    second = run_board(ids: %w[3333333333333333 4444444444444444])
    assert_equal %i[passed passed], [first.outcome, second.outcome]
    refute_equal first.execution, second.execution
  end

  def test_failed_carries_its_status
    on_start = ->(e) { block(e, result: "failed", status: "00000004") }
    report = run_board(board: Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_start:))
    assert_equal [:failed, 4], [report.outcome, report.status]
    assert_match(/^result: failed, status 00000004$/, Nrf54l15.describe(report))
  end

  def test_faulted_shows_its_record
    on_start = ->(e) { block(e, result: "faulted", body: ["out cfsr 00010000\n"]) }
    report = run_board(board: Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_start:))
    assert_equal :faulted, report.outcome
    assert_match(/^  out cfsr 00010000\\x0A$/, Nrf54l15.describe(report))
  end

  # ---- the run frame -------------------------------------------------------

  def outcome_with(start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", **replies)
    run_board(board: Board.new(@clock, start:, **replies)).outcome
  end

  def test_stale_block_before_the_right_one
    on_start = ->(e) { block("9999999999999999") + block(e) }
    assert_equal :other_execution, outcome_with(on_start:)
  end

  def test_block_completed_after_the_deadline
    on_start = ->(e) { [11, block(e)] }
    assert_equal :no_block, outcome_with(on_start:)
  end

  def test_ready_line_inside_the_block_is_a_restart
    on_start = ->(e) { block(e).lines.first + "ready #{BUILD} 00000080 0 #{NO_TOKEN}\n" }
    report = run_board(board: Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_start:))
    assert_equal :restart, report.outcome
    assert_equal "ready #{BUILD} 00000080 0 #{NO_TOKEN}", report.shown.last.escaped
  end

  def test_ready_after_ack_reporting_a_pin_reset_or_lockup_starts_nothing
    %w[00000001 00000080].each do |reasons|
      on_reset = ->(v) { "ack #{v}\nready #{BUILD} #{reasons} 0 #{NO_TOKEN}\n" }
      report = run_board(board: Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_reset:))
      assert_equal :not_soft_reset, report.outcome
      assert_equal 1, @board.written.size
      assert_nil report.execution
    end
  end

  def test_queued_ready_lines_start_nothing_before_the_ack
    start = "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n" * 2
    on_reset = ->(v) { [1, "ack #{v}\nready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n"] }
    assert_equal :passed, run_board(board: Board.new(@clock, start:, on_reset:)).outcome
    assert_equal %i[reset start], @board.written.map { RunFormat.parse(_1.chomp).kind }
  end

  def test_watchdog_running_starts_nothing_and_the_board_shows_its_reset
    on_reset = ->(v) { "ack #{v}\nready #{BUILD} #{SOFT} 1 #{NO_TOKEN}\n" }
    board = Board.new(@clock, start: "ready #{BUILD} #{SOFT} 1 #{NO_TOKEN}\n", on_reset:)
    board.later(5, "ready #{BUILD} 00000004 0 #{NO_TOKEN}\n")
    report = run_board(board:)
    assert_equal :watchdog_running, report.outcome
    assert_equal 1, board.written.size
    assert_equal "ready #{BUILD} 00000004 0 #{NO_TOKEN}", report.shown.last.escaped
  end

  def test_opening_failures
    assert_equal :no_ready, outcome_with(start: "")
    assert_equal :no_ack, outcome_with(on_reset: ->(_) { "" })
    assert_equal :no_ack, outcome_with(on_reset: ->(_) { "ack 9999999999999999\n" })
    assert_equal :no_ready_after_ack, outcome_with(on_reset: ->(v) { "ack #{v}\n" })
    assert_equal :refused, outcome_with(on_reset: ->(_) { "refused checksum\n" })
    assert_equal :other_build, outcome_with(on_reset: ->(v) { "ack #{v}\nready 00000000 #{SOFT} 0 #{NO_TOKEN}\n" })
    assert_equal :line_too_long, outcome_with(start: "x" * 300)
  end

  def test_firmware_refusing_the_start_line
    assert_equal :refused, outcome_with(on_start: ->(_) { "refused form\n" })
  end

  def test_begin_reporting_another_reset_gives_no_result
    on_start = ->(e) { RunFormat.block(build: BUILD, execution: e, reasons: "00000001", result: "passed") }
    assert_equal :begin_not_soft_reset, outcome_with(on_start:)
  end

  # ---- console integrity ---------------------------------------------------

  def test_damage_gives_no_result_and_displays_escaped
    on_start = lambda do |e|
      good = block(e, body: ["out ok\n"])
      good.sub("out ok", "out\e[2Jk")
    end
    report = run_board(board: Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_start:))
    assert_equal :malformed, report.outcome
    assert_includes Nrf54l15.describe(report), "out\\x1B[2Jk"
    refute_includes Nrf54l15.describe(report), "\e"
  end

  def test_equal_length_change_and_result_flip_give_no_result
    flip = ->(e) { block(e, result: "failed", status: "00000000").sub("failed", "passed") }
    change = ->(e) { block(e, body: ["out abc\n"]).sub("abc", "abd") }
    assert_equal :checksum, outcome_with(on_start: flip)
    assert_equal :checksum, outcome_with(on_start: change)
  end

  def test_block_of_another_build_is_no_pass
    on_start = ->(e) { RunFormat.block(build: "00000000", execution: e, reasons: SOFT, result: "passed") }
    assert_equal :other_build, outcome_with(on_start:)
  end

  def test_disconnect_within_the_block
    board = Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_start: ->(e) { block(e).lines.first })
    def board.read(seconds) = (r = super) == "" && @written.size == 2 ? nil : r
    assert_equal :interrupted, run_board(board:).outcome
  end

  # ---- refusals and the session -------------------------------------------

  def session_of(**answers)
    report = run_board(tool: Tool.new(@log, **answers))
    [report.session.state, report.session.programming, report.session.load_attempted]
  end

  def test_refusals_touch_no_board
    assert_equal :refused, session_of(version: :missing)[0]
    assert_equal :refused, session_of(version: [0, "probe-rs 0.31.9\n"])[0]
    assert_equal :refused, session_of(list: [0, "[0]: J-Link -- 1366:1020:000852002742 (J-Link)\n"])[0]
    report = run_board(config: CONFIG.with(console: "/dev/smlm-absent"))
    assert_match(/console .* is absent/, report.session.why)
    File.binwrite(@elf, elf([[0x0017_C000, 0x0017_C000, 0x2000, 0x2000]]))
    report = run_board
    assert_match(/segment 0 .* outside RRAM and RAM/, report.session.why)
    refute(@log.any? { _1[0] == :tool && %w[read verify download reset].include?(_1[1]) })
  end

  def test_other_chip_or_none_needs_a_hand_before_any_programming
    [[0, "00ffc304: 00000000 00000001\n"], [1, "Error: access port closed\n"], :timeout].each do |read|
      @log.clear
      report = run_board(tool: Tool.new(@log, read:))
      assert_equal [:needs_hand, nil, false], [report.session.state, report.session.programming, report.session.load_attempted]
      assert_equal %w[--version list read], @tool.subcommands
      assert_empty @board.written
    end
  end

  def test_programming_failed_unknown_and_needs_a_hand
    assert_equal [:needs_hand, :failed, true],
                 session_of(verify: [[0, "x\n"], [0, "Verification failed: contents do not match\n"]])
    assert_equal [:needs_hand, :unknown, true], session_of(verify: [[0, "x\n"], [0, "Finished\n"]])
    assert_equal [:needs_hand, :unknown, true], session_of(download: :timeout)
    assert_equal [:needs_hand, :unknown, false], session_of(verify: :timeout)
    assert_empty @board.written
  end

  def test_log_directory_inside_the_tree_is_refused
    report = Nrf54l15::Run.new(config: CONFIG, elf: @elf, logs: __dir__, tool: Tool.new(@log)).call
    assert_equal :refused, report.session.state
    assert_empty @log
  end

  def test_transcript_is_escaped
    run_board(tool: Tool.new(@log, reset: [0, "\e[31mreset\e[0m \xE2\x80\xAE\n"]))
    text = File.read(Dir[File.join(@dir, "case-*.log")].first)
    assert_includes text, "\\x1B[31mreset"
    assert_includes text, "\\xE2\\x80\\xAE"
    assert text.ascii_only?
  end

  def test_configuration
    text = "probe #{PROBE}\ndevice #{DEVICE}\nconsole /dev/cu.usbmodem0010577527403\n"
    assert_equal PROBE, Nrf54l15.config(text).probe
    ["", text + "probe #{PROBE}\n", text.sub(DEVICE, "D17205CDFD39D464"), text + "erase yes\n",
     text.sub("/dev/cu", "/tmp/cu")].each do |bad|
      assert_raises(Nrf54l15::Refusal) { Nrf54l15.config(bad) }
    end
  end

  # ---- failures past the refusals ------------------------------------------

  def test_console_failing_after_programming_keeps_what_was_attempted
    board = Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n")
    def board.write(_bytes) = raise(Errno::EIO)
    report = run_board(board:)
    assert_equal [:needs_hand, :verified, true],
                 [report.session.state, report.session.programming, report.session.load_attempted]
    assert_match(/console/, report.session.why)
  end

  def test_console_that_cannot_be_opened_is_refused
    console = ->(_path) { raise Errno::EBUSY }
    report = Nrf54l15::Run.new(config: CONFIG, elf: @elf, logs: @dir, tool: Tool.new(@log), console:,
                               clock: @clock).call
    assert_equal [:refused, nil, false],
                 [report.session.state, report.session.programming, report.session.load_attempted]
  end

  def test_download_failing_reads_the_verify_for_its_evidence
    assert_equal [:needs_hand, :unknown, true],
                 session_of(download: [1, "Error: something\n"], verify: [[0, "x\n"], [0, "x\n"]])
    assert_equal [:needs_hand, :failed, true],
                 session_of(download: [1, "Error: something\n"],
                            verify: [[0, "x\n"], [0, "Verification failed: contents do not match\n"]])
  end

  def test_tool_that_outlives_sigkill_leaves_the_load_unknown
    tool = Tool.new(@log)
    def tool.call(argv, seconds) = argv[1] == "download" ? raise(ToolRun::Unreaped, "probe-rs: stuck") : super
    report = run_board(tool:)
    assert_equal [:needs_hand, :unknown, true],
                 [report.session.state, report.session.programming, report.session.load_attempted]
    assert_empty @board.written
  end

  def test_refused_line_queued_before_the_reset_line_ends_nothing
    assert_equal :passed, outcome_with(start: "refused checksum\nready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n")
  end

  def test_console_lost_before_the_start_line_has_its_own_reason
    board = Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_reset: ->(_) { "" })
    def board.read(seconds) = @written.empty? ? super : nil
    assert_equal :console_lost, run_board(board:).outcome
  end

  def test_transcript_marks_dropped_tool_lines
    run_board(tool: Tool.new(@log, reset: [0, "#{'x' * 600}\n" + ("ok\n" * 300)]))
    text = File.read(Dir[File.join(@dir, "case-*.log")].first)
    assert_match(/46 lines of probe-rs output dropped/, text)
  end

  def test_two_runs_keep_two_transcripts
    2.times { run_board }
    assert_equal 2, Dir[File.join(@dir, "case-*.log")].size
  end

  def test_deadline_is_validated
    %w[0 -1 3601 x].each do |bad|
      assert_raises(SystemExit) do
        capture_io { Nrf54l15.main(["--config", "c", "--elf", "e", "--logs", "l", "--deadline", bad]) }
      end
    end
  end

  # ---- the tool's process --------------------------------------------------

  def test_tool_exiting_at_its_deadline_is_no_timeout
    pid = Process.spawn("true")
    sleep 0.3
    assert_equal [0, false], ToolRun.reap(pid, ToolRun.now - 1)
  end

  def test_tool_is_stopped_when_the_runner_is_interrupted
    file = File.join(@dir, "pid")
    thread = Thread.new { ToolRun.run(["sh", "-c", "echo $$ > #{file}; exec sleep 30"], 60) }
    thread.report_on_exception = false
    sleep 0.05 until File.size?(file)
    pid = Integer(File.read(file))
    thread.raise(Interrupt)
    assert_raises(Interrupt) { thread.join }
    assert_raises(Errno::ESRCH) { Process.kill(0, pid) }
  end

  # The process a tool leaves behind keeps the run waiting, and past the
  # deadline is stopped with the tool's group.
  def test_run_returns_once_the_whole_group_is_gone
    run = ToolRun.run(["sh", "-c", "sleep 0.5 > /dev/null 2>&1 &"], 30)
    assert_equal [0, false], [run.status, run.timed_out]
    started = ToolRun.now
    run = ToolRun.run(["sh", "-c", "sleep 30 > /dev/null 2>&1 & echo $!"], 1)
    assert_equal [nil, true], [run.status, run.timed_out]
    assert_operator ToolRun.now - started, :<, 10
    assert_raises(Errno::ESRCH) { Process.kill(0, Integer(run.output)) }
  end

  def test_console_write_is_bounded
    reader, writer = IO.pipe
    loop { writer.write_nonblock("x" * 4096) }
  rescue IO::WaitWritable
    console = SerialConsole.new(writer, write_seconds: 0.2)
    assert_raises(IOError) { console.write("start\n") }
  ensure
    [reader, writer].each { _1&.close }
  end

  # ---- probe-rs readers ----------------------------------------------------

  def test_probe_rs_readers_take_exact_forms
    assert_equal [0, 32, 0], ProbeRs.version("probe-rs 0.32.0 (git commit: crates.io)\n")
    refute ProbeRs.version_fits?("probe-rs 0.31.12\n")
    assert ProbeRs.listed?(Tool::OK["list"][1], PROBE)
    refute ProbeRs.listed?(Tool::OK["list"][1], "1366:1069:00105775274")
    assert_equal %w[d17205cd fd39d464], ProbeRs.words("00ffc304: d17205cd fd39d464\n", Nrf54l15::DEVICE_ID, 2)
    assert_nil ProbeRs.words("00ffc304: d17205cd fd39d464 00000000\n", Nrf54l15::DEVICE_ID, 2)
    assert_nil ProbeRs.words("00ffc304: d17205cd\n00ffc304: fd39d464 00000000\n", Nrf54l15::DEVICE_ID, 2)
    assert_equal :none, ProbeRs.verify_verdict("Verification successful\nVerification failed: x\n")
    assert_equal :none, ProbeRs.verify_verdict("  Verification successful\n")
  end

  # Whether every segment lies where this board's runner may load it.
  def loadable?(bytes)
    memory = [Nrf54l15::RRAM, Nrf54l15::RAM]
    ElfImage.new(bytes).stray(loads: memory, runs: memory).nil?
  end

  def test_elf_refusals
    assert loadable?(elf([[0x0, 0x0, 0x17_D000, 0x17_D000]]))
    assert loadable?(elf([[0x2000_0000, 0x1000, 0x10, 0x4_0000]]))
    refute loadable?(elf([[0x2000_0000, 0x1000, 0x10, 0x4_0001]]))
    refute loadable?(elf([[0x0, 0x17_CFFF, 0x2, 0x2]]))
    assert_raises(ElfImage::Malformed) { loadable?(elf([[0x0, 0x0, 0x4, 0x4]]).byteslice(0, 60)) }
    assert_raises(ElfImage::Malformed) { loadable?("not an elf") }
  end

  # ---- seeded runners ------------------------------------------------------

  # Starts on any ready line after the reset line, ack or not.
  class EagerOpening < Nrf54l15::Opening
    def step(line)
      @state = :await_ready_after_ack if @state == :await_ack && line.kind == :ready
      super
    end
  end

  def test_seeded_opening_without_the_ack_is_caught
    opening = EagerOpening.new(build: BUILD, reset_value: "1111111111111111", execution: "2222222222222222")
    sent = ["ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n"].filter_map { opening.take(_1, false) }
    refute_equal [:reset], sent.map { RunFormat.parse(_1.chomp).kind }, "the seed went unnoticed"
    assert_raises(RunFuzz::Broken) { Nrf54l15Fuzz.check(Nrf54l15Fuzz.seeds[1], Random.new(1), opening: EagerOpening) }
  end

  # Takes the begin line on trust.
  class TrustingRun < Nrf54l15::Run
    def begin_reasons(_heard) = SOFT
  end

  def test_seeded_run_trusting_the_begin_line_is_caught
    on_start = ->(e) { RunFormat.block(build: BUILD, execution: e, reasons: "00000001", result: "passed") }
    report = run_board(board: Board.new(@clock, start: "ready #{BUILD} #{SOFT} 0 #{NO_TOKEN}\n", on_start:), run_class: TrustingRun)
    assert_equal :passed, report.outcome, "the seed went unnoticed"
  end

  def test_fuzz_promises_hold_over_seeds_and_findings
    inputs = Nrf54l15Fuzz.seeds + Dir[File.join(Nrf54l15Fuzz::FINDINGS, "*")].sort.map { File.binread(_1) }
    inputs.each_with_index { |input, i| Nrf54l15Fuzz.check(input, Random.new(i)) }
  end
end
