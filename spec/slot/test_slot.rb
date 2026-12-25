# frozen_string_literal: true

# Tests of spec/slot: the app slot of a board's flash and the lines of the
# ready-made firmware's report.
#
#   ruby -I tools/strata/lib spec/slot/test_slot.rb
#
# Every case asserts its complete list of findings. A forbidden sample is
# the specification with a few edits, refused by the rule it breaks and any
# other rule the same edit breaks, each listed.

require "minitest/autorun"
require "strata"

class TestSlot < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "slot.dl")
  CASES = %w[units reports].map { File.join(DIR, "cases", "#{_1}.dl") }.freeze
  PROGRAM = Strata.program(files: [RULES])

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    header_gap: %i[n], slot_unaligned: %i[c], capacity_unaligned: %i[c], capacity_empty: %i[c],
    slot_past_flash: %i[c], header_past_unit: %i[c], identity_over_start: %i[c], identity_past_unit: %i[c],
    slot_over_identity: %i[c], state_differs: %i[u], state_not_one: %i[u], magic_reads_erased: [],
    present_past_flash: %i[u], whole_differs: %i[r],
    number_not_fixed: %i[f], state_word_long: %i[w], state_without_words: %i[f],
    tag_not_letters: %i[t], field_gap: %i[k p], text_not_last: %i[k], line_bound_short: %i[k],
    line_unreached: %i[k], line_never_closes: %i[k], opening_follows: %i[a], line_after_close: %i[b],
    repeat_unbounded: %i[k], repeat_without_bound: %i[k], state_unsaid: %i[s],
    state_line_out_of_place: %i[k], second_line_no_state: %i[k], identity_start_long: %i[f]
  }.freeze

  # Each rule's sample: the edits of the specification that break it, and
  # everything the edits break.
  SAMPLES = {
    header_gap: [[["header_field(position: 4", "header_field(position: 5"]], [[:header_gap, :digest]]],
    slot_unaligned: [[["slot_offset: 1048576", "slot_offset: 1048577"]], [[:slot_unaligned, :rp2040]]],
    capacity_unaligned: [[["capacity: 262144)", "capacity: 262143)"]], [[:capacity_unaligned, :rp2040]]],
    capacity_empty: [[["capacity: 262144)", "capacity: 0)"]], [[:capacity_empty, :rp2040]]],
    slot_past_flash: [[["flash_bytes: 2097152", "flash_bytes: 1310720"]], [[:slot_past_flash, :rp2040]]],
    header_past_unit: [[["name: :digest, size: 32", "name: :digest, size: 5000"], ["size: 1..32", "size: 1..5000"]],
                       [[:header_past_unit, :rp2040]]],
    identity_over_start: [[["identity_offset: 512", "identity_offset: 256"]], [[:identity_over_start, :rp2040]]],
    identity_past_unit: [[["identity_offset: 512", "identity_offset: 3969"]], [[:identity_past_unit, :rp2040]]],
    slot_over_identity: [[["slot_offset: 1048576", "slot_offset: 0"]], [[:slot_over_identity, :rp2040]]],
    magic_reads_erased: [[["value: 0x744C6D73", "value: 0xFFFFFFFF"]], [[:magic_reads_erased]]],
    number_not_fixed: [[["alphabet: :hex, least: 8", "alphabet: :hex, least: 1"]], [[:number_not_fixed, :word]]],
    state_word_long: [[["app_state(name: :escalated)", "app_state(name: :escalated_stop)"]],
                      [[:state_word_long, "escalated_stop"]]],
    state_without_words: [[["form(name: :app_state,", "form(name: :mood, alphabet: :state, least: 1, most: 9).\nform(name: :app_state,"]],
                          [[:state_without_words, :mood]]],
    tag_not_letters: [[['tag: "more"', 'tag: "mo re"']], [[:tag_not_letters, "mo re"]]],
    tag_empty: [[['tag: "more"', 'tag: ""']], [[:tag_not_letters, ""]]],
    field_gap: [[["kind: :faulted, position: 2", "kind: :faulted, position: 3"]], [[:field_gap, :faulted, 3]]],
    text_not_last: [[["name: :version, form: :name", "name: :version, form: :text"]], [[:text_not_last, :identity]]],
    line_bound_short: [[["name: :line_bytes, value: 128", "name: :line_bytes, value: 100"]],
                       [[:line_bound_short, :identity]]],
    line_unreached: [[["follow(from: :need, to: :holder).\n", ""]], [[:line_unreached, :holder]]],
    identity_start_long: [[["f > 9.", "f > 0."]], [[:identity_start_long, 1]]],
    line_never_closes: [[["follow(from: :more, to: :close).\n", ""]], [[:line_never_closes, :more]]],
    opening_follows: [[["follow(from: :more, to: :close).", "follow(from: :more, to: :close).\nfollow(from: :none, to: :identity)."]],
                      [[:opening_follows, :none], *%i[identity none].map { [:repeat_unbounded, _1] }]],
    line_after_close: [[["follow(from: :more, to: :close).", "follow(from: :more, to: :close).\nfollow(from: :close, to: :more)."]],
                       [[:line_after_close, :more], *%i[close more].map { [:repeat_unbounded, _1] }]],
    repeat_unbounded: [[["repeated(kind: :name, bound: :report_names).\n", ""]], [[:repeat_unbounded, :name]]],
    repeat_without_bound: [[["bound: :report_names)", "bound: :names)"]], [[:repeat_without_bound, :name]]],
    state_unsaid: [[["state_line(state: :none, kind: :none).\n", ""]],
                   [[:state_unsaid, :none], [:second_line_no_state, :none]]],
    state_line_out_of_place: [[["state_line(state: :none, kind: :none)", "state_line(state: :none, kind: :more)"]],
                              [[:state_line_out_of_place, :more], [:second_line_no_state, :none]]],
    second_line_no_state: [[["follow(from: :more, to: :close).", "follow(from: :more, to: :close).\nfollow(from: :identity, to: :close)."]],
                           [[:second_line_no_state, :close]]]
  }.freeze

  # Faults of the decision and of the order: the edit, and the cases that
  # then differ.
  CASE_FAULTS = {
    "capacity: k), n <= k.\n\nrelation decided" =>
      ["capacity: k), k > 0, n >= 0.\n\nrelation decided",
       [[:state_differs, :cut_write], [:present_past_flash, :cut_write], [:state_differs, :too_large]]],
    "unit_erased(unit: u) if unit(id: u, header_erased: 1, rest_erased: 1)" =>
      ["unit_erased(unit: u) if unit(id: u, header_erased: 1)", [[:state_differs, :erased_start]]],
    "decided(unit: u, state: :foreign) if unit(id: u), not unit_erased(unit: u), not" =>
      ["decided(unit: u, state: :foreign) if unit(id: u), not", [[:state_not_one, :erased]]],
    "follow(from: :damaged, to: :close)." =>
      ["follow(from: :damaged, to: :close).\nfollow(from: :damaged, to: :app).", [[:whole_differs, :damaged_runs]]],
    "follow(from: :name, to: :name).\n" => ["", [[:whole_differs, :name_unknown]]]
  }.freeze

  def summary(finding)
    return finding.inspect unless finding.is_a?(Strata::Violation)

    [finding.label, *KEYS.fetch(finding.label).map { finding.bindings[_1] }]
  end

  def assert_findings(expected, database)
    found = database.check.findings.map { summary(_1) }.uniq
    assert_equal expected.sort_by(&:to_s), found.sort_by(&:to_s)
  end

  def edited(edits)
    edits.reduce(File.read(RULES)) do |text, (from, to)|
      raise "#{from.inspect} is not once in slot.dl" unless text.scan(from).size == 1

      text.sub(from) { to }
    end
  end

  def test_slot_has_no_findings = assert_findings([], PROGRAM.database)

  # The specification with each [from, to] edit, and the cases.
  def cases(edits = [])
    Strata.program(text: edited(edits)).database(files: CASES)
  end

  def test_cases = assert_findings([], cases)

  # A pair that no whole report holds would be an order that no case shows.
  def test_every_pair_is_used
    model = cases.check!
    whole = model.rows(:report, whole: 1).map(&:id)
    used = whole.flat_map { |id| model.rows(:said, report: id).sort_by(&:at).map(&:kind).each_cons(2).to_a }
    assert_equal model.rows(:follow).map { [_1.from, _1.to] }.sort, used.uniq.sort
  end

  # The names that a refusal or a fault may state are those of other
  # specifications, and each fits its field.
  def test_rule_and_fault_names_fit
    longest = PROGRAM.database.check!.rows(:form, name: :name).first.most
    names = Dir[File.join(DIR, "..", "{image,budget,isa}", "*.dl")].flat_map do |file|
      File.read(file).scan(/^(?:\w+_rule|fault)\((?:name|rule): :(\w+)/).flatten
    end
    assert_operator names.size, :>, 60
    assert_empty names.select { _1.size > longest }
  end

  def test_every_state_is_reached
    states = cases.check!.rows(:decided).map(&:state).uniq
    assert_equal %i[foreign none present], states.sort
  end

  SAMPLES.each do |name, (edits, findings)|
    define_method("test_refused_#{name}") do
      assert_findings findings, Strata.program(text: edited(edits)).database
    end
  end

  def test_case_faults
    CASE_FAULTS.each do |from, (to, findings)|
      assert_findings findings, cases([[from, to]])
    end
  end

  # Every rule of the specification has a sample or a case's fault.
  def test_every_rule_is_broken
    broken = SAMPLES.values.flat_map(&:last) + CASE_FAULTS.values.flat_map(&:last)
    declared = File.read(RULES).scan(/^forbid (\w+)/).flatten.uniq.map(&:to_sym)
    assert_equal declared.sort, broken.map(&:first).uniq.sort
    assert_equal declared.sort, KEYS.keys.sort
  end

  # The figures that both sides hold: the header's bytes and the RP2040's slot.
  def test_figures
    model = PROGRAM.database.check!
    offsets = model.rows(:field).to_h { [_1.name, [_1.offset, _1.size]] }
    assert_equal({ magic: [0, 4], format: [4, 4], length: [8, 4], digest: [12, 32] }, offsets)
    constants = model.rows(:constant).to_h { [_1.name, _1.value] }
    assert_equal [0x10000200, 0x10100000, 0x10101000, 0x40000],
                 constants.values_at(:rp2040_identity_address, :rp2040_header_address, :rp2040_image_address, :rp2040_capacity)
  end
end
