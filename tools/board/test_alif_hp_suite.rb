# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Host cases of the Alif DevKit's board suite's own checks (alif_hp_suite.rb),
# over reports made from blocks in the run format and ELFs with the vector
# tables a case names: the start against the table, the tokens of two runs,
# the seeded runner's command file and reading, the split line, the clock's
# marks against the host's time, and the stop at a board that needs a hand.

require "minitest/autorun"
require_relative "alif_hp_host"
require_relative "alif_hp_suite"

class TestAlifHpSuite < Minitest::Test
  include AlifHpHost

  S = AlifHpSuite
  EXECUTION = "0123456789abcdef"

  def session(state = :ready) = AlifHp::Session.refused(nil).with(state:)

  def report(outcome, body = [], token: "1" * 16, state: :ready)
    text = RunFormat.block(build: BUILD, execution: EXECUTION, reasons: "00000000", result: "passed", body:)
    BoardRun::Report.new(outcome:, status: nil, shown: [TargetText.new("ready #{BUILD} 00000000 0 #{token}")],
                         block: text.lines.map { TargetText.new(_1) }, session: session(state), execution: EXECUTION)
  end

  # An ELF whose vector table begins with these words.
  def image(name, sp, entry)
    File.join(@dir, "alif_hp_#{name}.elf").tap do |path|
      File.binwrite(path, StandIn.elf([[0, 0, 8, 8]], contents: [[sp, entry].pack("V2")]))
    end
  end

  def context(elf, earlier: {}) = BoardSuite::Context.new(earlier:, elf:, firmware: @dir, smlm: nil, logs: @dir)

  def started(sp, pc) = report(:passed, ["out start sp #{sp}\n", *("out start pc #{pc}\n" if pc)])

  def test_a_start_from_the_table
    c = context(image("start", 0x2000_2138, 0x81))
    assert_nil S.started_from_table(started("20002138", "00000080"), c)
    assert_match(/not 20002138, 00000080/, S.started_from_table(started("20002038", "00000080"), c))
    assert_match(/entry 20002138, 00000100/, S.started_from_table(started("20002138", "00000100"), c))
    assert_match(/missing/, S.started_from_table(started("20002138", nil), c))
    assert_match(/no_ready, not passed/, S.started_from_table(report(:no_ready), c))
  end

  # Two images that share a stack or an entry show nothing about the table.
  def test_a_pair_that_starts_alike_fails
    image("start", 0x2000_2138, 0x81)
    good = started("200020b8", "00000100")
    assert_nil S.started_from_another_table(good, context(image("start_moved", 0x2000_20B8, 0x101)))
    assert_match(/start alike/, S.started_from_another_table(good, context(image("start_moved", 0x2000_20B8, 0x81))))
    assert_match(/start alike/, S.started_from_another_table(good, context(image("start_moved", 0x2000_2138, 0x101))))
  end

  def test_the_second_run_shows_a_token_of_its_own
    check = S.another_token("first")
    c = context(nil, earlier: { "first" => report(:passed) })
    assert_nil check.call(report(:passed, token: "2" * 16), c)
    assert_match(/showed the tokens/, check.call(report(:passed), c))
    unshown = context(nil, earlier: { "first" => report(:passed).with(shown: []) })
    assert_match(/showed the tokens/, check.call(report(:passed), unshown))
    assert_match(/failed, not passed/, check.call(report(:passed), context(nil, earlier: { "first" => report(:failed) })))
  end

  def test_a_seeds_token_gets_no_start_line
    assert_nil S.token_refused(report(:other_token).with(execution: nil))
    assert_match(/start line was sent/, S.token_refused(report(:other_token)))
    assert_match(/passed, not other_token/, S.token_refused(report(:passed)))
  end

  # Seed: a start that is wrong in another way than the seed's.
  def test_a_seeds_start_is_exactly_the_seeds
    image("start", 0x2000_2138, 0x81)
    moved = context(image("start_moved", 0x2000_20B8, 0x101))
    check = S.seeded_start(S::HALTED_WITH)
    assert_nil check.call(started("20002138", "00000100"), moved)
    assert_match(/not 20002138/, check.call(started("20002038", "00000100"), moved))
    assert_match(/interrupted, not passed/, check.call(report(:interrupted), moved))
    assert_match(/unnoticed/, S.seeded_start(->(c) { S.vectors(c.elf) }).call(started("200020b8", "00000100"), moved))
    set = S.seeded_start(S::STACK_SET)
    assert_nil set.call(started("20001fb8", "00000100"), moved)
    assert_match(/not 20001fb8/, set.call(started("20002138", "00000100"), moved))
  end

  # A seed that leaves the firmware waiting, and one a shared test reports.
  def test_a_shared_tests_seed_stops_at_its_own_check
    waits = S.waits_after("rung ok")
    assert_nil waits.call(report(:interrupted, ["out early ok\n", "out rung ok\n"]))
    assert_match(/after "early ok"/, waits.call(report(:interrupted, ["out early ok\n"])))
    assert_match(/passed, not interrupted/, waits.call(report(:passed, ["out rung ok\n"])))
    failed = S.check_failed("admitted")
    assert_nil failed.call(report(:failed, ["out early ok\n", "out admitted: none 00000000\n", "out later: x 00000001\n"]))
    assert_match(/failed at "early: x/, failed.call(report(:failed, ["out early: x 00000001\n", "out admitted: none 00000000\n"])))
    assert_match(/passed, not failed/, failed.call(report(:passed, ["out admitted ok\n"])))
  end

  def test_an_elf_that_cannot_be_read_fails_its_own_case
    kase = S.plain_case("start", "start", S.method(:started_from_table))
    assert_match(/is absent/, S.judge(kase, started("20002138", "00000080"), context(File.join(@dir, "none"))))
  end

  # One seeded run whose debugger printed these lines where the reset's
  # would be, through a tool whose list of probes needs no directory.
  def seeded_run(printed)
    board = @board = StandIn::Console.new(@clock, start_line: ->(e) { RunFormat.block(build: BUILD, execution: e, reasons: "00000000", result: "passed") })
    @calls = Tool.new(load: LOADED.sub(S::OtherStart::PRINTED, printed)) { |token| board.later(0, "ready #{BUILD} 00000000 0 #{token}\n") }
    S.other_start(below: 256).call(config:, elf: @elf, logs: @logs, console: ->(*, **) { board }, tool: @calls, clock: @clock,
                                   locks: File.join(@dir, "locks")).call {}
  end

  # The seeded runner changes the load's reset and nothing before it, and
  # goes on to the start line over an output that names no reset; its log
  # keeps that output.
  def test_the_seeded_runner
    sp, entry = "codecode".unpack("V2")
    set = format("wreg MSP, 0x%08x", sp - 256)
    go_to = format("setpc 0x%08x", entry & ~1)
    printed = format("J-Link>#{set}\nMSP = %08X\nJ-Link>#{go_to}\n", sp - 256)
    report = seeded_run(printed)
    assert_equal :passed, report.outcome
    assert_equal ["connect", "halt", "loadbin image.bin 0x0", "savebin readback.bin 0x0 0x40000", set, go_to, "go", "exit"],
                 @calls.files.first.fetch("load.jlink").lines(chomp: true)
    assert_includes File.read(report.session.debugger_log), "J-Link>#{set}"
    refute_includes File.read(report.session.debugger_log), "Reset delay"
    ["#{printed}Connect failed. Resetting via Reset pin and trying again.\n", "", printed.sub("MSP =", "PSP =")].each do |other|
      report = seeded_run(other)
      assert_equal [:not_run, :needs_hand], [report.outcome, report.session.state]
      assert_empty @board.written
    end
  end

  def test_a_split_line_is_sent_whole_in_two_parts
    console = StandIn::Console.new(@clock)
    S::Splitting.new(console, pause: ->(s) { console.written << s }).write("start 1234\n")
    assert_equal ["start", S::SPLIT_SECONDS, " 1234\n"], console.written
  end

  # Marks 1000 ticks apart at 500 Hz, the second's line in two reads.
  def marked(host_seconds, second: "%016x" % 1500)
    times = [10.0, 10.0 + host_seconds, 10.0 + host_seconds, 99.0]
    reads = ["", "out mark #{'%016x' % 500}\nout ma", "rk #{second[0, 9]}", "#{second[9..]}\n", nil]
    console = Struct.new(:reads) { def read(_) = reads.shift }.new(reads)
    heard = S::Heard.new(open: ->(*) { console }, clock: -> { times.shift }).open("path")
    5.times { heard.read(1) }
    [report(:passed, ["out tick hz 000001f4\n", "out mark #{'%016x' % 500}\n", "out mark #{second}\n"]), heard]
  end

  def test_the_rate_against_the_hosts_clock
    assert_nil S.rate(*marked(2.0))
    assert_nil S.rate(*marked(2.015))
    assert_match(/2.000 s by the board's clock, 2.100 s/, S.rate(*marked(2.1)))
    assert_match(/not two marks/, S.rate(report(:passed), marked(2.0).last))
    assert_match(/failed, not passed/, S.rate(report(:failed), marked(2.0).last))
    assert_nil S.rate_off(*marked(4.0))
    assert_match(/unnoticed/, S.rate_off(*marked(2.0)))
    assert_match(/not two marks/, S.rate_off(report(:passed), marked(2.0).last))
  end

  def test_a_standing_counter_is_said
    heard = ->(line) { Struct.new(:lines).new([[line, 0.0]]) }
    silent = report(:no_ready).with(block: [])
    assert_nil S.standing_counter(silent, heard.call("out the counter stands still"))
    assert_match(/did not say/, S.standing_counter(silent, heard.call("out the")))
    assert_match(/passed, not no_ready/, S.standing_counter(report(:passed), heard.call("out the counter stands still")))
  end

  def test_a_seeded_firmware_fails_at_its_own_line
    check = S.failed_at("near")
    assert_nil check.call(report(:failed, ["out near 00000001\n"]))
    assert_match(/another line/, check.call(report(:failed, ["out latest 00000001\n"])))
    assert_match(/passed, not failed/, check.call(report(:passed, ["out near 00000001\n"])))
  end

  def test_the_suite_stops_at_a_board_that_needs_a_hand
    cases = %w[one two three].map { S.plain_case(_1, "frame", S.outcome(:passed)) }
    out = StringIO.new
    run = ->(states) { S.run_cases(cases, prefix: "alif_hp_", firmware: @dir, out:) { report(:passed, state: states.shift) } }
    refute run.call(%i[ready needs_hand])
    assert_match(/^not run, since the board needs a hand: three\n2 of 3 cases as expected$/, out.string)
    assert run.call(%i[ready recovered ready])
    refute(S.run_cases(cases, prefix: "alif_hp_", firmware: @dir, out:) { report(:failed) })
  end

  def refused(ticks, cycles)
    body = [format("out window wait_1ms refused %08x %08x\n", ticks, cycles), "out window refused\n"]
    report(:failed, body).with(status: 3)
  end

  # Seeds: a counter that never ran, which neither seed's reason explains,
  # and each seed's window given to the other's check.
  def test_a_seeded_window_is_refused_for_its_own_reason
    paused, half = [S::PAUSED, S::HALF_RATE].map { S.refused_for(_1) }
    assert_nil paused.call(refused(400_000, 399_360), nil)
    assert_nil half.call(refused(200_000, 200_010), nil)
    assert_match(/refused with/, paused.call(refused(400_000, 0), nil))
    assert_match(/refused with/, half.call(refused(400_000, 0), nil))
    assert_match(/refused with/, paused.call(refused(200_000, 200_010), nil))
    assert_match(/refused with/, half.call(refused(400_000, 399_360), nil))
  end
end
