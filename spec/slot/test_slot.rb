# frozen_string_literal: true

# Tests of spec/slot: the app slot of a board's flash and the lines of the
# ready-made firmware's report.
#
#   ruby -I tools/strata/lib spec/slot/test_slot.rb
#
# TestLoader has the loader over a serial port, loader.dl.
#
# Every case asserts its complete list of findings. A forbidden sample is
# the specification with a few edits, refused by the rule it breaks and any
# other rule the same edit breaks, each listed.

require "minitest/autorun"
require "strata"
require "zlib"

class TestSlot < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "slot.dl")
  CASES = %w[units reports].map { File.join(DIR, "cases", "#{_1}.dl") }.freeze
  PROGRAM = Strata.program(files: [RULES])

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    header_gap: %i[n], slot_unaligned: %i[c], capacity_unaligned: %i[c], capacity_empty: %i[c],
    slot_past_flash: %i[c], slot_over_kept: %i[c n], unit_not_blocks: %i[c], header_past_unit: %i[c], identity_over_start: %i[c], identity_past_unit: %i[c],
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
    capacity_unaligned: [[["slot_offset: 1048576, capacity: 262144)", "slot_offset: 1048576, capacity: 262143)"]], [[:capacity_unaligned, :rp2040]]],
    capacity_empty: [[["slot_offset: 1048576, capacity: 262144)", "slot_offset: 1048576, capacity: 0)"]], [[:capacity_empty, :rp2040]]],
    slot_past_flash: [[["flash_bytes: 2097152", "flash_bytes: 1310720"]], [[:slot_past_flash, :rp2040]]],
    header_past_unit: [[["name: :digest, size: 32", "name: :digest, size: 5000"], ["size: 1..32", "size: 1..5000"]],
                       %i[nrf54l15 rp2040].map { [:header_past_unit, _1] }],
    unit_not_blocks: [[["write_bytes: 16,", "write_bytes: 24,"]], [[:unit_not_blocks, :nrf54l15]]],
    slot_over_storage: [[["name: :storage, offset: 1523712", "name: :storage, offset: 1048576"]],
                        [[:slot_over_kept, :nrf54l15, :storage]]],
    slot_over_firmware: [[["name: :firmware, offset: 0, bytes: 794624", "name: :firmware, offset: 0, bytes: 794625"]],
                         [[:slot_over_kept, :nrf54l15, :firmware]]],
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
                       [[:line_after_close, :more], *%i[advertises close connected more outstanding silent started].map { [:repeat_unbounded, _1] }]],
    repeat_unbounded: [[["repeated(kind: :name, bound: :report_names).\n", ""]], [[:repeat_unbounded, :name]]],
    repeat_without_bound: [[["bound: :report_names)", "bound: :names)"]], [[:repeat_without_bound, :name]]],
    state_unsaid: [[["state_line(state: :none, kind: :none).\n", ""]],
                   [[:state_unsaid, :none], [:second_line_no_state, :none]]],
    state_line_out_of_place: [[["state_line(state: :none, kind: :none)", "state_line(state: :none, kind: :more)"]],
                              [[:state_line_out_of_place, :more], [:second_line_no_state, :none]]],
    second_line_no_state: [[["follow(from: :more, to: :close).", "follow(from: :more, to: :close).\nfollow(from: :identity, to: :close)."]],
                           %i[close silent started].map { [:second_line_no_state, _1] }]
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
    "follow(from: :name, to: :name).\n" => ["", [[:whole_differs, :name_unknown]]],
    "follow(from: :silent, to: :close)." =>
      ["follow(from: :silent, to: :close).\nfollow(from: :silent, to: :advertises).", [[:whole_differs, :silent_and_advertises]]]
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

  # Each whole report of a case that says nothing of a radio, with the line
  # that opens the radio's before its closing one.
  def radio_variants(model)
    radio = model.rows(:of_radio).map(&:kind)
    model.rows(:report, whole: 1).map(&:id).product(model.rows(:opens_radio).map(&:kind)).flat_map do |id, opening|
      kinds = model.rows(:said, report: id).sort_by(&:at).map(&:kind)
      next [] if kinds.intersect?(radio)

      name = "#{id}_#{opening}"
      ["report(id: :#{name}, whole: 1).",
       *[*kinds[..-2], opening, kinds.last].map.with_index(1) { |kind, at| "said(report: :#{name}, at: #{at}, kind: :#{kind})." }]
    end.join("\n")
  end

  # A pair that no whole report holds would be an order that no case shows.
  def test_every_pair_is_used
    model = cases.then { _1.with(text: radio_variants(_1.check!)) }.check!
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

  # The figures that both sides hold: the header's bytes and each chip's slot.
  def test_figures
    model = PROGRAM.database.check!
    offsets = model.rows(:field).to_h { [_1.name, [_1.offset, _1.size]] }
    assert_equal({ magic: [0, 4], format: [4, 4], length: [8, 4], digest: [12, 32] }, offsets)
    constants = model.rows(:constant).to_h { [_1.name, _1.value] }
    assert_equal [0xC2000, 0xC3000, 0x40000, 4096, 16],
                 constants.values_at(:nrf54l15_header_address, :nrf54l15_image_address, :nrf54l15_capacity,
                                     :nrf54l15_erase_bytes, :nrf54l15_write_bytes)
    assert_equal [0x10000200, 0x10100000, 0x10101000, 0x40000],
                 constants.values_at(:rp2040_identity_address, :rp2040_header_address, :rp2040_image_address, :rp2040_capacity)
  end
end

class TestLoader < Minitest::Test
  DIR = __dir__
  SLOT = File.read(File.join(DIR, "slot.dl"))
  LOADER = File.read(File.join(DIR, "loader.dl"))
  CASES = [File.join(DIR, "cases", "arrivals.dl")].freeze

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    serial_chip_unknown: %i[c], word_long: %i[w], shape_unknown: %i[l n], loader_field_gap: %i[l p],
    loader_text_not_last: %i[l], line_unchecked: %i[l], line_unnumbered: %i[l], loader_tag_not_letters: %i[t],
    tag_taken: %i[t], frame_bound_short: %i[l], answer_bound_short: %i[l], header_not_blocks: %i[c],
    data_not_blocks: %i[c], data_not_groups: [], deadline_short: %i[c],
    line_undecided: %i[s l], line_decided_twice: %i[s l], admits_an_answer: %i[l], request_not_admitted: %i[s],
    unasked_takes_frame: %i[l], data_without_begin: %i[s], end_before_last_byte: %i[s],
    verdict_differs: %i[a v], verdict_not_one: %i[a], report_line_longer: [], opens_as_another: %i[k],
    opens_without_board: %i[l], failure_keeps_transfer: %i[s], leads_nowhere: %i[s l], request_undecided: %i[m o],
    own_request_enters: [], start_not_one: %i[r k],
    mark_after_other_reset: %i[r k], load_mode_unasked: %i[r], watchdog_starts_normal: []
  }.freeze

  FOUND = %i[done load no_mark].freeze

  # As in TestSlot: each rule's sample, and everything its edits break.
  SAMPLES = {
    serial_chip_unknown: [[["serial_chip(chip: :nrf54l15, baud: 1000000).", "serial_chip(chip: :nrf54l15, baud: 1000000).\nserial_chip(chip: :nrf52840, baud: 1000000)."]],
                          [[:serial_chip_unknown, :nrf52840]]],
    word_long: [[["brought_by(name: :watchdog).", "brought_by(name: :watchdog_of_the_chip)."]],
                [[:word_long, "watchdog_of_the_chip"]]],
    shape_unknown: [[["name: :rule, shape: :refusal", "name: :rule, shape: :reason"]], [[:shape_unknown, :refuses, :rule]]],
    loader_field_gap: [[["line: :begin, position: 4", "line: :begin, position: 5"]], [[:loader_field_gap, :begin, 5]]],
    loader_text_not_last: [[["line: :begin, position: 3, name: :length, shape: :word",
                              "line: :begin, position: 3, name: :length, shape: :text"]], [[:loader_text_not_last, :begin]]],
    line_unchecked: [[["name: :check, shape: :word) if loader_line(name: l).",
                       "name: :check, shape: :word) if loader_line(name: l), l != :data."]], [[:line_unchecked, :data]]],
    line_unnumbered: [[["name: :number, shape: :word) if loader_line(name: l).",
                        "name: :number, shape: :word) if loader_line(name: l), l != :result."]], [[:line_unnumbered, :result]]],
    loader_tag_not_letters: [[['tag: "expects"', 'tag: "expects_"']], [[:loader_tag_not_letters, "expects_"]]],
    loader_tag_empty: [[['tag: "expects"', 'tag: ""']], [[:loader_tag_not_letters, ""]]],
    tag_taken: [[['tag: "publish"', 'tag: "end"']], [[:tag_taken, "end"]]],
    frame_bound_short: [[["name: :data_bytes, value: 384", "name: :data_bytes, value: 480"]], [[:frame_bound_short, :data]]],
    answer_bound_short: [[["name: :answer_line_bytes, value: 160", "name: :answer_line_bytes, value: 149"]],
                         [[:answer_bound_short, :opening]]],
    header_not_blocks: [[["w = (b + u - 1) / u * u", "w = b + u - u"]], [[:header_not_blocks, :nrf54l15]]],
    data_not_blocks: [[["name: :data_bytes, value: 384", "name: :data_bytes, value: 381"]], [[:data_not_blocks, :nrf54l15]]],
    data_not_groups: [[["name: :data_bytes, value: 384", "name: :data_bytes, value: 368"]], [[:data_not_groups]]],
    deadline_short: [[["name: :load_deadline_ms, value: 120000", "name: :load_deadline_ms, value: 7900"]],
                     [[:deadline_short, :nrf54l15]]],
    line_undecided: [[["refused_in(state: :asked, line: :data, rule: :no_begin).\n", ""]], [[:line_undecided, :asked, :data]]],
    line_decided_twice: [[["refused_in(state: :asked, line: :data", "refused_in(state: :asked, line: :clear, rule: :no_begin).\nrefused_in(state: :asked, line: :data"]],
                         [[:line_decided_twice, :asked, :clear]]],
    admits_an_answer: [[["admits(state: :receiving, line: :data).", "admits(state: :receiving, line: :data).\nadmits(state: :receiving, line: :expects)."]],
                       [[:admits_an_answer, :expects], [:leads_nowhere, :receiving, :expects]]],
    request_not_admitted: [[["admits(state: s, line: :request) if loader_state(name: s).",
                             "admits(state: s, line: :request) if loader_state(name: s, numbered: 1)."]],
                           [[:request_not_admitted, :unasked]]],
    unasked_takes_frame: [[["admits(state: s, line: :clear) if loader_state(name: s, numbered: 1).",
                            "admits(state: s, line: :clear) if loader_state(name: s)."]], [[:unasked_takes_frame, :clear]]],
    data_without_begin: [[["refused_in(state: :asked, line: :data, rule: :no_begin).", "admits(state: :asked, line: :data)."]],
                         [[:data_without_begin, :asked]]],
    end_before_last_byte: [[["refused_in(state: :receiving, line: :end, rule: :incomplete).", "admits(state: :receiving, line: :end)."]],
                           [[:end_before_last_byte, :receiving]]],
    report_line_longer: [[["name: :answer_line_bytes, value: 160", "name: :answer_line_bytes, value: 120"]],
                         [[:report_line_longer], *%i[opening result].map { [:answer_bound_short, _1] }]],
    opens_as_another: [[["opens_report(line: :result, as: :identity)", "opens_report(line: :result, as: :none)"]],
                       [[:opens_as_another, :none]]],
    opens_without_board: [[["opens_report(line: :result, as", "opens_report(line: :expects, as"]],
                          [[:opens_without_board, :expects]]],
    failure_keeps_transfer: [[["after_failure(state: :asked)", "after_failure(state: :complete)"]],
                             [[:failure_keeps_transfer, :complete]]],
    leads_nowhere: [[["leads(state: s, line: :end, to: :reset) if admits(state: s, line: :end).\n", ""]],
                    [[:leads_nowhere, :complete, :end]]],
    request_undecided: [[["request_outcome(mode: :normal, own: 1, outcome: :drop).", ""]], [[:request_undecided, :normal, 1]]],
    own_request_enters: [[["request_outcome(mode: :normal, own: 1, outcome: :drop).", "request_outcome(mode: :normal, own: 1, outcome: :enter)."]],
                         [[:own_request_enters]]],
    start_not_one: [[["not mark_taken(reason: r, mark: k), r != :watchdog.", "not mark_taken(reason: r, mark: k), r != :watchdog, r != :hand."]],
                    FOUND.map { [:start_not_one, :hand, _1] }],
    mark_after_other_reset: [[["mark_taken(reason: :software, mark: k) if", "mark_taken(reason: :power, mark: k) if mark_kind(name: k).\nmark_taken(reason: :software, mark: k) if"]],
                             %i[done load].map { [:mark_after_other_reset, :power, _1] }],
    load_mode_unasked: [[["r = :watchdog.\nstart(", "r != :software, r != :power, r != :hand.\nstart("],
                         ["not mark_taken(reason: r, mark: k), r != :watchdog.", "not mark_taken(reason: r, mark: k), r != :watchdog, r != :other."]],
                        [[:load_mode_unasked, :other]]],
    watchdog_starts_normal: [[["mode: :load, numbered: 0) if", "mode: :normal, numbered: 0) if"]], [[:watchdog_starts_normal]]]
  }.freeze

  # Faults of the judgment of a frame, and the cases that then differ.
  CASE_FAULTS = {
    "b > k." => ["b > k + 1.", [[:verdict_differs, :begin_too_long, :too_long]]],
    "h + b > n." => ["h + b > n + 1.", [[:verdict_differs, :data_one_past, :past_length]]],
    "o != h." => ["o > h.", [[:verdict_differs, :data_repeated, :offset]]],
    "h + b < n, chip" => ["h + b != n, chip", %i[data_one_past data_past_length].map { [:verdict_not_one, _1] }],
    "n != m." => ["n > m + 1.", [[:verdict_differs, :data_of_another, :dropped]]]
  }.freeze

  def program(edits = [])
    slot = edits.reduce(LOADER) do |text, (from, to)|
      raise "#{from.inspect} is not once in loader.dl" unless text.scan(from).size == 1

      text.sub(from) { to }
    end
    Strata.program(text: SLOT + slot)
  end

  def findings(database)
    database.check.findings.map do |finding|
      next finding.inspect unless finding.is_a?(Strata::Violation)

      [finding.label, *KEYS.fetch(finding.label).map { finding.bindings[_1] }]
    end.uniq.sort_by(&:to_s)
  end

  def model = program.database(files: CASES).check!

  def test_loader_has_no_findings = assert_empty(findings(program.database(files: CASES)))

  SAMPLES.each do |name, (edits, expected)|
    define_method("test_refused_#{name}") do
      assert_equal expected.sort_by(&:to_s), findings(program(edits).database)
    end
  end

  def test_case_faults
    CASE_FAULTS.each do |from, (to, expected)|
      assert_equal expected.sort_by(&:to_s), findings(program([[from, to]]).database(files: CASES))
    end
  end

  def test_every_rule_is_broken
    broken = (SAMPLES.values + CASE_FAULTS.values).flat_map(&:last)
    declared = LOADER.scan(/^forbid (\w+)/).flatten.uniq.map(&:to_sym)
    assert_equal declared.sort, broken.map(&:first).uniq.sort
    assert_equal declared.sort, KEYS.keys.sort
  end

  def test_every_verdict_and_state_has_a_case
    assert_equal model.rows(:verdict).map(&:name).sort - [:memory], model.rows(:judged).map(&:verdict).uniq.sort
    assert_equal %i[asked complete receiving unasked], model.rows(:arrives_in).map(&:state).uniq.sort
  end

  def test_starts
    starts = model.rows(:start).to_h { [[_1.reason, _1.mark], [_1.mode, _1.numbered]] }
    others = %i[power hand other].product(FOUND).to_h { [_1, [:normal, 0]] }
    watchdog = FOUND.to_h { [[:watchdog, _1], [:load, 0]] }
    assert_equal({ %i[software load] => [:load, 1], %i[software done] => [:normal, 1], %i[software no_mark] => [:normal, 0],
                   **others, **watchdog }, starts)
  end

  # The longest line of each kind, spelled out from its fields.
  def test_longest_lines
    texts = { word: "ffffffff", digest: "f" * 64, name: "v" * 48, text: "b" * 48, bytes: ["\xff" * 384].pack("m0"),
              brought_by: "w" * 16, refusal: "r" * 16 }
    model.rows(:loader_line).each do |line|
      fields = model.rows(:loader_field, line: line.name).sort_by(&:position)
      rest = [line.tag, *fields.drop(1).map { texts.fetch(_1.shape) }]
      text = [rest.first, format("%08x", Zlib.crc32(rest.join(" "))), *rest.drop(1)].join(" ")
      assert_equal model.rows(:loader_longest, line: line.name).first.bytes, "#{text}\n".bytesize, line.name
    end
  end

  def test_figures
    rates = model.rows(:constant).select { _1.name.end_with?("_console_baud") }
    assert_equal [[:nrf54l15_console_baud, 1_000_000]], rates.map { [_1.name, _1.value] }
    longest = model.rows(:loader_longest).to_h { [_1.line, _1.bytes] }
    assert_equal({ request: 23, begin: 98, data: 545, end: 26, clear: 24, opening: 149, expects: 35, refuses: 43,
                   result: 132 }, longest)
    assert_equal [[:nrf54l15, 48]], model.rows(:header_write).map { [_1.chip, _1.bytes] }
    assert_equal [[396_140, 3_961]], model.rows(:load_wire).map { [_1.characters, _1.ms] }
  end
end
