# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Tests of the search for instruction patterns:
#
#   RUNTIME_TESTS=DIR ruby tools/isa-search/test_isa_search.rb
#
# DIR holds the bench counter and the writer of its test images, as make check
# C=isa-search builds them. The other inputs are small listings whose patterns are known by hand.
# Where one method of the search decides a check, the check is also run with
# that method at fault, and must then fail.

require 'minitest/autorun'
require 'fileutils'
require 'open3'
require 'tmpdir'
require_relative 'isa_search'

class TestIsaSearch < Minitest::Test
  OPCODES = IsaSearch.opcodes

  def instructions(listing) = listing.lines.map { _1.split.last.to_i }.sum.then { BenchStarts.read('listing', listing, _1) }

  def program(name, listing, family: name) = IsaSearch.program(name, family, instructions(listing), OPCODES)

  # The starts of each pattern of the listing, by the pattern's text.
  def starts(listing)
    found = program('p', listing)
    found.runs.keys.to_h { [_1.to_s, found.starts_of(_1)] }
  end

  # The rows of the programs, by the text of their patterns.
  def rows(programs, **) = IsaSearch.rows(programs, **).to_h { [_1.pattern.to_s, _1] }

  # Runs the check with the method name of owner replaced by fault: the check
  # must fail.
  def assert_bites(owner, name, fault, &)
    sound = owner.method(name)
    owner.define_singleton_method(name, &fault)
    assert_raises(Minitest::Assertion, "the check passes with #{name} at fault", &)
  ensure
    owner.define_singleton_method(name, sound)
  end

  # The test 8 < i and its branch, whose delta is back; the slot of i is 0.
  def loop_test(back) = "0 LI 1 0 8 0 10\n4 LT 1 0 0 0 10\n7 JNZ 1 0 #{back} 0 10\n11 RET 0 0 0 0 1\n"

  def test_a_branch_target_opens_a_pattern
    triple = 'LI a, #; LT a, b; JNZ a'
    check = lambda do
      assert_equal 10, starts(loop_test(-7))[triple]
      assert_equal({ 'LT a, b; JNZ a' => 10 }, starts(loop_test(-3)))
    end
    check.call
    assert_bites(IsaSearch::Patterns, :targets, ->(*) { [] }, &check)
  end

  # A branch, a call, a return and the jump that ends the code, each but
  # the last followed by an instruction that shares its slot; the return ends
  # a function.
  def test_an_instruction_after_a_transfer_is_in_no_pattern
    listing = "0 JNZ 1 0 4 0 5\n4 MOV 2 1 0 0 5\n7 CALL 1 0 0 0 5\n11 LDF 0 1 3 0 5\n17 RET 0 1 0 0 5\n20 MOV 0 1 0 0 1\n23 JMP 0 0 -23 0 1\n"
    assert_equal({ 'MOV a, b; CALL b' => 5, 'LDF a, b; RET a, #' => 5 }, starts(listing))
  end

  # A field load and a copy: of the word loaded, of the object, and of a word
  # that the load does not touch.
  def test_a_pattern_tells_which_slots_are_shared
    listing = "0 LDF 1 0 3 0 5\n6 MOV 2 1 0 0 5\n9 YIELD 0 0 0 0 5\n10 LDF 1 0 3 0 7\n16 MOV 2 0 0 0 7\n19 YIELD 0 0 0 0 7\n" \
              "20 LDF 1 0 3 0 9\n26 MOV 2 3 0 0 9\n29 RET 0 0 0 0 1\n"
    check = -> { assert_equal({ 'LDF a, b; MOV c, a' => 5, 'LDF a, b; MOV c, b' => 7 }, starts(listing)) }
    check.call
    by_opcodes = lambda do |run, _rows|
      IsaSearch::Pattern.new(members: run.map { IsaSearch::Member.new(mnemonic: _1.mnemonic, a: [], b: [], immediate: false) })
    end
    assert_bites(IsaSearch::Patterns, :name, by_opcodes, &check)
    assert_bites(IsaSearch::Patterns, :joined?, ->(*) { true }, &check)
  end

  # An operand of several slots names each of them.
  def test_slots_of_an_operand
    listing = "0 MOV 5 1 0 0 5\n3 LDE 3 4 2 5 5\n9 FADD64 2 4 0 0 5\n12 YIELD 0 0 0 0 5\n13 LI 1 0 7 0 5\n17 RET 0 2 0 0 5\n"
    assert_empty ['MOV a, b; LDE c, [d a]', 'LDE a, [b c]; FADD64 [d a], [b c]', 'LI a, #; RET [b a], #'] - starts(listing).keys
  end

  # One program copies a word and branches on it, one adds a constant, one
  # does neither; each other instruction shares no slot.
  COPY = "0 MOV 1 0 0 0 %d\n3 JNZ 1 0 4 0 %d\n7 RET 0 0 0 0 %d\n"
  ADDITION = "0 LI 1 0 %d 0 60\n4 ADDO 0 1 0 0 60\n7 RET 0 0 0 0 180\n"
  NEITHER = "0 LI 1 0 0 0 1\n4 RET 0 0 0 0 1\n"

  def test_repeated_work_does_not_change_the_order
    ranked = ->(times) { rows([program('copy', format(COPY, *[10, 10, 80].map { _1 * times })), program('add', format(ADDITION, 1))]).keys }
    check = lambda do
      assert_equal ['LI a, #; ADDO b, a', 'MOV a, b; JNZ a'], ranked.(1)
      assert_equal ranked.(1), ranked.(100)
    end
    check.call
    assert_bites(IsaSearch, :removable, ->(pattern, programs) { programs.sum { _1.starts_of(pattern) * pattern.removable } }, &check)
  end

  # The copy is in one family alone; the addition is in two.
  def test_a_row_that_rests_on_one_family
    programs = [program('copy', format(COPY, 40, 40, 20), family: 'copies'), program('copier', format(COPY, 40, 40, 20), family: 'copies'),
                program('add', format(ADDITION, 1)), program('increment', format(ADDITION, 9))]
    check = lambda do
      copy, addition = rows(programs).values_at('MOV a, b; JNZ a', 'LI a, #; ADDO b, a')
      assert_equal ['copies', true, 0, 1, 2], [copy.strongest, copy.resting, copy.without, copy.families, copy.programs]
      assert_equal ['add', false, 1/15r, 2, 2], [addition.strongest, addition.resting, addition.without, addition.families, addition.programs]
    end
    check.call
    assert_bites(IsaSearch, :without, ->(_family, all) { all }, &check)
  end

  def test_the_figures_of_a_row
    row = rows([program('add', format(ADDITION, 1)), program('more', format(ADDITION, 9)), program('neither', NEITHER)]).fetch('LI a, #; ADDO b, a')
    assert_equal [2/15r, 2/15r, 4/9r], [row.share, row.removable, row.code_share]
    assert_equal [{ 'LI' => 1 }, [1, 9]], [row.placing, row.constants]
    assert_equal IsaSearch::Place.new(program: 'add', pc: 0), row.place
    assert_equal 'load a constant into a; add a to b, checked', row.pattern.words
  end

  # Three loads from one object are two overlapping pairs. The pair starts
  # more often at its second place, in the program where it is rarer.
  def test_a_pattern_that_overlaps_itself
    loads = "0 LDF 1 0 3 0 %d\n6 LDF 2 0 3 1 %d\n12 LDF 3 0 3 2 %d\n18 RET 0 0 0 0 %d\n"
    row = rows([program('rare', format(loads, 1, 1, 1, 7)), program('often', "0 LDF 1 0 3 0 1\n6 LDF 2 0 3 1 1\n12 YIELD 0 0 0 0 1\n" \
                                                                       "13 LDF 1 0 3 0 3\n19 LDF 2 0 3 1 3\n25 RET 0 0 0 0 1\n")]).fetch('LDF a, b; LDF c, b')
    assert_equal [(3/4r + 4/6r) / 2, (2/10r + 4/10r) / 2], [row.code_share, row.share]
    assert_equal IsaSearch::Place.new(program: 'often', pc: 13), row.place
  end

  # Five loads in a row from one object hold four overlapping pairs, of which
  # two could be replaced, and three overlapping triples, of which one could.
  # The pair after them overlaps none of these.
  def test_what_a_pattern_that_overlaps_itself_could_remove
    loads = "0 LDF 1 0 3 0 1\n6 LDF 2 0 3 1 1\n12 LDF 3 0 3 2 1\n18 LDF 4 0 3 3 1\n24 LDF 5 0 3 4 1\n30 YIELD 0 0 0 0 1\n" \
            "31 LDF 1 0 3 0 2\n37 LDF 2 0 3 1 2\n43 RET 0 0 0 0 1\n"
    check = lambda do
      pair, triple = rows([program('p', loads)]).values_at('LDF a, b; LDF c, b', 'LDF a, b; LDF c, b; LDF d, b')
      assert_equal [6/11r, 4/11r, 3/11r, 2/11r], [pair.share, pair.removable, triple.share, triple.removable]
    end
    check.call
    overlapping = ->(pattern, programs) { IsaSearch.share(pattern, programs) * pattern.removable }
    assert_bites(IsaSearch, :removable, overlapping, &check)
  end

  # The pattern of the families one and two together is first with both and
  # second without one, whose two programs hold most of it.
  def test_a_row_that_falls_out_of_a_short_report
    programs = [program('a', format(COPY, 30, 30, 40), family: 'one'), program('b', format(COPY, 30, 30, 40), family: 'one'),
                program('c', format(COPY, 40, 40, 20), family: 'two'), program('d', format(ADDITION, 1)),
                program('e', "0 LI 1 0 1 0 45\n4 ADDO 0 1 0 0 45\n7 RET 0 0 0 0 10\n")]
    resting = ->(limit) { rows(programs, limit:).transform_values { [_1.strongest, _1.resting] } }
    assert_equal({ 'MOV a, b; JNZ a' => ['one', true] }, resting.(1))
    assert_equal ['one', false], resting.(2).fetch('MOV a, b; JNZ a')
  end

  def test_the_numbers_a_pattern_loads
    wide = "0 LI 1 0 %d 0 1\n4 LIH 1 0 %d 0 1\n8 RET 0 0 0 0 1\n"
    row = rows([program('one', format(wide, 0, 1)), program('minus', format(wide, 0xfffe, 0xffff))]).fetch('LI a, #; LIH a, #')
    assert_equal [[-2, 65_536], { 'LI' => 1, 'LIH' => 1 }], [row.constants, row.placing]
  end

  def test_every_worded_opcode_is_one
    assert_empty IsaSearch::WORDS.keys - OPCODES.keys
    assert_empty IsaSearch::PLACING - OPCODES.keys
  end

  # What make's build directory would hold, with a compiler that writes an
  # empty image and a counter that prints output.
  def search(output, *names)
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      { 'bin/smlmc' => ': > "$3"', 'runtime/plain/test/bench_counter' => "cat <<'END'\n#{output}END" }.each do |path, body|
        file = File.join(dir, 'build', path)
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, "#!/bin/sh\n#{body}\n")
        File.chmod(0o755, file)
      end
      out = File.join(dir, 'out')
      yield -> { capture_io { IsaSearch.main([File.join(dir, 'build'), out, *names]) } }, File.join(out, 'report.md')
    end
  end

  # The report of an earlier run, which no failed run may leave behind.
  def stale(report)
    FileUtils.mkdir_p(File.dirname(report))
    File.write(report, 'of an earlier run')
  end

  # The counter's output for a run of tak that gave its check value.
  def tak(listing, steps, value: nil)
    value ||= BenchRun.benchmark(BenchRun::PROGRAMS.find { _1.name == 'tak' }).workload.check_value(1)
    format("returned %08x fuel 1 heap_bytes 1 steps %d\n%s", value % 2**32, steps, listing)
  end

  def test_only_tuning_programs_are_named
    check = lambda do
      { 'deltablue' => /held out/, 'others' => /no benchmark others/ }.each do |name, message|
        search('', 'tak', name) do |run, report|
          stale(report)
          assert_match message, assert_raises(BenchRun::Error, &run).message
          assert_empty Dir.children(File.dirname(report))
        end
      end
    end
    check.call
    sound = BenchRun.method(:groups)
    assert_bites(BenchRun, :groups, ->(text) { sound.call(text).transform_values { 'tuning' } }, &check)
  end

  def test_a_run_that_cannot_be_read
    check = lambda do
      { /tak: a malformed line/ => tak(loop_test(-7).sub('LT', 'lt'), 31), /tak: returned 5, not/ => tak(loop_test(-7), 31, value: 5),
        /tak: 31 starts listed, not the 32/ => tak(loop_test(-7), 32), /tak: PC 4: .* no LTX/ => tak(loop_test(-7).sub('LT', 'LTX'), 31),
        /tak: a branch to PC 1,/ => tak(loop_test(-6), 31) }.each do |message, output|
        search(output, 'tak') do |run, report|
          stale(report)
          assert_match message, assert_raises(BenchRun::Error, &run).message
          refute_path_exists report
        end
      end
    end
    check.call
    lenient = lambda do |_name, listing, _steps|
      listing.lines.filter_map { BenchStarts::LINE.match(_1) }.map { |m| BenchStarts::Instruction.new(m[1].to_i, m[2], *m.captures.drop(2).map(&:to_i)) }
    end
    assert_bites(BenchStarts, :read, lenient, &check)
  end

  def test_the_report
    search(tak(loop_test(-7), 31), 'tak') do |run, report|
      run.call
      text = File.read(report)
      assert_match(/^Commit \h{40}/, text)
      assert_match(/^Not counted: .*\brichards\b.*\bcd\b/, text)
      refute_match(/deltablue/, text)
      assert_includes text, '| 1 | `LI a, #; LT a, b; JNZ a` | load a constant into a; set a to whether a is below b; branch if a is not zero ' \
                            '| 32.26 | 64.52 | 0.00 (tak+recursive) *one family* | 1 of 3: 1 LI | 1 | 1 | 75.00 | 8 | tak, PC 0 |'
      assert_includes text, '| tak | tak+recursive | 4 | 31 |'
      run.call
      assert_equal text, File.read(report)
    end
  end

  # The loop of the counter's test image: its known sequence starts 3000
  # times.  A counter that takes operand B for an instruction lists none
  # where the loop's branches lead.
  def test_a_counted_program
    known = ['SUB a, b; MOV c, a', 'SUB a, b; MOV c, a; JNZ a', 'MOV a, b; JNZ b'].to_h { [_1, 3000] }
    assert_equal known, starts(counted('bench_counter'))
    assert_raises(BenchRun::Error) { starts(counted('bench_counter_seed_operand')) }
  end

  # FAULT holds its number in A, a shift its count in B, a load its constant
  # after both.
  def test_a_number_in_any_operand
    assert_equal %w[FAULT LI SHL], %w[ADD FAULT LI MOV SHL].select { OPCODES.fetch(_1).immediate? }
  end

  def counted(counter)
    tests = ENV.fetch('RUNTIME_TESTS') { flunk 'RUNTIME_TESTS names no build of the runtime tests: run make check C=isa-search' }
    Dir.mktmpdir do |dir|
      assert system(File.join(tests, 'bench_runner_images'), dir), 'no test image'
      output, = Open3.capture2(File.join(tests, counter), '--starts', File.join(dir, 'starts.img'))
      output.partition("\n").last
    end
  end
end
