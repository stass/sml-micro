# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/trace/test_trace.rb
require "minitest/autorun"
require "strata"

class TestTrace < Minitest::Test
  DIR = __dir__
  RULES = File.join(DIR, "trace.dl")
  # The facts spec/budget and spec/image share with this specification.
  USES = [File.join(DIR, "..", "budget", "policy.dl"), File.join(DIR, "..", "image", "entry.dl")].freeze
  PROGRAM = Strata.program(files: [*USES, RULES])

  def case_file(name) = File.join(DIR, "cases", "#{name}.dl")

  # Cases state traces and their records, which trace.dl does not, so they
  # are loaded as facts sources. A patch edits the rules' text.
  def db(*names, patch: nil)
    program = patch ? Strata.program(files: USES, text: patch.call(File.read(RULES))) : PROGRAM
    program.database(files: names.map { case_file(_1) })
  end

  # The text of cases/<from>.dl with its trace renamed to `id`, each
  # [old, new] edit applied once (an edit that finds nothing fails), the
  # value lines of the indexes in `drop_values` removed (a record whose kind
  # an edit changed), and, with `drop_from`, every line about a record at
  # that index or later removed.
  def derived(id, *edits, from: "base", drop_from: nil, drop_values: [], extra: "")
    text = File.read(case_file(from)).gsub(/\b(trace|id): :#{from}\b/, "\\1: :#{id}")
    edits.each do |old, new|
      raise "no #{old.inspect} in #{from}.dl" unless text.include?(old)

      text = text.sub(old, new)
    end
    text = text.lines.reject do |l|
      l =~ /^value\(trace: \S+ index: (\d+),/ && drop_values.include?(Regexp.last_match(1).to_i)
    end.join
    if drop_from
      text = text.lines.reject { |l| l =~ /index: (\d+),/ && Regexp.last_match(1).to_i >= drop_from }.join
    end
    PROGRAM.database(text: text + extra, name: "#{from}+#{id}")
  end

  def summary(finding)
    case finding
    when Strata::Violation then [:violation, finding.label, finding.bindings]
    when Strata::Duplicate then [:duplicate, finding.relation, finding.key]
    when Strata::Missing then [:missing, finding.relation, finding.key]
    when Strata::Misfit then [:misfit, finding.row.to_h, finding.column]
    when Strata::Dangling then [:dangling, finding.row.to_h, *finding.columns]
    else finding
    end
  end

  def findings(*names, **opts) = db(*names, **opts).check.findings.map { summary(_1) }

  # Complete list, compared without regard to the order of the findings.
  def assert_findings(expected, *names, **opts)
    assert_equal expected.sort_by(&:to_s), findings(*names, **opts).sort_by(&:to_s)
  end

  # A reading: no finding, then the outcome and the refusal, if any.
  def assert_reading(database, outcome, refusal = nil)
    assert_equal [], database.check.findings.map { summary(_1) }
    model = database.check!
    assert_equal [outcome], model.rows(:reading).map(&:outcome)
    assert_equal [refusal].compact, model.rows(:refusal).map { [_1.sequence, _1.rule] }
  end

  def assert_refused(refusal, id, *edits, **opts)
    assert_reading derived(id, *edits, **opts), :refused, refusal
  end

  def findings_of(database) = database.check.findings.map { summary(_1) }

  # The line of one decoded payload field, as the cases write it.
  def value_line(id, index, field, value) = "value(trace: :#{id}, index: #{index}, field: :#{field}, value: #{value}).\n"

  # A record of a derived case, appended after the last.
  def rec_line(id, index, kind, length, fuel: 0)
    "rec(trace: :#{id}, index: #{index}, kind: :#{kind}, zero: 0, length: #{length}, sequence: #{index}, fuel: #{fuel}).\n"
  end

  # ---- part 1: the format -------------------------------------------------

  def test_format_is_clean
    assert_equal [], findings
  end

  def layout_fields(model, layout)
    offsets = model.rows(:offset, layout: layout).to_h { [_1.index, _1.offset] }
    model.rows(:field, layout: layout).sort_by(&:index).map { [offsets[_1.index], _1.type, _1.name] }
  end

  def test_header
    m = db.check!
    assert_equal [[0, :u8, :kind], [1, :u8, :zero], [2, :u16, :length], [4, :u32, :sequence],
                  [8, :u64, :fuel]], layout_fields(m, :header)
    assert_equal [16], m.rows(:fixed_bytes, layout: :header).map(&:bytes)
  end

  def test_kinds
    m = db.check!
    names = %i[init load entry policy_item storage start stop_app result run observe admit record stop
               return period round verdict dispatch pass turn_end tranche left_out overflow]
    assert_equal names, m.rows(:kind).sort_by(&:code).map(&:name)
    assert_equal (1..23).to_a, m.rows(:kind).map(&:code).sort
    assert_equal %i[admit entry init load observe policy_item record run start stop stop_app storage],
                 m.rows(:kind, role: :input).map(&:name).sort
    assert_equal [:overflow], m.rows(:kind, role: :end).map(&:name)
    assert_equal %i[init load run start stop_app], m.rows(:host_call).map(&:kind).sort
  end

  def test_payload_lengths
    m = db.check!
    expected = { admit: 8, dispatch: 12, entry: 104, init: 96, left_out: 16, load: 12, observe: 8,
                 overflow: 0, pass: 4, period: 8, policy_item: 16, record: 4, result: 16, return: 20,
                 round: 4, run: 12, start: 0, stop: 4, stop_app: 4, storage: 12, tranche: 20,
                 turn_end: 8, verdict: 8, header: 16 }
    assert_equal expected, m.rows(:fixed_bytes).to_h { [_1.layout, _1.bytes] }
    assert_equal [[:record, 65_531]], m.rows(:max_carry).map { [_1.layout, _1.bytes] }
  end

  def test_offsets
    m = db.check!
    assert_equal [[0, :u32, :reason], [4, :u32, :spent], [8, :u32, :needed], [12, :u64, :wake]],
                 layout_fields(m, :return)
    init = layout_fields(m, :init)
    assert_equal [[16, :u64, :period], [24, :u32, :fast_bytes]], init[4, 2]
    assert_equal [[60, :sha256, :manifest_digest], [92, :u32, :build_id]], init.last(2)
    assert_equal [[0, :u32, :code], [4, :u32, :entry], [8, :u32, :rule], [12, :u32, :place]],
                 layout_fields(m, :result)
    assert_equal [[:sha256, 32]], m.rows(:octets).map { [_1.type, _1.bytes] }
    assert_equal [[0, :u32, :queue], [4, :bytes, :event]], layout_fields(m, :record)
  end

  def test_enums
    m = db.check!
    codes = ->(l, f) { m.rows(:enum_value, layout: l, field: f).sort_by(&:code).map(&:name) }
    assert_equal %i[retired asleep no_ready_process], codes.call(:verdict, :verdict)
    assert_equal %i[credit yield no_worker], codes.call(:turn_end, :cause)
    assert_equal %i[expiry halt mark_removal ordinary], codes.call(:tranche, :kind)
  end

  # Each format constraint, broken alone.
  def patched(old, new) = ->(t) { t.include?(old) ? t.sub(old, new) : raise("no #{old.inspect}") }

  def test_field_index_gap
    assert_findings [[:violation, :field_index_gap, { l: :return, i: 2, j: 1 }]],
                    patch: patched(%(  field(index: 1, name: :spent, type: :u32, meaning: "The fuel spent.").\n), "")
  end

  def test_field_type_unknown
    assert_findings [[:violation, :field_type_unknown, { l: :observe, f: :clock, y: :u24 }]],
                    patch: patched(%(name: :clock, type: :u64), %(name: :clock, type: :u24))
  end

  def test_bytes_field_not_last
    assert_findings [[:violation, :bytes_field_not_last, { l: :record, i: 1, j: 2 }]],
                    patch: patched('type: :bytes, meaning: "The bytes of one admitted record.").',
                                   "type: :bytes, meaning: \"x\").\n  field(index: 2, name: :pad, type: :u32, meaning: \"x\").")
  end

  def test_bytes_field_unsized
    assert_findings [[:violation, :bytes_field_unsized, { l: :record, f: :event }]],
                    patch: patched("carry(layout: :record, field: :event, sized_by: :event_bytes).", "")
  end

  def test_carry_not_sized_by_init
    assert_findings [[:violation, :carry_not_sized_by_init, { l: :record, g: :nothing }]],
                    patch: patched("sized_by: :event_bytes).", "sized_by: :nothing).")
  end

  def test_header_size_mismatch
    assert_findings [[:violation, :header_size_mismatch, { n: 16, h: 17 }]],
                    patch: patched("constant(name: :header_bytes, value: 16).", "constant(name: :header_bytes, value: 17).")
  end

  # A one-byte length field (the zero byte widened to keep the header at
  # 16) and a kind of 32 u64 fields: 256 bytes do not fit 255.
  def test_payload_too_long
    huge = (0...32).map { %(  field(index: #{_1}, name: :f#{_1}, type: :u64, meaning: "x").) }
    patch = lambda do |t|
      t = patched("name: :zero, type: :u8", "name: :zero, type: :u16").call(t)
      t = patched("name: :length, type: :u16", "name: :length, type: :u8").call(t)
      t + "kind(name: :huge, code: 24, role: :output).\nlayout(name: :huge) {\n#{huge.join("\n")}\n}\n"
    end
    assert_findings [[:violation, :payload_too_long, { l: :huge, n: 256, m: 255 }]], patch: patch
  end

  def test_kind_code_gap
    assert_findings [[:violation, :kind_code_gap, { c: 24, d: 23 }]],
                    patch: patched("kind(name: :overflow, code: 23", "kind(name: :overflow, code: 24")
  end

  def test_type_scalar_and_octets
    assert_findings [[:violation, :type_scalar_and_octets, { y: :u16 }]],
                    patch: ->(t) { t + "octets(type: :u16, bytes: 2).\n" }
  end

  def test_enum_code_gap
    assert_findings [[:violation, :enum_code_gap, { l: :tranche, f: :kind, c: 4, d: 3 }]],
                    patch: patched("name: :ordinary, code: 3", "name: :ordinary, code: 4")
  end

  def test_engine_event_too_long
    database = derived(:big_event, ["event_bytes: 16).", "event_bytes: 65532)."])
    assert_equal [[:violation, :engine_event_too_long, { t: :big_event, e: 65_532, m: 65_531 }]],
                 database.check.findings.map { summary(_1) }
  end

  # Without the rule for a trace that ends inside a call, such a trace has
  # no reading.
  def test_no_reading
    patch = patched("rule: :unfinished_call) if\n", "rule: :unfinished_call) if\n  mode(name: :never),\n")
    database = Strata.program(files: USES, text: patch.call(File.read(RULES)))
                     .database(text: File.read(case_file("base")).lines
                                         .reject { |l| l =~ /index: (\d+),/ && Regexp.last_match(1).to_i >= 17 }.join)
    assert_equal [[:violation, :no_reading, { t: :base }]], database.check.findings.map { summary(_1) }
  end

  # ---- a load's records ----------------------------------------------------

  # The fields of an entry: the stated ones, then a ceiling for each of
  # spec/budget's figures and a count for each of its lists, in their codes'
  # order; the codes of the enumerated fields come from spec/budget and
  # spec/image.
  def test_load_layouts
    m = db.check!
    entry = layout_fields(m, :entry).map(&:last)
    figures = m.rows(:ceiling_figure).sort_by(&:code).map(&:id)
    lists = m.rows(:policy_list_name).sort_by(&:code).map(&:id)
    assert_equal %i[number required image_bytes digest ceilings] + figures + lists, entry
    assert_equal %i[grants bindings], lists
    assert_equal [[0, :u64, :count], [8, :u32, :selection]], layout_fields(m, :load)
    codes = ->(l, f) { m.rows(:enum_value, layout: l, field: f).sort_by(&:code).map(&:name) }
    assert_equal %i[image range_wraps range_overlaps_arena digest_differs], codes.(:storage, :held)
    assert_equal lists, codes.(:policy_item, :list)
    assert_equal %i[app endpoint], codes.(:policy_item, :target_kind)
    assert_equal [figures.size], m.rows(:constant, name: :ceiling_figures).map(&:value)
  end

  # Each record of a load fits the header's length field, while the
  # selection read whole would not: the smallest selection whose largest
  # entries one record could not hold has eight entries.
  def test_largest_selection_needs_records
    m = db.check!
    bytes = ->(l) { m.rows(:fixed_bytes, layout: l).first.bytes }
    most = m.rows(:policy_list_name).sum(&:most)
    max_payload = m.rows(:max_payload).first.bytes
    largest_entry = bytes.(:entry) + most * bytes.(:policy_item)
    assert_operator [bytes.(:load), bytes.(:entry), bytes.(:policy_item), bytes.(:storage)].max, :<=, max_payload
    assert_equal 8, (max_payload + 1 - bytes.(:load) + largest_entry - 1) / largest_entry
  end

  def test_load_is_complete
    assert_reading db("load"), :complete
  end

  # The largest entry: both lists at their bound, every element read.
  def test_load_lists_at_bound
    most = db.check!.rows(:policy_list_name, id: :grants).first.most
    items = (0...(2 * most)).map do |n|
      i = 4 + n
      rec_line(:at_bound, i, :policy_item, 16) + value_line(:at_bound, i, :list, n < most ? 0 : 1) +
        value_line(:at_bound, i, :target_kind, 0)
    end
    tail = [[:storage, 12, { held: 0 }], [:result, 16, { code: 0 }]].each_with_index.map do |(kind, length, values), n|
      i = 4 + 2 * most + n
      rec_line(:at_bound, i, kind, length) + values.map { |f, v| value_line(:at_bound, i, f, v) }.join
    end
    database = derived(:at_bound, ["field: :count, value: 2", "field: :count, value: 1"],
                       ["index: 3, field: :grants, value: 1", "index: 3, field: :grants, value: #{most}"],
                       ["index: 3, field: :bindings, value: 1", "index: 3, field: :bindings, value: #{most}"],
                       ["name: :records, value: 64", "name: :records, value: 1024"],
                       ["name: :bytes, value: 4096", "name: :bytes, value: 65536"],
                       from: "load", drop_from: 4, extra: (items + tail).join)
    assert_reading database, :complete
  end

  # A list one past its bound: the entry stands alone and the result is next.
  def test_load_list_past_bound
    assert_reading db("load_past_bound"), :complete
    assert_refused [4, :out_of_place], :past_bound_items,
                   ["index: 3, field: :grants, value: 1", "index: 3, field: :grants, value: 256"], from: "load"
  end

  # A count above init's app slots, and a null selection with entries: the
  # load record alone, then the result.
  def test_load_record_alone
    [[:over_slots, ["field: :count, value: 2", "field: :count, value: 3"]],
     [:null_selection, ["field: :selection, value: 0", "field: :selection, value: 1"]]].each do |id, edit|
      result = rec_line(id, 3, :result, 16) + value_line(id, 3, :code, 3)
      assert_reading derived(id, edit, from: "load", drop_from: 3, extra: result), :complete
      assert_refused [3, :out_of_place], :"#{id}_entries", edit, from: "load"
    end
  end

  # A load after start is refused for its state, before it reads anything.
  def test_load_refused_for_state
    assert_reading db("load_late"), :complete
    entry = %i[required ceilings grants bindings].map { value_line(:late_entry, 5, _1, 0) }.join
    assert_refused [5, :out_of_place], :late_entry,
                   ["index: 5, kind: :result, zero: 0, length: 16", "index: 5, kind: :entry, zero: 0, length: 104"],
                   from: "load_late", drop_values: [5], extra: entry
  end

  # left_out only among what a load stored: not inside another call.
  def test_left_out_outside_load
    result = rec_line(:late_left_out, 13, :result, 16) + value_line(:late_left_out, 13, :code, 0)
    assert_refused [12, :out_of_place], :late_left_out,
                   ["index: 12, kind: :result, zero: 0, length: 16", "index: 12, kind: :left_out, zero: 0, length: 16"],
                   from: "load", drop_values: [12], extra: result
  end

  # A trace that stops inside what the load reads, and one cut inside a record.
  def test_load_cut_short
    assert_refused [5, :unfinished_call], :cut_load, from: "load", drop_from: 5
    assert_refused [4, :truncated], :cut_item, from: "load", drop_from: 4, extra: "trailing(trace: :cut_item, bytes: 10).\n"
  end

  def test_load_out_of_order
    assert_refused [4, :out_of_place], :grant_late, ["index: 4, field: :list, value: 0", "index: 4, field: :list, value: 1"], from: "load"
    assert_refused [6, :out_of_place], :early_result,
                   ["index: 6, kind: :entry, zero: 0, length: 104", "index: 6, kind: :result, zero: 0, length: 16"],
                   from: "load", drop_values: [6], extra: value_line(:early_result, 6, :code, 3)
    assert_refused [9, :out_of_place], :extra_storage,
                   ["index: 9, kind: :left_out, zero: 0, length: 16", "index: 9, kind: :storage, zero: 0, length: 12"],
                   from: "load", extra: value_line(:extra_storage, 9, :held, 0)
  end

  # An input code with no name, ranked after the length that holds it.
  def test_input_code_unnamed
    [[2, "index: 2, field: :selection, value: 0", "index: 2, field: :selection, value: 2"],
     [3, "index: 3, field: :required, value: 1", "index: 3, field: :required, value: 2"],
     [3, "index: 3, field: :ceilings, value: 3", "index: 3, field: :ceilings, value: 2048"],
     [4, "index: 4, field: :list, value: 0", "index: 4, field: :list, value: 2"],
     [5, "index: 5, field: :target_kind, value: 1", "index: 5, field: :target_kind, value: 2"],
     [7, "index: 7, field: :held, value: 0", "index: 7, field: :held, value: 4"]].each_with_index do |(i, old, new), n|
      assert_refused [i, :input_code_unnamed], :"unnamed_#{n}", [old, new], from: "load"
    end
    assert_refused [3, :wrong_length], :unnamed_short,
                   ["index: 3, field: :required, value: 1", "index: 3, field: :required, value: 2"],
                   ["index: 3, kind: :entry, zero: 0, length: 104", "index: 3, kind: :entry, zero: 0, length: 100"],
                   ["value(trace: :unnamed_short, index: 3, field: :bindings, value: 1).\n", ""], from: "load"
  end

  # A trace's load after one that succeeded is its record alone; after one
  # that failed it is read. A schedule's load after another is read, or is
  # its record alone when the engine refused it for its state.
  def test_load_after_load
    assert_reading db("load_again"), :complete
    failed = ["index: 5, field: :code, value: 0", "index: 5, field: :code, value: 3"]
    assert_refused [7, :out_of_place], :again_after_failure, failed, from: "load_again"
    read = rec_line(:again_read, 7, :entry, 104) +
           %i[required ceilings grants bindings].map { value_line(:again_read, 7, _1, 0) }.join +
           rec_line(:again_read, 8, :result, 16) + value_line(:again_read, 8, :code, 0)
    assert_reading derived(:again_read, failed, from: "load_again", drop_from: 7, extra: read), :complete
    assert_reading db("schedule_loads"), :complete
    assert_reading db("schedule_refused"), :complete
  end

  # ---- part 2: readings ---------------------------------------------------

  def test_base_is_complete
    assert_reading db("base"), :complete
  end

  def test_partial
    assert_reading db("partial"), :partial
  end

  # overflow is valid after a record; as the first it is not init.
  def test_overflow_first_is_refused
    assert_refused [0, :missing_init], :only_overflow,
                   ["index: 0, kind: :init, zero: 0, length: 96", "index: 0, kind: :overflow, zero: 0, length: 0"],
                   drop_from: 1, drop_values: [0]
  end

  def test_overflow_after_init_is_partial
    assert_reading derived(:init_overflow,
                           ["index: 1, kind: :result, zero: 0, length: 16", "index: 1, kind: :overflow, zero: 0, length: 0"],
                           drop_from: 2, drop_values: [1]), :partial
  end

  def test_schedule_is_complete
    assert_reading db("schedule"), :complete
  end

  def test_unknown_kind
    assert_refused [12, :unknown_kind], :unknown, ["kind: :dispatch", "kind: :bogus"]
  end

  def test_zero_byte
    assert_refused [5, :zero_byte], :zero_byte, ["index: 5, kind: :observe, zero: 0", "index: 5, kind: :observe, zero: 1"]
  end

  # One record that breaks two rules is refused by the first in the order.
  def test_check_order
    assert_refused [5, :zero_byte], :two_faults,
                   ["index: 5, kind: :observe, zero: 0, length: 8", "index: 5, kind: :observe, zero: 1, length: 9"]
  end

  def test_wrong_length
    assert_refused [8, :wrong_length], :length, ["index: 8, kind: :record, zero: 0, length: 20", "index: 8, kind: :record, zero: 0, length: 19"]
  end

  def test_sequence_gap
    assert_refused [9, :sequence_gap], :sequence, ["sequence: 9,", "sequence: 10,"]
  end

  def test_after_overflow
    assert_refused [15, :after_overflow], :after,
                   ["index: 14, kind: :turn_end, zero: 0, length: 8", "index: 14, kind: :overflow, zero: 0, length: 0"]
  end

  def test_empty_trace
    assert_refused [0, :missing_init], :empty, drop_from: 0
  end

  def test_first_record_not_init
    assert_refused [0, :missing_init], :no_init,
                   ["index: 0, kind: :init, zero: 0, length: 96", "index: 0, kind: :tranche, zero: 0, length: 20"], drop_values: [0]
  end

  def test_queue_outside_configuration
    assert_refused [10, :out_of_configuration], :queue,
                   ["index: 10, field: :queue, value: 1", "index: 10, field: :queue, value: 2"]
  end

  def test_admit_of_nothing
    assert_refused [7, :out_of_configuration], :count_zero, ["field: :count, value: 2", "field: :count, value: 0"]
  end

  def test_admit_beyond_ring
    assert_refused [7, :out_of_configuration], :count_five, ["field: :count, value: 2", "field: :count, value: 5"]
  end

  def test_unsupported_version
    assert_refused [0, :unsupported_version], :version, ["field: :format_version, value: 1", "field: :format_version, value: 2"]
  end

  def test_unsupported_cost_profile
    assert_refused [0, :unsupported_cost_profile], :profile, ["field: :cost_profile, value: 1", "field: :cost_profile, value: 2"]
  end

  def test_unsupported_event_bytes
    assert_refused [0, :unsupported_event_bytes], :event, ["field: :event_bytes, value: 16", "field: :event_bytes, value: 24"]
  end

  def test_limit_memory
    assert_refused [0, :limit_memory], :memory, ["requires(trace: :memory, bytes: 4096)", "requires(trace: :memory, bytes: 70000)"]
  end

  def test_limit_records
    assert_refused [10, :limit_records], :records, ["name: :records, value: 64", "name: :records, value: 10"]
  end

  def test_limit_bytes
    assert_refused [6, :limit_bytes], :bytes, ["name: :bytes, value: 4096", "name: :bytes, value: 250"]
  end

  def test_limit_fuel
    assert_refused [4, :limit_fuel], :fuel, ["name: :fuel, value: 1000", "name: :fuel, value: 99"]
  end

  def test_result_outside_call
    assert_refused [18, :out_of_place], :stray_result,
                   ["index: 18, kind: :stop_app, zero: 0, length: 4", "index: 18, kind: :result, zero: 0, length: 16"],
                   extra: value_line(:stray_result, 18, :code, 0)
  end

  def test_decision_outside_call
    assert_refused [18, :out_of_place], :stray_round,
                   ["index: 18, kind: :stop_app, zero: 0, length: 4", "index: 18, kind: :round, zero: 0, length: 4"],
                   extra: value_line(:stray_round, 18, :first, 0)
  end

  def test_second_init
    assert_refused [18, :out_of_place], :init_twice,
                   ["index: 18, kind: :stop_app, zero: 0, length: 4", "index: 18, kind: :init, zero: 0, length: 96"],
                   extra: { format_version: 1, cost_profile: 1, event_bytes: 16, apps: 2, queues: 2, queue_records: 4 }
                     .map { |f, v| value_line(:init_twice, 18, f, v) }.join
  end

  def test_input_inside_call
    assert_refused [1, :out_of_place], :observe_in_init,
                   ["index: 1, kind: :result, zero: 0, length: 16", "index: 1, kind: :observe, zero: 0, length: 8"],
                   drop_values: [1]
  end

  def test_admit_out_of_queue_order
    assert_refused [10, :out_of_place], :order, ["index: 10, field: :queue, value: 1", "index: 10, field: :queue, value: 0"]
  end

  def test_record_outside_admit
    assert_refused [12, :out_of_place], :loose_record,
                   ["index: 12, kind: :dispatch, zero: 0, length: 12", "index: 12, kind: :record, zero: 0, length: 20"],
                   extra: value_line(:loose_record, 12, :queue, 0)
  end

  def test_period_outside_observation
    assert_refused [13, :out_of_place], :late_period,
                   ["index: 13, kind: :tranche, zero: 0, length: 20", "index: 13, kind: :period, zero: 0, length: 8"]
  end

  def test_output_in_schedule
    assert_refused [8, :out_of_place], :schedule_output,
                   ["index: 8, kind: :stop, zero: 0, length: 4", "index: 8, kind: :result, zero: 0, length: 16"],
                   from: "schedule", extra: value_line(:schedule_output, 8, :code, 0)
  end

  def test_admit_interrupted
    assert_refused [9, :admit_short], :interrupted,
                   ["index: 9, kind: :record, zero: 0, length: 20", "index: 9, kind: :observe, zero: 0, length: 8"], drop_values: [9]
  end

  def test_ends_inside_admit
    assert_refused [9, :admit_short], :short_end, drop_from: 9
  end

  def test_schedule_ends_inside_admit
    assert_refused [5, :admit_short], :schedule_short, from: "schedule", drop_from: 5
  end

  def test_truncated
    assert_refused [20, :truncated], :truncated, extra: "trailing(trace: :truncated, bytes: 5).\n"
  end

  def test_run_without_return
    assert_refused [17, :unfinished_call], :no_return, drop_from: 17
  end

  def test_call_without_result
    assert_refused [19, :unfinished_call], :no_result, drop_from: 19
  end
  # A load past the limit on loads is counted by its header's kind, before
  # its payload is read.
  def test_limit_loads
    assert_refused [2, :limit_loads], :loads, ["name: :loads, value: 4", "name: :loads, value: 0"],
                   ["index: 2, kind: :load, zero: 0, length: 12", "index: 2, kind: :load, zero: 0, length: 40"],
                   from: "load"
  end

  # Another version is refused as such, though its init has another length.
  def test_other_version_before_length
    assert_refused [0, :unsupported_version], :version_length,
                   ["field: :format_version, value: 1", "field: :format_version, value: 2"],
                   ["index: 0, kind: :init, zero: 0, length: 96", "index: 0, kind: :init, zero: 0, length: 104"]
  end

  # Bytes after the last whole record count against the limit.
  def test_trailing_bytes_over_limit
    assert_refused [20, :limit_bytes], :trailing_limit, ["name: :bytes, value: 4096", "name: :bytes, value: 646"],
                   extra: "trailing(trace: :trailing_limit, bytes: 100).\n"
  end

  def test_value_not_a_field
    database = derived(:misspelt, extra: value_line(:misspelt, 0, :queus, 2))
    assert_equal [[:violation, :value_not_a_field, { t: :misspelt, i: 0, f: :queus, k: :init }]],
                 database.check.findings.map { summary(_1) }
  end

  def test_rec_index_gap
    database = derived(:gap, ["index: 19, kind: :result", "index: 20, kind: :result"],
                       ["index: 19, field: :code", "index: 20, field: :code"])
    assert_equal [[:violation, :rec_index_gap, { t: :gap, i: 20, j: 19 }]],
                 database.check.findings.map { summary(_1) }
  end

  def test_limit_missing
    database = derived(:no_fuel_limit, ["limit(trace: :no_fuel_limit, name: :fuel, value: 1000).", ""])
    assert_equal [[:violation, :limit_missing, { t: :no_fuel_limit, n: :fuel }]],
                 database.check.findings.map { summary(_1) }
  end

  def test_layout_without_kind
    assert_findings [[:violation, :layout_without_kind, { l: :orphan }]],
                    patch: ->(t) { t + "layout(name: :orphan).\n" }
  end

  def test_header_has_bytes
    patch = ->(t) { t + %(field(layout: :header, index: 5, name: :rest, type: :bytes, meaning: "x").\ncarry(layout: :header, field: :rest, sized_by: :event_bytes).\n) }
    assert_findings [[:violation, :header_has_bytes, {}]], patch: patch
  end

  def test_carry_not_bytes_field
    assert_findings [[:violation, :carry_not_bytes_field, { l: :stop, f: :spent }]],
                    patch: ->(t) { t + "carry(layout: :stop, field: :spent, sized_by: :event_bytes).\n" }
  end

  # ---- every fact a rule reads is stated ----------------------------------
  # A decoded fact the reader's rules read is present whenever its record is
  # long enough to hold it; a missing one is a defect of the case, never a
  # rule that silently does not fire.

  def test_requires_missing
    database = derived(:no_requires, ["requires(trace: :no_requires, bytes: 4096).\n", ""],
                       ["name: :memory, value: 65536", "name: :memory, value: 0"])
    assert_equal [[:violation, :requires_missing, { t: :no_requires, l: 96, n: 96 }]], findings_of(database)
  end

  def test_run_fuel_missing
    database = derived(:no_fuel, ["name: :fuel, value: 1000", "name: :fuel, value: 0"], drop_values: [4])
    assert_equal [[:violation, :value_missing, { t: :no_fuel, i: 4, k: :run, f: :fuel }]], findings_of(database)
  end

  def test_event_bytes_missing
    database = derived(:no_event, [value_line(:no_event, 0, :event_bytes, 16), ""],
                       ["index: 8, kind: :record, zero: 0, length: 20", "index: 8, kind: :record, zero: 0, length: 4"])
    assert_equal [[:violation, :value_missing, { t: :no_event, i: 0, k: :init, f: :event_bytes }]],
                 findings_of(database)
  end

  def test_format_version_missing
    database = derived(:no_version, [value_line(:no_version, 0, :format_version, 1), ""])
    assert_equal [[:violation, :value_missing, { t: :no_version, i: 0, k: :init, f: :format_version }]],
                 findings_of(database)
  end

  # A field the record's length does not hold has no value: a reader that
  # read one would read past the record.
  def test_value_beyond_length
    database = derived(:short_version,
                       ["index: 0, kind: :init, zero: 0, length: 96", "index: 0, kind: :init, zero: 0, length: 0"],
                       drop_values: [0], extra: value_line(:short_version, 0, :format_version, 2))
    assert_equal [[:violation, :value_beyond_length, { t: :short_version, i: 0, f: :format_version, k: :init }]],
                 findings_of(database)
  end

  # An init too short to hold the version is refused for its length.
  def test_init_too_short_for_version
    assert_refused [0, :wrong_length], :short_init,
                   ["index: 0, kind: :init, zero: 0, length: 96", "index: 0, kind: :init, zero: 0, length: 3"],
                   drop_values: [0]
  end

  def test_read_field_unknown
    assert_findings [[:violation, :read_field_unknown, { l: :run, f: :fule }]],
                    patch: ->(t) { t + "read_field(layout: :run, field: :fule).\n" }
  end

  # ---- the run's obligations ----------------------------------------------

  # Every run observes when it is entered (11), so a schedule cannot end
  # before the observation is answered, and a run cannot return without it.
  def test_schedule_ends_before_entry_observation
    assert_refused [7, :unfinished_call], :no_entry_end, from: "schedule", drop_from: 7
  end

  def test_run_returns_without_observation
    assert_refused [5, :out_of_place], :no_entry, drop_from: 5, extra: rec_line(:no_entry, 5, :return, 20)
  end

  # A poll that finds the flag set returns, so nothing of the run follows a
  # stop but its return.
  def test_second_stop
    assert_refused [9, :out_of_place], :stop_twice, from: "schedule", extra: rec_line(:stop_twice, 9, :stop, 4, fuel: 120)
  end

  def test_observe_after_stop
    assert_refused [9, :out_of_place], :observe_after_stop, from: "schedule",
                                                           extra: rec_line(:observe_after_stop, 9, :observe, 8, fuel: 120)
  end

  def test_decision_after_stop
    assert_refused [17, :out_of_place], :turn_after_stop,
                   ["index: 17, kind: :return, zero: 0, length: 20", "index: 17, kind: :pass, zero: 0, length: 4"]
  end

  # ---- a failed init ------------------------------------------------------

  def test_calls_after_failed_init
    assert_refused [2, :out_of_place], :init_failed, ["index: 1, field: :code, value: 0", "index: 1, field: :code, value: 4"]
  end

  def test_failed_init_alone_is_complete
    assert_reading derived(:init_failed_only, ["index: 1, field: :code, value: 0", "index: 1, field: :code, value: 4"],
                           drop_from: 2), :complete
  end

  def test_overflow_after_failed_init
    assert_refused [2, :out_of_place], :overflow_after_failure,
                   ["index: 1, field: :code, value: 0", "index: 1, field: :code, value: 4"],
                   ["index: 2, kind: :start, zero: 0, length: 0", "index: 2, kind: :overflow, zero: 0, length: 0"],
                   drop_from: 3
  end

  # ---- the round's position -----------------------------------------------

  def test_round_outside_ring
    assert_refused [13, :out_of_configuration], :round_far,
                   ["index: 13, kind: :tranche, zero: 0, length: 20", "index: 13, kind: :round, zero: 0, length: 4"],
                   extra: value_line(:round_far, 13, :first, 2)
  end

  def test_round_inside_ring
    assert_reading derived(:round_near,
                           ["index: 13, kind: :tranche, zero: 0, length: 20", "index: 13, kind: :round, zero: 0, length: 4"],
                           extra: value_line(:round_near, 13, :first, 1)), :complete
  end

  def test_enum_on_missing_field
    assert_findings [[:violation, :enum_on_missing_field, { l: :pass, f: :why }]],
                    patch: ->(t) { t + "enum_value(layout: :pass, field: :why, name: :x, code: 0).\n" }
  end

  # ---- part 3: the text form ----------------------------------------------

  # The text of cases/text.dl, one line a record, written here by hand.
  TEXT_LINES = [
    "init at=0 format_version=1 cost_profile=1 tick_hz=1000 event_bytes=16 period=1000 fast_bytes=0 " \
    "normal_bytes=4096 dma_bytes=0 apps=2 queues=1 queue_records=2 service_cap=1 options=0 " \
    "arena_classes=2 manifest_digest=0201000000000000000000000000000000000000000000000000000000000000 build_id=0",
    "result at=0 code=0 entry=0 rule=0 place=0",
    "start at=0",
    "result at=0 code=0 entry=0 rule=0 place=0",
    "run at=0 fuel=100 deadline=500",
    "observe at=0 clock=3",
    "admit at=0 queue=0 count=1",
    "record at=0 queue=0 event=00112233445566778899aabbccddeeff",
    "dispatch at=0 owner=0 worker=1 credit=40",
    "turn_end at=40 cause=yield credit=0",
    "verdict at=40 app=1 verdict=7",
    "return at=40 reason=0 spent=40 needed=0 wake=0"
  ].freeze

  def text_fields(model, kind)
    model.rows(:text_field, kind:).sort_by(&:position).map { [_1.position, _1.name] }
  end

  def test_text_fields
    model = db.check!
    assert_equal [[0, :at], [1, :fuel], [2, :deadline]], text_fields(model, :run)
    assert_equal [[0, :at]], text_fields(model, :start)
    assert_equal [[0, :at], [1, :count], [2, :selection]], text_fields(model, :load)
    forms = model.rows(:field_form).to_h { [[_1.layout, _1.field], _1.form] }
    assert_equal %i[decimal enumerated hex decimal],
                 [forms[%i[header fuel]], forms[%i[verdict verdict]], forms[%i[record event]], forms[%i[run fuel]]]
  end

  def test_text_is_complete
    assert_reading db("text"), :complete
  end

  # The model's bytes of each line are those of the text written above.
  def test_text_line_bytes
    model = db("text").check!
    assert_equal TEXT_LINES.map(&:bytesize), model.rows(:line_bytes, trace: :text).sort_by(&:index).map(&:bytes)
  end

  # Without the header's own text name, run's line would write `fuel` twice.
  def test_text_name_collision
    assert_findings [[:duplicate, :text_field, { kind: :run, name: :fuel }]],
                    patch: patched("header_text_name(field: :fuel, name: :at).\n", "")
  end

  def test_text_derived_not_header
    assert_findings [[:violation, :text_derived_not_header, { f: :lenght }]],
                    patch: patched("text_derived(field: :length,", "text_derived(field: :lenght,")
  end

  def test_line_too_long
    assert_refused [0, :line_too_long], :long_line, ["name: :line, value: 512", "name: :line, value: #{TEXT_LINES[0].bytesize - 1}"],
                   from: "text"
  end

  # A line too long is refused before the bytes it would add are counted.
  def test_line_before_bytes
    assert_refused [0, :line_too_long], :long_and_many, ["name: :line, value: 512", "name: :line, value: 10"],
                   ["name: :bytes, value: 4096", "name: :bytes, value: 10"], from: "text"
  end

  def test_text_limit_bytes
    through = TEXT_LINES.take(3).sum { _1.bytesize + 1 }
    assert_refused [2, :limit_bytes], :text_bytes, ["name: :bytes, value: 4096", "name: :bytes, value: #{through - 1}"],
                   from: "text"
  end

  def bad_line(id, index, word, bytes) = "bad_line(trace: :#{id}, index: #{index}, word: :#{word}, bytes: #{bytes}).\n"

  def test_unknown_kind_name
    assert_refused [5, :unknown_kind], :obsrve, ["rec(trace: :obsrve, index: 5, kind: :observe, zero: 0, length: 8, sequence: 5, fuel: 0).\n",
                                                 bad_line(:obsrve, 5, :obsrve, 20)], from: "text", drop_values: [5]
  end

  def test_malformed_line
    assert_refused [5, :malformed_line], :bad_clock, ["rec(trace: :bad_clock, index: 5, kind: :observe, zero: 0, length: 8, sequence: 5, fuel: 0).\n",
                                                      bad_line(:bad_clock, 5, :observe, 21)], from: "text", drop_values: [5]
  end

  # A last line without its newline ends inside a record.
  def test_text_truncated
    assert_refused [11, :truncated], :cut_line, from: "text", drop_from: 11, extra: "trailing(trace: :cut_line, bytes: 20).\n"
  end

  def test_text_truncated_too_long
    assert_refused [11, :line_too_long], :cut_long, from: "text", drop_from: 11, extra: "trailing(trace: :cut_long, bytes: 513).\n"
  end

  def test_text_rec_unknown_kind
    database = derived(:bogus_line, ["index: 2, kind: :start", "index: 2, kind: :bogus"], from: "text")
    assert_equal [[:violation, :text_rec_unknown_kind, { t: :bogus_line, k: :bogus }]], findings_of(database)
  end

  def test_text_header_not_derived
    database = derived(:text_zero, ["index: 2, kind: :start, zero: 0", "index: 2, kind: :start, zero: 1"], from: "text")
    assert_equal [[:violation, :text_header_not_derived, { t: :text_zero, i: 2 }]], findings_of(database)
  end

  def test_text_value_missing
    database = derived(:no_deadline, ["value(trace: :no_deadline, index: 4, field: :deadline, value: 500).\n", ""], from: "text")
    assert_equal [[:violation, :text_value_missing, { t: :no_deadline, i: 4, k: :run, p: 2 }]], findings_of(database)
  end

  def test_line_limit_missing
    database = derived(:no_line, ["limit(trace: :no_line, name: :line, value: 512).\n", ""], from: "text")
    assert_equal [[:violation, :line_limit_missing, { t: :no_line }]], findings_of(database)
  end

  # A bad line counts against the record limit as a record does.
  def test_bad_line_at_record_limit
    assert_refused [5, :limit_records], :bad_at_limit, ["name: :records, value: 64", "name: :records, value: 5"],
                   ["rec(trace: :bad_at_limit, index: 5, kind: :observe, zero: 0, length: 8, sequence: 5, fuel: 0).\n",
                    bad_line(:bad_at_limit, 5, :observe, 21)], from: "text", drop_values: [5]
  end

  def test_text_sequence_not_derived
    database = derived(:text_seq, ["index: 2, kind: :start, zero: 0, length: 0, sequence: 2", "index: 2, kind: :start, zero: 0, length: 0, sequence: 9"],
                       from: "text")
    assert_equal [[:violation, :text_header_not_derived, { t: :text_seq, i: 2 }]], findings_of(database)
  end

  def test_text_length_not_derived
    database = derived(:text_len, ["index: 2, kind: :start, zero: 0, length: 0", "index: 2, kind: :start, zero: 0, length: 4"], from: "text")
    assert_equal [[:violation, :text_header_not_derived, { t: :text_len, i: 2 }]], findings_of(database)
  end

  def test_text_value_out_of_form
    database = derived(:wide_credit, ["field: :credit, value: 40", "field: :credit, value: 4294967296"], from: "text")
    assert_equal [[:violation, :text_value_out_of_form,
                   { t: :wide_credit, i: 8, k: :dispatch, f: :credit, v: 4_294_967_296, y: :u32, m: 4_294_967_295 }]],
                 findings_of(database)
  end

  def test_text_carry_out_of_form
    database = derived(:long_event, ["index: 7, kind: :record, zero: 0, length: 20", "index: 7, kind: :record, zero: 0, length: 65540"],
                       ["name: :line, value: 512", "name: :line, value: 200000"], from: "text")
    assert_equal [[:violation, :text_carry_out_of_form, { t: :long_event, i: 7, k: :record, l: 65_540, n: 4, m: 65_531 }]],
                 findings_of(database)
  end

  def test_bad_line_in_binary
    database = derived(:binary_line, extra: bad_line(:binary_line, 20, :observe, 9))
    assert_equal [[:violation, :bad_line_in_binary, { t: :binary_line }]], findings_of(database)
  end

  def test_bad_line_and_rec
    database = derived(:both, from: "text", extra: bad_line(:both, 3, :result, 9))
    assert_equal [[:violation, :bad_line_and_rec, { t: :both, i: 3 }],
                  [:duplicate, :line_bytes, { trace: :both, index: 3 }]], findings_of(database)
  end

  def skipped(id, index, nth, bytes) = "skipped_line(trace: :#{id}, index: #{index}, nth: #{nth}, bytes: #{bytes}).\n"

  TEXT_BYTES = TEXT_LINES.sum { _1.bytesize + 1 }

  # Comment and empty lines before the first record, between two and at the
  # end are no records: the reading is that of the text without them, with
  # the record limit at the number of records and a comment at the line
  # limit.
  def test_skipped_lines_are_no_records
    extra = skipped(:commented, 0, 0, 30) + skipped(:commented, 0, 1, 0) + skipped(:commented, 5, 0, 256) +
            skipped(:commented, 12, 0, 0)
    assert_reading derived(:commented, ["name: :records, value: 64", "name: :records, value: 12"], from: "text", extra:),
                   :complete
  end

  # Their bytes count, two of the same length each.
  def test_skipped_line_bytes
    extra = skipped(:commented_bytes, 12, 0, 9) + skipped(:commented_bytes, 12, 1, 9)
    assert_refused([12, :limit_bytes], :commented_bytes, ["name: :bytes, value: 4096", "name: :bytes, value: #{TEXT_BYTES + 19}"],
                   from: "text", extra:)
    assert_reading derived(:commented_bytes, ["name: :bytes, value: 4096", "name: :bytes, value: #{TEXT_BYTES + 20}"],
                           from: "text", extra:), :complete
    extra = skipped(:early_bytes, 3, 0, 9)
    through = TEXT_LINES.take(4).sum { _1.bytesize + 1 } + 10
    assert_refused([3, :limit_bytes], :early_bytes, ["name: :bytes, value: 4096", "name: :bytes, value: #{through - 1}"],
                   from: "text", extra:)
  end

  def test_long_comment
    assert_refused [3, :line_too_long], :long_comment, from: "text", extra: skipped(:long_comment, 3, 0, 513)
    assert_refused [12, :line_too_long], :long_last, from: "text", extra: skipped(:long_last, 12, 0, 513)
  end

  # A comment is judged with the record after it, whose place the record
  # limit judges first.
  def test_long_comment_past_record_limit
    assert_refused [3, :limit_records], :long_late, ["name: :records, value: 64", "name: :records, value: 3"],
                   from: "text", extra: skipped(:long_late, 3, 0, 513)
  end

  def test_only_comments
    assert_refused [0, :missing_init], :only_comments, from: "text", drop_from: 0,
                                                       extra: skipped(:only_comments, 0, 0, 12) + skipped(:only_comments, 0, 1, 0)
  end

  def test_skipped_line_in_binary
    database = derived(:binary_skip, extra: skipped(:binary_skip, 0, 0, 3))
    assert_equal [[:violation, :skipped_line_in_binary, { t: :binary_skip }]], findings_of(database)
  end

  def test_skipped_line_past_end
    database = derived(:skip_past, from: "text", extra: skipped(:skip_past, 13, 0, 3))
    assert_equal [[:violation, :skipped_line_past_end, { t: :skip_past, i: 13, n: 12 }]], findings_of(database)
  end
end
