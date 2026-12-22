# frozen_string_literal: true

# Tests of spec/run, the console lines of a board run and the reading the
# runner takes from them.
#
#   ruby -I tools/strata/lib spec/run/test_run.rb
#
# Every case asserts its complete list of findings. A forbidden sample is
# the format, or an accepted case, with a few edits, refused by the rule it
# breaks and any other rule the same edit breaks, each listed.

require "minitest/autorun"
require "strata"

class TestRun < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "run.dl")
  PROGRAM = Strata.program(files: [RULES])

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    tag_reads_as_hex: %i[t], tag_not_letters: %i[t], field_gap: %i[k p], variable_not_last: %i[k],
    checksum_not_last: %i[k], checksum_without_field: %i[k], untagged_not_record: %i[k],
    record_tagged: %i[k], sent_line_variable: %i[k], sent_lengths_differ: %i[k],
    sent_line_unchecked: %i[k], sent_line_placed: %i[k], block_frame_differs: [],
    line_bound_short: [], bounds_disordered: [], reason_is_result: %i[r],
    reading_differs: %i[r], result_unearned: %i[r], value_missing: %i[r o n], value_extra: %i[r o],
    line_twice: %i[r o], damaged_unchecked: %i[r o], ord_gap: %i[r o], run_misfit: %i[r],
    value_misfit: %i[r o n], status_misfit: %i[r o]
  }.freeze

  CASES = "readings"

  def case_text = File.read(File.join(DIR, "cases", "#{CASES}.dl"))

  def summary(finding)
    return [:duplicate, finding.relation, finding.key] if finding.is_a?(Strata::Duplicate)
    return finding.inspect unless finding.is_a?(Strata::Violation)

    [finding.label, *KEYS.fetch(finding.label).map { finding.bindings[_1] }]
  end

  def findings(database) = database.check.findings.map { summary(_1) }.uniq.sort_by(&:to_s)

  def assert_findings(expected, database)
    assert_equal expected.sort_by(&:to_s), findings(database)
  end

  def edited(text, edits, origin)
    edits.each do |from, to|
      raise "no #{from.inspect} in #{origin}" unless text.include?(from)

      text = text.sub(from, to)
    end
    text
  end

  # The format with each [from, to] edit applied once, and no case.
  def format_with(*edits) = Strata.program(text: edited(File.read(RULES), edits, "run.dl")).database

  # The cases with each [from, to] edit applied once, under the format.
  def cases_with(*edits) = PROGRAM.database(text: edited(case_text, edits, "#{CASES}.dl"))

  def rows(database, relation) = database.check!.rows(relation).map(&:to_h)

  # ---- the format ------------------------------------------------------------

  def test_format_has_no_findings
    assert_findings [], PROGRAM.database
  end

  def test_runner_lines_have_one_length
    constants = rows(PROGRAM.database, :constant).to_h { [_1[:name], _1[:value]] }
    assert_equal 32, constants.fetch(:runner_line_bytes)
    fixed = rows(PROGRAM.database, :fixed_bytes).to_h { [_1[:kind], _1[:bytes]] }
    assert_equal({ ack: 21, begin: 41, reset: 32, start: 32 }, fixed)
  end

  def test_tag_of_hex_letters_alone
    assert_findings [[:tag_reads_as_hex, "acd"]], format_with(['tag: "ack"', 'tag: "acd"'])
  end

  def test_tag_with_a_digit
    assert_findings [[:tag_not_letters, "o1t"]], format_with(['tag: "out"', 'tag: "o1t"'])
  end

  def test_field_gap
    assert_findings [[:field_gap, :ready, 5]],
                    format_with(["kind: :ready, position: 4", "kind: :ready, position: 5"])
  end

  def test_field_after_text
    assert_findings [[:variable_not_last, :out]],
                    format_with(["field(kind: :at, position: 1",
                                 "field(kind: :out, position: 2, name: :extra, form: :word).\n" \
                                 "field(kind: :at, position: 1"])
  end

  def test_field_after_checksum
    assert_findings [[:checksum_not_last, :start], [:sent_lengths_differ, :reset]],
                    format_with(["field(kind: :start, position: 2, name: :checksum, form: :word).",
                                 "field(kind: :start, position: 2, name: :checksum, form: :word).\n" \
                                 "field(kind: :start, position: 3, name: :pad, form: :word)."])
  end

  def test_checksum_field_without_coverage
    assert_findings [[:checksum_without_field, :ack]],
                    format_with(["field(kind: :refused,",
                                 "field(kind: :ack, position: 2, name: :checksum, form: :word).\n" \
                                 "field(kind: :refused,"])
  end

  def test_untagged_line_of_text
    assert_findings [[:untagged_not_record, :trace]],
                    format_with(["name: :record, form: :record", "name: :record, form: :text"])
  end

  def test_tagged_record
    assert_findings [[:record_tagged, :out]], format_with(["name: :text, form: :text", "name: :text, form: :record"])
  end

  def test_runner_line_of_variable_length
    assert_findings [[:sent_line_variable, :start]],
                    format_with(["field(kind: :start, position: 1, name: :execution, form: :identifier)",
                                 "field(kind: :start, position: 1, name: :execution, form: :point)"])
  end

  def test_runner_lines_of_two_lengths
    assert_findings [[:sent_lengths_differ, :start]],
                    format_with(["field(kind: :start, position: 1, name: :execution, form: :identifier)",
                                 "field(kind: :start, position: 1, name: :execution, form: :word)"])
  end

  def test_runner_line_unchecked
    assert_findings [[:checksum_without_field, :start], [:sent_line_unchecked, :start]],
                    format_with(["checksum(kind: :start, covers: :line).\n", ""])
  end

  def test_runner_line_placed_in_a_block
    assert_findings [[:sent_line_placed, :reset]],
                    format_with(["from: :runner, place: :sent).      # reset", "from: :runner, place: :body).      # reset"])
  end

  def test_end_line_without_result
    assert_findings [[:block_frame_differs]],
                    format_with(["name: :result, form: :result", "name: :result, form: :word"])
  end

  def test_line_bound_below_a_line
    assert_findings [[:line_bound_short]], format_with(["value: 256)", "value: 40)"])
  end

  def test_block_bound_past_run_bound
    assert_findings [[:bounds_disordered]], format_with(["value: 4194304)", "value: 1000)"])
  end

  def test_reason_named_as_a_result
    assert_findings [[:reason_is_result, :passed]],
                    format_with(["reason(name: :no_block, rank: 12).",
                                 "reason(name: :no_block, rank: 12).\nreason(name: :passed, rank: 13)."])
  end

  # ---- the reading -----------------------------------------------------------

  def test_cases_read_as_expected
    database = PROGRAM.database(text: case_text)
    assert_findings [], database
    readings = rows(database, :reading).to_h { [_1[:run], _1[:outcome]] }
    expected = rows(database, :expected).to_h { [_1[:run], _1[:outcome]] }
    assert_equal expected, readings
  end

  # Every reason and every result is some case's reading, so no rule of
  # the reading is untested.
  def test_cases_reach_every_reading
    database = PROGRAM.database(text: case_text)
    outcomes = rows(database, :reading).map { _1[:outcome] }.uniq.sort
    every = (rows(database, :reason).map { _1[:name] } + rows(database, :result).map { _1[:name] }).sort
    assert_equal every, outcomes
  end

  # Seeded faults of the reading, each a rule of run.dl taken out: the
  # reading then gives a result result_unearned refuses.
  def seeded(rule) = Strata.program(text: edited(File.read(RULES), [[rule, ""]], "run.dl")).database(text: case_text)

  def unearned(database) = findings(database).select { _1.first == :result_unearned }.map(&:last).sort

  def test_reader_that_skips_the_execution
    rule = File.read(RULES)[/^event\(run: r, ord: o, reason: :other_execution\).*?\.\n/m]
    assert_equal %i[end_other stale_block], unearned(seeded(rule))
  end

  def test_reader_that_skips_the_checksum
    rule = File.read(RULES)[/^event\(run: r, ord: o, reason: :checksum\).*?\.\n/m]
    assert_equal %i[damaged], unearned(seeded(rule))
  end

  def test_expected_reading_differs
    assert_findings [[:reading_differs, :fails]],
                    cases_with(["expected(run: :fails, outcome: :failed)", "expected(run: :fails, outcome: :passed)"])
  end

  def test_case_field_missing
    assert_findings [[:value_missing, :fails, 2, :status]],
                    cases_with(["value(run: :fails, ord: 2, field: :status, text: \"0000002a\").\n", ""])
  end

  def test_case_field_extra
    assert_findings [[:value_extra, :fails, 2]],
                    cases_with(["expected(run: :fails,",
                                "value(run: :fails, ord: 2, field: :point, text: \"x\").\nexpected(run: :fails,"])
  end

  def test_case_checksum_stated
    assert_findings [[:value_extra, :fails, 2]],
                    cases_with(["expected(run: :fails,",
                                "value(run: :fails, ord: 2, field: :checksum, text: \"00000000\").\nexpected(run: :fails,"])
  end

  def test_case_line_twice
    assert_findings [[:duplicate, :arrived, { run: :refused, ord: 1 }], [:line_twice, :refused, 1]],
                    cases_with(["expected(run: :refused,", "garbled(run: :refused, ord: 1, bytes: 3).\nexpected(run: :refused,"])
  end

  def test_case_partial_line_not_last
    assert_findings [[:line_twice, :interrupted, 2]],
                    cases_with(["partial(run: :interrupted, ord: 3, bytes: 7)", "partial(run: :interrupted, ord: 2, bytes: 7)"],
                               ["got(run: :interrupted, ord: 2, kind: :at).\nvalue(run: :interrupted, ord: 2,",
                                "got(run: :interrupted, ord: 3, kind: :at).\nvalue(run: :interrupted, ord: 3,"])
  end

  def test_case_damaged_line_without_checksum
    assert_findings [[:damaged_unchecked, :damaged, 1], [:reading_differs, :damaged]],
                    cases_with(["damaged(run: :damaged, ord: 2).", "damaged(run: :damaged, ord: 1)."])
  end

  def test_case_ord_gap
    assert_findings [[:ord_gap, :refused, 2]],
                    cases_with(["got(run: :refused, ord: 1, kind: :refused).\nvalue(run: :refused, ord: 1,",
                                "got(run: :refused, ord: 2, kind: :refused).\nvalue(run: :refused, ord: 2,"])
  end

  def test_case_run_misfit
    assert_findings [[:run_misfit, :silent]],
                    cases_with(["run(id: :silent, build: \"1234abcd\"", "run(id: :silent, build: \"1234ABCD\""])
  end

  def test_case_value_misfit
    assert_findings [[:value_misfit, :passes, 2, :point], [:value_misfit, :passes, 4, :record]],
                    cases_with(["text: \"engine_ready\"", "text: \"engine-ready\""], ["text: \"0100000a2b\"", "text: \"0100000a2\""])
  end

  def test_case_status_of_a_pass
    assert_findings [[:status_misfit, :passes, 5]],
                    cases_with(["value(run: :passes, ord: 5, field: :status, text: \"00000000\")",
                                "value(run: :passes, ord: 5, field: :status, text: \"00000001\")"])
  end
end
