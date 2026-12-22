# frozen_string_literal: true

# Tests of the host benchmark harness's readers (run.rb):
#
#   ruby bench/test_run.rb
#
# pmcstat's counting output, of one line and of several (a run longer than
# pmcstat's print interval), captured on a FreeBSD host; the output of a
# Benchmarks Game binary-trees program; and the refusals of the Benchmarks
# Game page reader; the table of groups, what the harness selects from it,
# and that a report gives no held-out program's own value; which programs'
# instruction starts are counted, and what the reader of their listing refuses.

require 'minitest/autorun'
require 'tmpdir'
require_relative 'run'
require_relative 'starts'

class TestRun < Minitest::Test
  EVENTS = %w[ex_ret_instr,usr ls_not_halted_cyc,usr].freeze

  # One program at one count, counted with a print interval longer than the
  # run (one line) and shorter (several lines, the last at the process's
  # exit); pmcstat writes no newline after the last line.
  ONE_LINE = "#  p/ex_ret_instr p/ls_not_halted_cyc \n       6000935458          2251154700"
  SEVERAL_LINES = "#  p/ex_ret_instr p/ls_not_halted_cyc \n" \
                  "       3105951217          1165220095 \n" \
                  "       2894984246          1085954387 \n" \
                  '                0                   0'

  def pmcstat(text) = BenchRun.read_pmcstat(text, EVENTS)

  def test_pmcstat_one_line
    assert_equal [6_000_935_458, 2_251_154_700], pmcstat(ONE_LINE)
  end

  # The lines are incremental: their sum is the one-line run's count of
  # the same work, to within the few instructions of a counter read.
  def test_pmcstat_several_lines_are_summed
    instructions, cycles = pmcstat(SEVERAL_LINES)
    assert_equal [6_000_935_463, 2_251_174_482], [instructions, cycles]
    assert_in_delta 6_000_935_458, instructions, 100
  end

  def test_pmcstat_refusals
    refused = {
      'no output' => '',
      'no counts' => "#  p/ex_ret_instr p/ls_not_halted_cyc \n",
      'no header' => "       6000935458          2251154700\n",
      'other events' => ONE_LINE.sub('p/ls_not_halted_cyc', 'p/unhalted-cycles'),
      'events swapped' => ONE_LINE.sub('p/ex_ret_instr p/ls_not_halted_cyc', 'p/ls_not_halted_cyc p/ex_ret_instr'),
      'a missing count' => "#{SEVERAL_LINES}\n 17\n",
      'a count that is no decimal' => SEVERAL_LINES.sub('2894984246', '2894984246.5'),
      'a count above 20 digits' => SEVERAL_LINES.sub('2894984246', '1' * 21),
      'a second header' => "#{ONE_LINE}\n#  p/ex_ret_instr p/ls_not_halted_cyc \n 1 2\n"
    }
    refused.each { |why, text| assert_nil pmcstat(text), why }
  end

  def binary_trees = BenchRun.benchmark(BenchRun::PROGRAMS.find { |p| p.name == 'binary-trees' })

  # The Benchmarks Game's binary-trees output at depth 4: every check is a
  # number of nodes, and their sum is the work at that depth.
  BG_OUTPUT = "stretch tree of depth 7\t check: 255\n" \
              "64\t trees of depth 4\t check: 1984\n" \
              "16\t trees of depth 6\t check: 2032\n" \
              "long lived tree of depth 6\t check: 127\n"

  def bg_result(stdout) = BenchRun.read_result(:bg, binary_trees, nil, stdout)

  def test_bg_output_sums_its_checks
    assert_equal 4398, binary_trees.workload.check_value(4)
    assert_equal [4398, nil], bg_result(BG_OUTPUT)
  end

  def test_bg_output_refusals
    assert_nil bg_result(''), 'no output'
    assert_nil bg_result("#{BG_OUTPUT}error\n"), 'a line without a check'
    assert_nil bg_result(BG_OUTPUT.sub("\t check: 127", ' check: 127')), 'a check without its tab'
  end

  # A page as the Benchmarks Game marks up its source: highlighting spans
  # and character references, then a second <pre> block of notes.
  PAGE = "<html><h2>source code</h2>\n<pre>\n<span class=\"com\">% a &lt;tree&gt;</span>\n" \
         "f(X) <span class=\"kwd\">when</span> X &gt; 0 &amp;&amp; X =&lt; 9 -&gt; &quot;&lt;b&gt;&quot;.\n" \
         "</pre>\n<pre>NOTES:</pre></html>\n"
  SOURCE = "\n% a <tree>\nf(X) when X > 0 && X =< 9 -> \"<b>\".\n"

  def test_bg_page_source
    Dir.mktmpdir do |dir|
      page = File.join(dir, 'page.html')
      File.write(page, PAGE)
      assert_equal SOURCE, BenchRun.bg_source(page, Digest::SHA256.hexdigest(PAGE))
    end
  end

  def test_bg_page_refusals
    Dir.mktmpdir do |dir|
      page = File.join(dir, 'page.html')
      pinned = Digest::SHA256.hexdigest(PAGE)
      assert_instance_of BenchRun::Unsupported, BenchRun.bg_source(page, pinned), 'a missing page'
      File.write(page, PAGE.sub('X &gt; 0', 'X &gt; 1'))
      assert_match(/SHA-256 .*, expected /, BenchRun.bg_source(page, pinned).reason, 'a page other than the pinned one')
      File.write(page, 'no source')
      assert_match(/no <pre> block/, BenchRun.bg_source(page, Digest::SHA256.hexdigest('no source')).reason)
    end
  end

  TABLE = "# Set\n\n#{BenchRun::GROUPS_HEADER}\n|---|---|---|\n| One | a+b | c |\n| Two | d |  |\n\ntext\n"

  def test_groups_of_a_table
    expected = { 'a' => 'tuning', 'b' => 'tuning', 'c' => 'held-out', 'd' => 'tuning' }
    assert_equal expected, BenchRun.groups(TABLE)
    assert_raises(BenchRun::Error, 'no table') { BenchRun.groups("# Set\n") }
    assert_raises(BenchRun::Error, 'a name in both groups') { BenchRun.groups(TABLE.sub('| c |', '| a |')) }
    assert_raises(BenchRun::Error, 'a cell too few') { BenchRun.groups(TABLE.sub('| d |  |', '| d |')) }
    assert_raises(BenchRun::Error, 'no rule line') { BenchRun.groups(TABLE.sub("|---|---|---|\n", '')) }
  end

  REQUIRED = %w[--build b --out o --clang c --wasi-sysroot s --wamr-bin w].freeze

  # The names selected by the options args, with towers held out.
  def selected(*args)
    group_of = BenchRun::PROGRAMS.to_h { |p| [p.name, p.name == 'towers' ? 'held-out' : 'tuning'] }
    BenchRun.selected_programs(BenchRun.options([*REQUIRED, *args]), group_of).map(&:name)
  end

  def test_selection
    refute_includes selected, 'towers'
    assert_equal ['towers'], selected('--group', 'held-out')
    assert_equal ['towers'], selected('--group', 'held-out', '--metric', 'instructions')
    assert_equal BenchRun::PROGRAMS.size, selected('--group', 'tuning,held-out').size
    assert_equal %w[tak towers], selected('--group', 'tuning,held-out', '--only', 'tak')
  end

  def test_selection_of_a_group_without_programs
    group_of = BenchRun::PROGRAMS.to_h { |p| [p.name, 'tuning'] }
    opts = BenchRun.options([*REQUIRED, '--group', 'held-out'])
    assert_match(/no ported program/, assert_raises(BenchRun::Error) { BenchRun.selected_programs(opts, group_of) }.message)
  end

  def test_selection_refusals
    refused = {
      'a held-out program by name' => [%w[--only towers], /run only with the whole group/],
      'and with its group' => [%w[--group held-out,tuning --only towers], /run only with the whole group/],
      'a layout probe on held-out programs' => [%w[--group held-out --probe-build p], /without a layout probe/],
      'an unknown group' => [%w[--group others], /no group others/],
      'an unknown program' => [%w[--only others], /no benchmark others/]
    }
    refused.each do |why, (args, message)|
      assert_match message, assert_raises(BenchRun::Error, why) { selected(*args) }.message, why
    end
  end

  # The families of a table, one of them of two programs; the groups of its
  # programs are the families'.
  def test_families_of_the_table
    table = "#{BenchRun::GROUPS_HEADER}\n|---|---|---|\n| Calls | tak ring+pong | towers |\n"
    families = [%w[tuning tak], %w[tuning ring pong], %w[held-out towers]]
    assert_equal families, BenchRun.families(table).map { |family| [family.group, *family.names] }
    assert_equal({ 'tak' => 'tuning', 'ring' => 'tuning', 'pong' => 'tuning', 'towers' => 'held-out' }, BenchRun.groups(table))
  end

  # Every program is in a group of the list, and every listed program with a
  # directory is one the harness runs.
  def test_programs_are_the_listed_ones
    group_of = BenchRun.groups(File.read(BenchRun::LIST))
    ported = group_of.keys.select { |name| File.directory?(File.join(BenchRun::REPO, 'bench', name)) }
    assert_equal ported.sort, BenchRun::PROGRAMS.map(&:name).sort
  end

  # A program is counted only from the tuning group, and an unknown name is
  # refused as everywhere.
  def test_starts_of_tuning_programs_only
    group_of = BenchRun.groups(File.read(BenchRun::LIST))
    tuning = BenchRun::PROGRAMS.select { |p| group_of[p.name] == 'tuning' }
    assert_equal tuning, BenchStarts.programs([], group_of)
    assert_equal %w[tak], BenchStarts.programs(%w[tak], group_of).map(&:name)
    { %w[tak deltablue] => /\Aheld out, so never counted: deltablue\z/, %w[others] => /no benchmark others/ }.each do |names, message|
      assert_match message, assert_raises(BenchRun::Error) { BenchStarts.programs(names, group_of) }.message
    end
  end

  LISTING = "0 LI 0 0 8 0 1\n2 SUB 0 1 0 0 8\n3 JNZ 0 0 -3 0 8\n5 RET 0 1 0 0 1\n"

  def test_starts_add_up_to_the_steps
    instructions = BenchStarts.read('loop', LISTING, 18)
    assert_equal LISTING, instructions.join
    assert_equal BenchStarts::Instruction.new(3, 'JNZ', 0, 0, -3, 0, 8), instructions[2]
    { 'a line less' => LISTING.sub(/^2 .*\n/, ''), 'a start less' => LISTING.sub(" 8\n5", " 7\n5"),
      'nothing' => '' }.each do |why, listing|
      assert_match(/not the 18 steps/, assert_raises(BenchRun::Error, why) { BenchStarts.read('loop', listing, 18) }.message, why)
    end
  end

  def test_starts_refuse_a_malformed_line
    ['2 SUB 0 1 0 8', '2 SUB 0 1 0 0 8 9', '2 sub 0 1 0 0 8', '2 SUB 0 1 0 0 -8', ''].each do |line|
      listing = LISTING.sub(/^2 .*$/, line)
      assert_match(/malformed line/, assert_raises(BenchRun::Error, line) { BenchStarts.read('loop', listing, 18) }.message)
    end
    assert_raises(BenchRun::Error, 'a cut last line') { BenchStarts.read('loop', LISTING.chomp, 18) }
  end

  def result(name, group, seconds)
    cell = if seconds
             { status: 'ok', small: 1, large: 2, fuel_per_unit: nil,
               per_unit: { seconds: { median: seconds, spread: 1.0 } } }
           else
             { status: 'failed', reason: 'exit status 1' }
           end
    { name: name, group: group, unit: 'iteration', cells: { 'c-native' => cell } }
  end

  # The report of results in groups of tuning and held_out programs.
  def report(*results, tuning: 2, held_out: 2)
    BenchRun.report(results, [BenchRun::IMPLS.first], :seconds, { 'tuning' => tuning, 'held-out' => held_out })
  end

  def test_report_gives_means_and_no_held_out_value
    text = report(result('a', 'tuning', 2e-6), result('b', 'tuning', 8e-6),
                  result('c', 'held-out', 3e-6), result('d', 'held-out', 12e-6))
    assert_includes text, "| tuning | 2 of 2 | 4 |\n| held-out | 2 of 2 | 6 |\n"
    assert_includes text, "| b | iteration | 8 |\n"
    refute_match(/^\| [cd] \|/, text)
  end

  # The result of a held-out program by hardware counters.
  def counted(name, instructions, cycles)
    values = { instructions: instructions, cycles: cycles }.transform_values { |v| { median: v, spread: 1.0 } }
    { name: name, group: 'held-out', unit: 'iteration',
      cells: { 'c-native' => { status: 'ok', small: 1, large: 2, fuel_per_unit: nil, per_unit: values } } }
  end

  def counted_report(*results)
    BenchRun.report(results, [BenchRun::IMPLS.first], :instructions, { 'tuning' => 1, 'held-out' => 2 })
  end

  def test_counted_report_gives_both_counters_means_and_no_held_out_value
    text = counted_report(counted('c', 2123, 3123), counted('d', 8000, 12_000))
    assert_match(/Instructions per unit.*\n\n.*\n.*\n.*\n\| held-out \| 2 of 2 \| 4121 \|/, text)
    assert_match(/Cycles per unit.*\n\n.*\n.*\n.*\n\| held-out \| 2 of 2 \| 6122 \|/, text)
    refute_match(/^\| [cd] \||[23]123|8000/, text)
    assert_includes counted_report(counted('c', 2, 0), counted('d', 8, 4)), '| held-out | 2 of 2 | 1 of 2 gave a value |'
  end

  # A mean over part of a group would give a held-out program's value away.
  def test_report_gives_no_mean_of_part_of_a_group
    [report(result('c', 'held-out', 3.217e-6)), report(result('c', 'held-out', 3.217e-6), held_out: 1)].each do |text|
      refute_includes text, '3.217'
    end
    assert_includes report(result('a', 'tuning', 2e-6)), "| tuning | 1 of 2 | group not complete |\n"
  end

  def test_report_of_a_group_not_run_or_partly_failed
    text = report(result('c', 'held-out', 3e-6), result('d', 'held-out', nil))
    assert_includes text, "| tuning | 0 of 2 | not run |\n| held-out | 2 of 2 | 1 of 2 gave a value |\n"
    assert_includes text, "| c | ok |\n| d | failed |\n"
  end
end
