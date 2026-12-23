# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/ownership/test_ownership.rb

require "minitest/autorun"
require "strata"

class TestOwnership < Minitest::Test
  DIR = __dir__

  def self.database(*variants)
    files = ["ownership.dl", *variants].map { File.join(DIR, _1) }
    Strata.program(files: files).database(text: "")
  end

  def model = @@model ||= self.class.database.check!

  def rows(relation) = model.rows(relation).map { _1.to_h.values }.sort

  def reached?(**state) = rows(:reach).include?(state.values_at(:st, :span, :holder))

  def test_the_model_has_no_findings
    assert_equal [], self.class.database.check.findings.map(&:to_s)
  end

  # -- the exploration is not vacuous ----------------------------------------

  def test_the_states_of_a_device
    held = [%i[idle back], %i[idle room], %i[waiting back], %i[running back],
            %i[replied back], %i[replied bytes], %i[failed back],
            %i[timed_out back], %i[leaving back]]
    expected = held.product(%i[runs owes]).map(&:flatten) +
               [%i[idle back gone], %i[leaving back gone]]
    assert_equal expected.sort, rows(:reach)
  end

  # A slot starts again behind a reset, and its holder may end once more while
  # the old operation is still at the hardware.
  def test_a_second_end_while_a_reset_is_at_work
    assert reached?(st: :leaving, span: :back, holder: :runs)
    assert reached?(st: :leaving, span: :back, holder: :owes)
    assert_includes rows(:step), %i[leaving reset leaving]
    refute_includes rows(:asks), %i[leaving reset abort]
  end

  # -- what the tables derive ------------------------------------------------

  def test_what_the_unit_asks_of_the_bus_driver
    assert_equal [%i[running expire abort], %i[running reset abort], %i[waiting turn start]],
                 rows(:asks)
  end

  def test_when_a_device_signals
    expected = [%i[waiting expire], %i[running reply], %i[running fail], %i[running expire],
                %i[timed_out reply], %i[timed_out fail], %i[leaving reply], %i[leaving fail]]
    assert_equal expected.sort, rows(:signals)
  end

  # Every opening: what is lent refuses a second one, a fill needs a client with
  # nothing left, and a take answers with what is kept.
  def test_what_an_opening_answers
    rows(:opens).each do |form, st, span, answer|
      expected =
        if span != :back then :busy
        elsif form == :fill then st == :idle ? :lends : :busy
        else { replied: :lends, failed: :error, timed_out: :error }.fetch(st, :empty)
        end
      assert_equal expected, answer, [form, st, span].inspect
    end
  end

  # -- broken variants: each fires the constraints it names, and no other ----

  VARIANTS = {
    "bound_from_turn" => %i[time_ignored],
    "event_twice" => %i[stated_twice],
    "event_unstated" => %i[passed_over unstated],
    "failure_dropped" => %i[outcome_lost],
    "failure_lent" => %i[not_a_reply],
    "freed_at_timeout" => %i[freed_at_work],
    "late_reply_kept" => %i[inherited not_a_reply second_outcome],
    "late_reply_over_timeout" => %i[not_a_reply],
    "lent_before_quiet" => %i[lent_not_private not_closable],
    "opening_twice" => %i[stated_twice],
    "opening_unstated" => %i[unstated],
    "outcome_over_reset" => %i[inherited],
    "report_not_enough" => %i[report_not_last],
    "reset_passed_over" => %i[passed_over],
    "reset_with_scope_only" => %i[inherited],
    "span_over_reset" => %i[lent_not_private not_closable span_left_lent],
    "start_forgotten" => %i[work_not_accepted],
    "take_leaves_outcome" => %i[outcome_not_taken],
    "take_not_closed" => %i[not_closable],
    "take_starts_again" => %i[work_not_accepted],
    "timeout_forgotten" => %i[outcome_lost],
    "timeout_not_taken" => %i[passed_over],
    "turn_not_taken" => %i[turn_not_given],
    "waits_for_no_report" => %i[at_work_unturned]
  }.freeze

  VARIANTS.each do |name, labels|
    define_method("test_variant_#{name}") do
      findings = self.class.database("variant_#{name}.dl").check.findings
      assert(findings.all? { _1.is_a?(Strata::Violation) }, findings.map(&:to_s).inspect)
      assert_equal labels, findings.map(&:label).uniq.sort
    end
  end

  def test_every_variant_file_has_its_test
    files = Dir[File.join(DIR, "variant_*.dl")].map { File.basename(_1, ".dl").delete_prefix("variant_") }
    assert_equal VARIANTS.keys.sort, files.sort
  end

  # No entry of the step table can be another one unseen: each, led to any
  # other state or passed over, breaks a constraint.
  def test_every_wrong_step_is_found
    states = rows(:client).flatten
    rows(:step).each do |st, on, to|
      wrong = (states - [to]).map { "step(st: :#{st}, on: :#{on}, to: :#{_1})." }
      [*wrong, "stays(st: :#{st}, on: :#{on}, why: :empty)."].each do |entry|
        text = "altered(st: :#{st}, on: :#{on}). #{entry}"
        database = Strata.program(files: [File.join(DIR, "ownership.dl")], text: text).database(text: "")
        refute_empty database.check.findings, entry
      end
    end
  end

  # The names are closed domains: a rule that misspells one is refused when the
  # program is built, instead of matching nothing.
  def test_misspelt_names_are_refused
    { "step(st: :wating)" => "client", "step(on: :expired)" => "event",
      "reach(span: :lent)" => "span", "reach(holder: :ended)" => "holder" }.each do |atom, domain|
      error = assert_raises(Strata::ProgramError) do
        Strata.program(files: [File.join(DIR, "ownership.dl")], text: "forbid misspelt if #{atom}.")
      end
      assert_match(/not a known value of domain #{domain},/, error.message)
    end
  end
end
