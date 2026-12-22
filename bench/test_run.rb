# frozen_string_literal: true

# Tests of the host benchmark harness's readers (run.rb):
#
#   ruby bench/test_run.rb
#
# pmcstat's counting output, of one line and of several (a run longer than
# pmcstat's print interval), captured on a FreeBSD host; the output of a
# Benchmarks Game binary-trees program; and the refusals of the Benchmarks
# Game page reader.

require 'minitest/autorun'
require 'tmpdir'
require_relative 'run'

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
end
