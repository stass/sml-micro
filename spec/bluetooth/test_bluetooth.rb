# frozen_string_literal: true

# Tests of spec/bluetooth: identifiers, the board's check of the radio's
# bindings, both packets, the table and what a phone is answered.
#
#   ruby -I tools/strata/lib spec/bluetooth/test_bluetooth.rb
#
# Every case asserts its complete list of findings. A sample is a case, or
# the specification, with a few edits, and lists every finding that they
# make.

require "minitest/autorun"
require "digest"
require "strata"

class TestBluetooth < Minitest::Test
  DIR = __dir__
  RULES = File.read(File.join(DIR, "bluetooth.dl"))
  CASES = Dir[File.join(DIR, "cases", "*.dl")].to_h { [File.basename(_1, ".dl").to_sym, File.read(_1)] }.freeze
  PROGRAM = Strata.program(text: RULES)

  # The bindings that name what a finding is about, per constraint.
  KEYS = {
    not_bytes: %i[b], reading_differs: %i[t], separator_in_name: %i[s c],
    derived_not_by_name: %i[i], kept_nothing: %i[k], not_loaded: %i[b], case_disordered: %i[b],
    default_name_long: [], case_advertises: [], packet_differs: %i[p m], refused: %i[r b], row_not_kept: %i[r],
    table_differs: %i[i], answer_differs: %i[r], answer_not_one: %i[r]
  }.freeze

  BASE = "00001000800000805f9b34fb"
  LAMP = "321630de24e15ba1918fd611654781c7"
  BRIGHTNESS = "c329853705375a12836bd7fdfc04564a"
  READING = "d72681eb1c235315a7be7a7596be08c5"
  BATTERY = "0000180f#{BASE}".freeze

  def self.characteristic_under(digits) = [:lamp, [["identifier: \"#{BRIGHTNESS}\"", "identifier: \"0000#{digits}#{BASE}\""]]]
  def self.service_under(digits) = [:lamp, [["service: \"#{LAMP}\"", "service: \"0000#{digits}#{BASE}\""]]]

  # Bindings that the board's check refuses: the case, its edits, and what
  # refuses them, of which no other rule is one.
  REFUSED = {
    characteristic_as_declaration: [*characteristic_under("2803"), [[:identifier_kept, 0]]],
    characteristic_as_subscription: [*characteristic_under("2902"), [[:identifier_kept, 0]]],
    characteristic_as_unassigned_descriptor: [*characteristic_under("29ff"), [[:identifier_kept, 0]]],
    characteristic_as_board_name: [*characteristic_under("2a00"), [[:identifier_kept, 0]]],
    characteristic_as_table_digest: [*characteristic_under("2b2a"), [[:identifier_kept, 0]]],
    service_as_primary_service: [*service_under("2800"), [[:identifier_kept, 0]]],
    service_of_the_board: [*service_under("1800"), [[:identifier_kept, 0]]],
    service_of_the_table: [*service_under("1801"), [[:identifier_kept, 0]]],
    data_under_own_service: [:porch, [["key: \"#{READING}\"", "key: \"00001800#{BASE}\""]], [[:identifier_kept, 0]]],
    phone_may_nothing: [:button, [["allows(binding: 0, right: :write).\n", ""]], [[:phone_may_nothing, 0]]],
    first_too_long: [:battery, [['first: "64"', 'first: "6464"']], [[:first_too_long, 0]]],
    description_not_text: [:battery, [['description: "6c6576656c"', 'description: "c36576656c"'],
                           [/\z/, "not_utf8(bytes: \"c36576656c\").\n"]],
                           [[:description_not_text, 0]]],
    name_not_text: [:lamp, [['name: "4d79206c616d70"', 'name: "4d79206c616dc3"'],
                    [/\z/, "not_utf8(bytes: \"4d79206c616dc3\").\n"]],
                    [[:name_not_text, 1]]],
    name_with_zero: [:lamp, [['name: "4d79206c616d70"', 'name: "4d79006c616d70"']], [[:name_with_zero, 1]]],
    key_of_no_form: [:porch, [["key: \"#{READING}\"", 'key: "005900"']], [[:data_misstated, 0]]],
    data_without_key: [:porch, [["key: \"#{READING}\"", 'key: ""']], [[:data_misstated, 0]]],
    key_without_data: [:porch, [["bytes: 2)", "bytes: 0)"], ["setting: 0).", "setting: 1)."]], [[:data_misstated, 0]]],
    data_without_holder: [:porch, [["setting: 0).", "setting: 1)."]], [[:data_without_holder, 0]]],
    holder_without_data: [:lamp, [["index: 1, app: :lamp, policy: 0, setting: 1", "index: 1, app: :lamp, policy: 0, setting: 0"]],
                          [[:holder_without_data, 1]]],
    list_cut: [:maker, [["listed: \"#{LAMP}\"", "listed: \"#{LAMP}#{LAMP[0, 16]}\""]], [[:list_cut, 1]]],
    listed_twice: [:both_widths, [["listed: \"59225a5f741b5585ad204b3ec0ac2f06", "listed: \"#{BATTERY}"]],
                   [[:listed_twice, 4]]],
    listed_unstated: [:porch, [['listed: ""', "listed: \"#{BATTERY}\""]], [[:listed_unstated, 0]]],
    request_into_a_service: [:two_apps, [["index: 4, app: :dimmer, policy: 1", "index: 4, app: :dimmer, policy: 0"]],
                             [[:service_of_two_apps, 4]]],
    policy_into_a_requested_service: [:two_apps, [["index: 2, app: :lamp, policy: 1", "index: 2, app: :lamp, policy: 0"]],
                                      [[:service_of_two_apps, 4]]],
    one_byte_too_long: [:maker, [["bytes: 6)", "bytes: 7)"]], [[:packet_too_long, 1]]]
  }.freeze

  # Each other constraint's samples: the case, or nil, the edits of it or of
  # the specification, and every finding.
  SAMPLES = {
    not_bytes: [:battery, [['first: "64"', 'first: "6G"']], [[:not_bytes, "6G"]]],
    odd_digits: [:battery, [['first: "64"', 'first: "6"']], [[:not_bytes, "6"]]],
    read_as_another: [:identifiers, [["text: \"180F\", identifier: \"0000180f", "text: \"180F\", identifier: \"0000180e"]],
                      [[:reading_differs, "180F"]]],
    read_all_the_same: [:identifiers, [['text: "180G", identifier: ""', 'text: "180A", identifier: ""']],
                        [[:reading_differs, "180A"]]],
    separator_in_service: [:identifiers, [['service: "reading"', 'service: "read/ing"']],
                           [[:separator_in_name, "read/ing", ""]]],
    separator_in_characteristic: [:identifiers, [['characteristic: "color"', 'characteristic: "co/lor"']],
                                  [[:separator_in_name, "lamp", "co/lor"]]],
    derived_not_by_name: [:identifiers, [["identifier: \"d72681eb1c2353", "identifier: \"d72681eb1c2313"]],
                          [[:derived_not_by_name, "d72681eb1c231315a7be7a7596be08c5"]]],
    kept_range_reversed: [nil, [["last: 0x2AA6", "last: 0x2AA5"]], [[:kept_nothing, :address_resolution]]],
    kept_from_no_place: [nil, [["last: 0x2AA6, service: 0, characteristic: 1", "last: 0x2AA6, service: 0, characteristic: 0"]],
                         [[:kept_nothing, :address_resolution]]],
    row_not_kept: [nil, [["position: 4, identifier: 0x2901", "position: 4, identifier: 0x2A01"]],
                   [[:row_not_kept, :description]]],
    service_not_whole: [*service_under("180f").then { |(name, edits)| [name, edits.map { |(from, to)| [from, to.sub(/fb"$/, '"')] }] },
                        [[:not_loaded, 0]]],
    characteristic_not_whole: [:lamp, [["identifier: \"#{BRIGHTNESS}\"", 'identifier: "2803"']], [[:not_loaded, 0]]],
    value_of_nothing: [:lamp, [["bytes: 1,", "bytes: 0,"]], [[:not_loaded, 0]]],
    value_too_long: [:lamp, [["bytes: 1,", "bytes: 21,"]], [[:not_loaded, 0]]],
    first_past_any_value: [:battery, [['first: "64"', "first: \"#{"64" * 21}\""]], [[:not_loaded, 0],
                           [:refused, :first_too_long, 0]]],
    description_too_long: [:battery, [['description: "6c6576656c"', "description: \"#{"6c" * 33}\""]], [[:not_loaded, 0]]],
    held_twice: [:both_widths, [["identifier: \"00002a6d#{BASE}\"", "identifier: \"00002a19#{BASE}\""],
                                ["service: \"0000181a#{BASE}\"", "service: \"#{BATTERY}\""]], [[:not_loaded, 1]]],
    characteristic_as_setting: [:button, [["setting: 0).", "setting: 1)."]], [[:not_loaded, 0]]],
    characteristics_past_places: [:both_widths, [[":characteristic_places, value: 16", ":characteristic_places, value: 3"]],
                                  [[:not_loaded, 3]]],
    name_too_long: [:lamp, [['name: "4d79206c616d70"', "name: \"#{"6c" * 30}\""]], [[:not_loaded, 1],
                    [:refused, :packet_too_long, 1]]],
    list_too_long: [:lamp, [['listed: ""', "listed: \"#{LAMP * 14}\""]],
                    [[:not_loaded, 1], [:refused, :packet_too_long, 1], [:refused, :listed_twice, 1]]],
    key_too_long: [:porch, [["key: \"#{READING}\"", "key: \"#{READING}00\""]], [[:not_loaded, 0],
                   [:refused, :data_misstated, 0]]],
    data_of_less_than_nothing: [:porch, [["bytes: 2)", "bytes: -1)"]], [[:not_loaded, 0]]],
    data_too_long: [:porch, [["key: \"#{READING}\", bytes: 2)", 'key: "0059", bytes: 25)']],
                    [[:not_loaded, 0]]],
    advertisements_past_places: [:lamp, [[/\z/, "binding(index: 2, app: :lamp, policy: 0, setting: 1).\n" \
                                                "advertisement(binding: 2, name: \"\", listed: \"\", key: \"\", bytes: 0).\n"]],
                                 [[:not_loaded, 2]]],
    binding_of_no_kind: [:lamp, [[/\z/, "binding(index: 2, app: :lamp, policy: 0, setting: 0).\n"]],
                         [[:case_disordered, 2]]],
    binding_of_two_kinds: [:battery, [[/\z/, "advertisement(binding: 0, name: \"\", listed: \"\", key: \"0059\", bytes: 1).\n"]],
                           [[:case_disordered, 0]]],
    bindings_out_of_order: [:two_apps, [["app(name: :lamp, load: 1)", "app(name: :lamp, load: 3)"]],
                            [3, 4, 5].map { [:case_disordered, _1] }],
    default_name_long: [nil, [["value: \"SMLMicro-\"", "value: \"SMLMicro-and-a-good-deal--\""]], [[:default_name_long]]],
    advertised_too_long: [:porch, [[/\z/, "advertised(bytes: \"c40909\").\n"]], [[:case_advertises]]],
    advertised_by_nobody: [:button, [[/\z/, "advertised(bytes: \"c4\").\n"]], [[:case_advertises]]],
    advertised_without_data: [:lamp, [[/\z/, "advertised(bytes: \"\").\n"]], [[:case_advertises]]],
    packet_differs: [:button, [[/\z/, "expected_packet(packet: :advertisement, moment: :empty, bytes: \"020104\").\n"]],
                     [[:packet_differs, :advertisement, :empty]]],
    row_differs: [:button, [[/\z/, "expected_row(at: 0, row: :value, binding: 0).\n"]],
                  [0, 1, 2, 3].map { [:table_differs, _1] }],
    answer_differs: [:requests, [["expected_answer(request: :read_empty, answer: :served)",
                                  "expected_answer(request: :read_empty, answer: :ignored)"]],
                     [[:answer_differs, :read_empty]]],
    read_unanswered: [:requests, [["offset: o, held: n), o <= n.", "offset: o, held: n), o < n."]],
                      %i[read_at_end read_empty].flat_map { [[:answer_differs, _1], [:answer_not_one, _1]] }],
    write_answered_twice: [:requests, [["bytes: n, most: m), n <= m.", "bytes: n, most: m), n <= m + 1."]],
                           [[:answer_not_one, :write_one_more]]]
  }.freeze

  # Faults of the calculations: the edits of the specification, and the
  # expectations of the cases that they change.
  FAULTS = {
    list_always_complete: [[["width: w), not in_list(identifier: s).", "width: w), in_list(identifier: s), not in_list(identifier: s)."]],
                           { both_widths: %i[empty full now].map { [:packet_differs, :advertisement, _1] },
                             list_of_another_app: [%i[packet_differs advertisement empty]] }],
    empty_data_field_at_start: [[["data_at(moment: :now, bytes: b)",
                                  "data_at(moment: :empty, bytes: \"\") if advertisement(key: k), k != \"\".\ndata_at(moment: :now, bytes: b)"]],
                                %i[both_widths porch].to_h { [_1, [[:packet_differs, :advertisement, :empty]]] }],
    broadcaster_that_is_found: [[["sort(name: :broadcaster, flags: 0x04)", "sort(name: :broadcaster, flags: 0x06)"]],
                                { porch: %i[empty full now].map { [:packet_differs, :advertisement, _1] } }],
    address_in_lower_case: [[["upper(hex(a, 4))", "hex(a, 4)"]],
                            %i[battery sensor].to_h { [_1, [[:packet_differs, :scan_answer, :empty]]] }],
    company_as_written: [[["cat(substr(k, 3, 2), substr(k, 1, 2), b)", "cat(k, b)"]],
                         { maker: %i[full now].map { [:packet_differs, :advertisement, _1] } }],
    order_of_bindings: [[["load: l, place: q), q < p.", "load: l, place: q), q < p, p < q."],
                         ["load: l, place: p), c < b.", "load: l), c < b, p >= 0."]],
                        { two_apps: (0..7).map { [:table_differs, _1] } }],
    length_before_offset: [[["allowed: 1, offset: o), o != 0.", "allowed: 1, offset: o, bytes: n, most: m), o != 0, n <= m."],
                            ["offset: 0, bytes: n, most: m), n > m.", "bytes: n, most: m), n > m."]],
                           { requests: [%i[answer_differs write_long_from_offset]] }]
  }.freeze

  def edited(text, rules, edits)
    edits.reduce([text, rules]) do |(facts, spec), (from, to)|
      next [facts + to, spec] if from == /\z/

      places = facts.scan(from).size + spec.scan(from).size
      raise "#{from.inspect} stands #{places} times" unless places == 1

      [facts.sub(from) { to }, spec.sub(from) { to }]
    end
  end

  # The case without what it expects and has advertised, which its edits
  # would break too.
  def bare(name)
    return "" unless name
    return CASES.fetch(name) if %i[identifiers requests].include?(name)

    CASES.fetch(name).gsub(/^(expected_\w+|advertised|address_end)\(.*\n/, "")
  end

  def database(facts, rules = RULES)
    program = rules.equal?(RULES) ? PROGRAM : Strata.program(text: rules)
    program.database(text: facts)
  end

  def summary(finding)
    return finding.inspect unless finding.is_a?(Strata::Violation)

    [finding.label, *KEYS.fetch(finding.label).map { finding.bindings.fetch(_1) }]
  end

  def findings(database) = database.check.findings.map { summary(_1) }.uniq.sort_by(&:to_s)

  # A sample's findings and the texts of the constraints that made them, kept
  # for the test that asks for all of them.
  FOUND = {}

  def sample(name, edits)
    FOUND[[name, edits]] ||= begin
      facts, rules = edited(bare(name), RULES, edits)
      found = database(facts, rules).check.findings
      [found.map { summary(_1) }.uniq.sort_by(&:to_s),
       found.grep(Strata::Violation).map { statement(rules, _1.location.line) }]
    end
  end

  def statement(rules, line) = rules.lines.drop(line - 1).join[/\Aforbid.*?\.$/m].gsub(/\s+/, " ")

  def test_specification_has_no_findings = assert_empty(findings(PROGRAM.database))

  CASES.each_key do |name|
    define_method("test_case_#{name}") { assert_empty findings(database(CASES.fetch(name))) }
  end

  REFUSED.each do |name, (from, edits, expected)|
    define_method("test_refused_#{name}") do
      assert_equal(expected.map { [:refused, *_1] }, sample(from, edits).first)
    end
  end

  SAMPLES.each do |name, (from, edits, expected)|
    define_method("test_sample_#{name}") { assert_equal expected.sort_by(&:to_s), sample(from, edits).first }
  end

  # Every rule of the check has bindings that it alone refuses, and each of
  # its clauses is what refuses some of them.
  def test_every_clause_of_the_check_is_needed
    clauses = RULES.scan(/^breaks\(rule: .*?\.$/m)
    assert_equal PROGRAM.database.check!.rows(:check_rule).map(&:name).sort, clauses.map { _1[/rule: :(\w+)/, 1].to_sym }.uniq.sort
    clauses.each do |clause|
      rule = clause[/rule: :(\w+)/, 1].to_sym
      without = Strata.program(text: RULES.sub(clause) { "" })
      admitted = REFUSED.values.select { |(_, _, expected)| expected.first.first == rule }.any? do |(from, edits, _)|
        without.database(text: edited(bare(from), "", edits).first).check.findings.empty?
      end
      assert admitted, "nothing needs #{clause}"
    end
  end

  def test_every_constraint_fires
    fired = (REFUSED.values + SAMPLES.values).flat_map { |(from, edits, _)| sample(from, edits).last }
    declared = RULES.scan(/^forbid.*?\.$/m).map { _1.gsub(/\s+/, " ") }
    assert_empty declared - fired
    assert_equal KEYS.keys.sort, declared.map { _1[/forbid (\w+)/, 1].to_sym }.uniq.sort
  end

  def test_faults_of_the_calculations
    FAULTS.each do |name, (edits, expected)|
      rules = edited("", RULES, edits).last
      found = CASES.to_h { |from, facts| [from, findings(database(facts, rules))] }.reject { _2.empty? }
      assert_equal expected.transform_values { |list| list.sort_by(&:to_s) }, found, name.to_s
    end
  end

  # Of several faults the answer is the first rule's first binding.
  def test_verdict
    facts, = edited(bare(:both_widths), "", [["listed: \"59225a5f741b5585ad204b3ec0ac2f06", "listed: \"#{BATTERY}"],
                                             ["allows(binding: 1, right: :read).\n", ""],
                                             ["allows(binding: 0, right: :read).\n", ""]])
    model = PROGRAM.database(text: facts)
    assert_equal %i[listed_twice phone_may_nothing],
                 findings(model).map { _1[1] }.uniq.sort
    unrefused = Strata.program(text: RULES.sub(/^forbid refused .*$/, "")).database(text: facts).check!
    assert_equal [[:phone_may_nothing, 0]], unrefused.rows(:verdict).map { [_1.rule, _1.binding] }
  end

  # An identifier by the names, as anybody computes it: the first 16 bytes of
  # the SHA-1 of the namespace and the text, with the version and the variant.
  def by_name(namespace, text)
    bytes = Digest::SHA1.digest([namespace.delete("-")].pack("H*") + text.b).bytes.first(16)
    bytes[6] = bytes[6] & 0x0f | 0x50
    bytes[8] = bytes[8] & 0x3f | 0x80
    bytes.pack("C*").unpack1("H*")
  end

  # This test's own computation is held to the value that RFC 9562 prints,
  # and then to what the case has from another implementation.
  def test_derived_identifiers
    assert_equal "2ed6657de927568b95e12665a8aea6a2", by_name("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "www.example.com")
    model = database(CASES.fetch(:identifiers)).check!
    namespace = model.rows(:text_constant, name: :namespace).first.value
    texts = model.rows(:hashed_text).to_h { [[_1.service, _1.characteristic], _1.text] }
    model.rows(:derived).each { assert_equal _1.identifier, by_name(namespace, texts.fetch([_1.service, _1.characteristic])) }
    assert_equal "lamp/brightness", texts.fetch(%w[lamp brightness])
  end

  # A case states no identifier but one that the names give, one that
  # Bluetooth assigned, or the one of 32 bits.
  def test_cases_state_derived_or_short_identifiers
    derived = database(CASES.fetch(:identifiers)).check!.rows(:derived).map(&:identifier) << "1234180f#{BASE}"
    CASES.each do |name, facts|
      next if name == :identifiers

      long = database(facts).check!.rows(:sent, width: :long).map(&:identifier)
      assert_empty long - derived, name.to_s
    end
  end

  # What may stand under each place, against the tables of the Core
  # Specification and the ends of the two blocks, written out here: every
  # identifier kept, and what lies beside them admitted.
  GRAMMAR = %w[2800 2801 2802 2803 28ff 2900 2901 2902 2903 2904 2905 2917 29ff].freeze
  BOARD_CHARACTERISTICS = %w[2a00 2a01 2a04 2aa6 2ac9 2b88 2bf5 2a05 2b29 2b2a 2b3a].freeze
  NEIGHBORS = %w[27ff 2a02 2a03 2a06 2aa5 2aa7 2ac8 2aca 2b28 2b2b 2b39 2b3b 2b87 2b89 2bf4 2bf6 17ff 1802].freeze

  def test_kept_identifiers
    kept = { characteristic: GRAMMAR + BOARD_CHARACTERISTICS, service: GRAMMAR + %w[1800 1801] }
    of_none = NEIGHBORS.map { "0000#{_1}#{BASE}" } + ["00012803#{BASE}", "ffff2803#{BASE}", "00002803#{BASE.sub("8000", "8001")}"]
    every = kept.values.flatten.uniq.map { "0000#{_1}#{BASE}" } + of_none
    model = database(every.map { "identifier(digits: \"#{_1}\").\n" }.join).check!
    kept.each do |place, digits|
      assert_equal digits.map { "0000#{_1}#{BASE}" }.sort, model.rows(:kept_from, place:).map(&:identifier).sort
    end
  end

  # The bytes that a case or a sample calls no UTF-8 are those that Ruby does.
  def test_text_is_utf8
    samples = (REFUSED.values + SAMPLES.values).map { |(from, edits, _)| edited(bare(from), RULES, edits).first }
    (CASES.values + samples).each do |facts|
      texts = facts.scan(/^\s*description: "((?:\h\h)*)"|^advertisement\(.*?name: "((?:\h\h)*)"/).flatten.compact
      wrong = texts.reject { [_1].pack("H*").force_encoding("UTF-8").valid_encoding? }
      assert_equal wrong.uniq, facts.scan(/^not_utf8\(bytes: "(\h*)"\)/).flatten
    end
  end

  # What an image holds of a string of bytes, and the figures that follow
  # from a packet's bytes.
  def test_figures
    constants = PROGRAM.database.check!.rows(:constant).to_h { [_1.name, _1.value] }
    assert_equal [29, 28, 24, 13], constants.values_at(:name_bytes, :shared_bytes, :data_bytes, :listed_most)
    most = File.read(File.join(DIR, "..", "image", "image.dl"))[/greatest_string_bytes, value: (\d+)/, 1].to_i
    strings = constants.values_at(:value_bytes, :description_bytes, :name_bytes, :list_bytes, :identifier_bytes)
    assert_operator strings.max, :<=, most
  end

  def test_check_rules_are_numbered_without_a_gap
    numbers = PROGRAM.database.check!.rows(:check_rule).map(&:number)
    assert_equal (1..numbers.size).to_a, numbers.sort
  end

  # No answer goes unused by a case.
  def test_every_answer_is_given
    model = database(CASES.fetch(:requests)).check!
    assert_equal model.rows(:answer).map(&:name).sort, model.rows(:answered).map(&:answer).uniq.sort
  end
end
