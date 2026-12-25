# frozen_string_literal: true

# The integrity run of the locality dump: spec/locality over the facts the
# compiler prints.
#
#   ruby -I tools/strata/lib check.rb SPEC_DIR DUMP_EXE PROGRAM_DIR...
#
# SPEC_DIR is spec/locality. DUMP_EXE (dump.exe) prints the facts of every
# program of the PROGRAM_DIRs, which are programs of the compiler's suites,
# and of every source case of SPEC_DIR/cases: the program a case's comment
# gives, with the driver DRIVERS names when it needs one. Loaded into
# SPEC_DIR/locality.dl, each print must have no integrity finding: no
# violation of a constraint of the integrity section, no dangling
# reference, no duplicate. A violation of a rule is the verdict of a
# rejected program: for each rule the compiler's checker reports, the
# findings dump.exe wrote beside the print must be the specification's.
# Each such rule has an accepted and a rejected program in PAIRS, which it
# alone fires on. A rule VALIDATED names may be broken by no print.
#
# A program of a suite must compile, and so must a case the front end
# accepts. Every case of the matrix is built or deferred: compiled to a
# print on which the compiler finds what the specification finds on the
# case's own facts (compared without the names, which differ), or
# refused by the front end with the diagnostic of the one rule its
# findings break, or named in DEFERRED with the plan item that brings
# what its program uses; nothing is skipped. Then seeded faults, each a
# print with one thing corrupted or a case left out of the coverage,
# must fail the same run.

require "fileutils"
require "strata"

module LocalityFacts
  # The entry of a case over byte strings: CALL, where `b` is a heap value.
  def self.over_bytes(call) = "fun main () = let val b = Bytes.fromList [0w1, 0w2, 0w3, 0w4] in #{call} end"

  # The compiler enters a program only at a `main` that takes unit, and a
  # case is written as functions of arguments. A case the front end accepts
  # has the call that enters it here, appended to its source; one with no
  # entry fails the run, as does an entry whose case prints nothing.
  DRIVERS = {
    "accept_callback_in_region" => over_bytes("sendIn (General.unreachable (), 0w1, b)"),
    "accept_writer_used_in_callback" => "fun main () = hello (General.unreachable (), 0w1)",
    "reject_writer_escapes_callback" =>
      "fun main () = leak (General.unreachable (), 0w1, ref (General.unreachable ()), ref NONE)",
    "reject_writer_returned_in_err" => "fun main () = leak (General.unreachable (), 0w1)",
    "reject_r3_loan_callback_returns_slice" => "fun main () = peek (General.unreachable ())",
    "accept_received_message_read" => "fun main () = size (General.unreachable ())",
    "accept_send_local" => over_bytes("report (General.unreachable (), b)"),
    "reject_received_message_leaves_region" => "fun main () = size (General.unreachable ())",
    "accept_alloc_in_region_param" => "fun main () = use ()",
    "accept_call_after_block" => "fun main () = loop (3, 0w0 : u32)",
    "accept_call_through_alias_of_val_bound_fn" => over_bytes("f b"),
    "accept_count_standalone" => "fun main () = (make 1, both (1, ref 2))",
    "accept_direct_call_of_region_closure_over_heap_value" => over_bytes("f b"),
    "accept_first_returns_outer" => over_bytes("pick b"),
    "accept_fn_identity_at_plain_type" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in keep (ref b, b) end",
    "accept_heap_closure_returns_param_capture" => "fun main () = const (Vector.fromList [0w1 : u8]) ()",
    "accept_heap_closure_updates_captured_ref" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in remember (ref b, b) () end",
    "accept_identity_at_plain_type" => "fun main () = use (Vector.fromList [0w1 : u8])",
    "accept_inner_points_at_outer" => over_bytes("f b"),
    "accept_known_closure_through_lifted_parameter" => over_bytes("f b"),
    "accept_mutual_recursion" => "fun main () = let val b = Vector.fromList [0w1 : u8] in use (b, b, ref b) end",
    "accept_region_closure_over_recursive_function" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in f (ref b, b) end",
    "accept_region_closure_to_local_param" => over_bytes("g b"),
    "accept_region_points_at_heap" => "fun main () = f ()",
    "accept_results_by_position" => over_bytes("(keep b, pickJoined (Bytes.length b = 1, b, b))"),
    "accept_use_demo" => "fun main () = demo (Vector.fromList [0w1 : u8])",
    "broken_inner_value_in_outer_result" => "fun main () = f ()",
    "broken_return_of_block_value" => "fun main () = f ()",
    "reject_block_returns_own_slice" => over_bytes("head b"),
    "reject_call_through_local_alias_of_known_fn" => over_bytes("f b"),
    "reject_fn_use_result_borrows" => "fun main () = Same.same (Vector.fromList [0w1 : u8])",
    "reject_fn_use_retains_local_param" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in Stash.stash (ref b, b) end",
    "reject_heap_closure_captures_region_value" => over_bytes("f b"),
    "reject_heap_object_holds_region_value" => over_bytes("f b"),
    "reject_heap_ref_holds_region_value" => over_bytes("f (ref b, b)"),
    "reject_inner_object_leaves_both_blocks" => over_bytes("f b"),
    "reject_keep_pair_datatype" => "fun main () = keepP (Array.array (4, 0w0 : u32))",
    "reject_later_by_arity" => over_bytes("(client b (), C.second 1 b)"),
    "reject_length_later_as_local_value" => over_bytes("(run b (), now b)"),
    "reject_list_map_retains_list" => over_bytes("(leak b, save (ref [b], b), bump b)"),
    "reject_local_param_stored" => "fun main () = let val b = Vector.fromList [0w1 : u8] in note (ref b, b) end",
    "reject_local_stored_in_array" => over_bytes("f (Array.array (4, b), b)"),
    "reject_local_to_param_stored_in_region_array" => over_bytes("g b"),
    "reject_mutual_recursion_escape" => over_bytes("use (ref b, b)"),
    "reject_pack_ascribed_unmarked" => over_bytes("escape b"),
    "reject_pack_escape" => over_bytes("escape b"),
    "reject_r1_closure_returns_capture" => over_bytes("escape b"),
    "reject_r1_higher_order" => over_bytes("escape b"),
    "reject_region_closure_over_recursive_function_escapes" => over_bytes("f b"),
    "reject_region_closure_stores_capture" => over_bytes("leak (ref b, b)"),
    "reject_region_closure_stores_one_capture_reads_another" => over_bytes("f (ref b, b, b)"),
    "reject_region_value_through_function_value" => over_bytes("feed (fn _ => (), b)"),
    "reject_region_value_to_abstract_function" => over_bytes("f b"),
    "reject_region_value_to_inferred_retainer" => over_bytes("f (ref b, b)"),
    "reject_tail_call_in_nested_region" => "fun main () = drain 3",
    "reject_tail_call_in_region" => "fun main () = pump ((), 3)",
    "reject_through_escape" => over_bytes("escape b"),
    "reject_vector_from_list_checked_through_body" =>
      "fun main () = (table (), save hello, ints (), keep [hello], views hello)"
  }.freeze

  # The source cases the compiler cannot build yet, each with what its
  # program uses that the compiler lacks and the plan item that brings it.
  # The front end must refuse each: a deferred case it accepts fails the
  # run. The reasons are read from the programs; the run does not check
  # that the refusal is for the construct named, so a case refused for
  # another stays deferred unnoticed when its item lands.
  SPECIFIED = "a line that declares a native by its specification, which is no source"
  IMPORTED = "a native no Basis structure has (Sched.later, Histogram.fill, Histogram.maximum), " \
             "which only an import declares: M9a.2"
  DEFERRED = {
    "accept_region_closure_returns_heap_capture" => "#{SPECIFIED}; #{IMPORTED}",
    "accept_summarize" => IMPORTED,
    "reject_region_closure_over_param_at_plain_type" => "#{SPECIFIED}; #{IMPORTED}",
    "reject_region_closure_result_at_plain_type" => "#{SPECIFIED}; #{IMPORTED}"
  }.freeze

  # The cases whose facts take `Bytes.copyIn` for a native function, which
  # by its marks borrows from the view it copies as well as from the
  # region. It is Basis code, and what its body returns borrows from the
  # region alone. So the findings whose origin is the view are left out of
  # these cases' own, of which there must be one, and every origin the
  # compiler names in them must be a region.
  VIEW_ORIGIN = %w[
    reject_heap_closure_captures_region_value
    reject_heap_object_holds_region_value
    reject_heap_ref_holds_region_value
    reject_local_stored_in_array
    reject_mutual_recursion_escape
    reject_region_closure_stores_capture
    reject_region_value_through_function_value
    reject_region_value_to_abstract_function
    reject_region_value_to_inferred_retainer
  ].freeze

  # The rules the front end checks, each with the words of its
  # diagnostic: a case whose findings are all of such a rule is built when
  # the front end refuses it with that diagnostic, for the rule's reason.
  FRONT_END = { region_not_innermost: "is not the innermost region open here" }.freeze

  # The program of a case file: the lines of the leading comment indented
  # by three spaces, blank comment lines between them kept, then the
  # driver. Nil for a case with no source program.
  def self.case_source(path)
    lines = File.readlines(path, chomp: true).take_while { _1.start_with?("#") }
    source = lines.filter_map { _1[/\A#   (.*)/, 1] || (_1 == "#" ? "" : nil) }
    source.shift while source.first == ""
    source.pop while source.last == ""
    return nil if source.empty?

    [*source, "", DRIVERS.fetch(File.basename(path, ".dl"), "")].join("\n") << "\n"
  end

  # Writes the program of each case of SPEC to DIRECTORY and returns the
  # names of the cases, each with its program or nil.
  def self.write_cases(spec, directory)
    FileUtils.mkdir_p(directory)
    Dir[File.join(spec, "cases", "*.dl")].sort.to_h do |path|
      name = File.basename(path, ".dl")
      source = case_source(path)
      File.write(File.join(directory, name + ".sml"), source) if source
      [name, source]
    end
  end

  def self.run_dump(exe, output, directories)
    FileUtils.rm_rf(output)
    FileUtils.mkdir_p(output)
    system(exe, output, *directories) || abort("#{exe}: failed")
  end

  # The labels of the constraints of the specification's integrity section:
  # the `forbid` statements between its header and the next section.
  def self.integrity_labels(rules)
    lines = File.readlines(rules, chomp: true)
    start = lines.index { _1.start_with?("# Integrity of the facts") } || abort("#{rules}: no integrity section")
    body = lines.drop(start + 1)
    body = body.drop_while { !_1.start_with?("# ----") }.drop(1)
    labels = body.take_while { !_1.start_with?("# ----") }.filter_map { _1[/\A\s*forbid (\w+)/, 1]&.to_sym }
    labels.empty? ? abort("#{rules}: no integrity constraint") : labels
  end

  Specification = Data.define(:program, :integrity) do
    # What the specification finds in one print: its integrity findings,
    # as lines (a violation of an integrity constraint, a dangling
    # reference, a duplicate, a row the schema refuses, an error of the
    # engine), and its violations of the rules LABELS names, sorted, each
    # as the compiler's checker writes a finding.
    def judge(path, labels)
      findings = program.database(text: [File.read(path)], name: [path]).check.findings
      problems = findings.reject { _1.is_a?(Strata::Violation) && !integrity.include?(_1.label) }
                         .map { "#{path}: #{_1}" }
      verdicts = findings.select { _1.is_a?(Strata::Violation) && labels.include?(_1.label) }
      [problems, verdicts.map { Specification.text(_1) }.sort]
    rescue Strata::Error => e
      [["#{path}: #{e.message}"], []]
    end

    def problems(path) = judge(path, []).first

    # A violation as "label name: value, ...", its bindings in the
    # constraint's order, a symbol with its colon.
    def self.text(violation)
      pairs = violation.bindings.map { |name, value| "#{name}: #{value.is_a?(Symbol) ? ":#{value}" : value}" }
      "#{violation.label} #{pairs.join(", ")}"
    end
  end

  # Where the compiler's findings on a print differ from the
  # specification's, as a line; nil where they are equal.
  def self.disagreement(path, specified, found)
    return nil if specified == found

    "#{path}: the specification only: #{(specified - found).inspect}; " \
      "the compiler only: #{(found - specified).inspect}"
  end

  # The rules that validation of the core program refuses to see broken,
  # so the checker has no check of them: a violation on a print, read as an
  # integrity finding, is a site validation let through.
  VALIDATED = %i[region_not_innermost].freeze

  # The suite of the rule pairs: for each rule the checker reports,
  # accept_LABEL.sml, which breaks no rule, and reject_LABEL.sml, which
  # breaks that rule and no other.
  PAIRS = "programs"

  # Where the pair of each rule of LABELS falls short, as lines: a program
  # missing, a finding in the accepted one, a finding of another rule or
  # none in the rejected one. With the agreement on every print, a rejected
  # program the checker finds only its rule on is one the specification
  # finds that rule on too, so the run fails when that rule is off in the
  # checker.
  def self.pair_problems(judged, labels)
    printed = judged.map(&:first)
    labels.flat_map do |label|
      accept, reject = %w[accept reject].map { "facts/#{PAIRS}.#{_1}_#{label}.facts.dl" }
      next ["#{label}: no #{PAIRS}/accept_#{label}.sml or reject_#{label}.sml"] unless
        printed.include?(accept) && printed.include?(reject)

      accepted, rejected = [accept, reject].map { File.readlines(findings_path(_1), chomp: true) }
      own, other = rejected.partition { _1.start_with?("#{label} ") }
      problems = []
      problems << "#{accept}: findings #{accepted.inspect}" unless accepted.empty?
      problems << "#{reject}: no finding of #{label}" if own.empty?
      problems << "#{reject}: findings of other rules #{other.inspect}" unless other.empty?
      problems
    end
  end

  def self.findings_path(print) = print.sub(/\.facts\.dl\z/, ".findings")

  # The labels of every rule of the specification: its `forbid` statements
  # that are no integrity constraint.
  def self.rule_labels(rules, integrity)
    File.readlines(rules, chomp: true).filter_map { _1[/\A\s*forbid (\w+)/, 1]&.to_sym }.uniq - integrity
  end

  # A finding as its rule, the positions it names and which of its names
  # are the same: the compiler names its functions, values, calls and
  # blocks otherwise than a case's facts do, so each name becomes the
  # order of its first binding in the finding ("label c: n0, i: 2, a: n1,
  # o: n1" for a value that is its own origin).
  def self.shape(finding)
    label, bindings = finding.split(" ", 2)
    names = []
    pairs = bindings.to_s.split(", ").map do |pair|
      key, value = pair.split(": ", 2)
      next pair if value.match?(/\A\d+\z/)

      names << value unless names.include?(value)
      "#{key}: n#{names.index(value)}"
    end
    [label, *pairs].join(" ")
  end

  # Whether the front end's refusal of a case is its verdict: every
  # finding of the case is of a rule FRONT_END names, and the diagnostic
  # is that rule's.
  def self.front_end_verdict?(diagnostic, expected)
    rules = expected.map { _1.split(" ", 2).first.to_sym }.uniq
    rules.size == 1 && FRONT_END.key?(rules.first) && diagnostic.include?(FRONT_END[rules.first])
  end

  # Where the coverage of the source cases falls short, as lines. CASES
  # maps each case to its program, REFUSED each case the front end refused
  # to the diagnostic, EXPECTED each case to its findings on its own facts.
  # A case is built (compiled to its print, or refused by the front end
  # for the rule of its findings) or named in DEFERRED, never both; a case
  # is never quietly left out.
  def self.coverage_problems(cases, refused, expected, deferred)
    problems = cases.filter_map do |name, source|
      diagnostic = refused[name]
      if source.nil?
        "#{name}: no program in its comment"
      elsif deferred.key?(name)
        "#{name}: deferred (#{deferred[name]}), but the front end accepts it" unless diagnostic
      elsif diagnostic && !front_end_verdict?(diagnostic, expected.fetch(name))
        "#{name}: refused by the front end and not deferred: #{diagnostic}"
      end
    end
    problems + (deferred.keys - cases.keys).map { "#{_1}: deferred, but there is no such case" }
  end

  # Whether the origin a finding names is a value, not a region of FACTS.
  def self.value_origin?(finding, facts)
    origin = finding[/ o: :(\w+)/, 1]
    origin && !facts.include?("block(id: :#{origin}")
  end

  # EXPECTED with the view left out of the origins of each case of
  # VIEW_ORIGIN; stops the run where a case has none.
  def self.without_view_origins(expected, spec)
    VIEW_ORIGIN.each_with_object(expected.dup) do |name, kept|
      facts = File.read(File.join(spec, "cases", "#{name}.dl"))
      kept[name] = expected.fetch(name).reject { value_origin?(_1, facts) }
      abort "#{name}: no finding has the copied view as its origin" if kept[name] == expected[name]
    end
  end

  # The cases of VIEW_ORIGIN that are not built, or on whose print the
  # compiler names a value as an origin, as lines.
  def self.view_origin_problems(built)
    VIEW_ORIGIN.filter_map do |name|
      next "#{name}: listed for its view's origin, but not built" unless built.include?(name)

      facts = File.read("facts/cases.#{name}.facts.dl")
      found = File.readlines(findings_path("facts/cases.#{name}.facts.dl"), chomp: true)
      named = found.select { value_origin?(_1, facts) }
      "#{name}: the compiler names a value as an origin: #{named.inspect}" if named.any?
    end
  end

  # Where the compiler's findings on the print of a source case differ
  # from the case's findings on its own facts, compared by shape, as
  # lines. A broken_ case's facts are ones no program prints, so its print
  # is checked only against the specification.
  def self.case_disagreements(built, expected)
    built.filter_map do |name|
      next if name.start_with?("broken_")

      found = File.readlines(findings_path("facts/cases.#{name}.facts.dl"), chomp: true).map { shape(_1) }.sort
      specified = expected.fetch(name).map { shape(_1) }.sort
      next if found == specified

      "#{name}: the case's findings #{specified.inspect}; the compiler's on its program #{found.inspect}"
    end
  end

  # Each seeded fault of the coverage must make it report the case it
  # names: a deferred case left out of DEFERRED, a built case put in, and
  # a built rejected case whose findings are dropped. With no case
  # deferred, the first has nothing to leave out.
  def self.seeded_coverage_faults(cases, refused, expected, built)
    named = built.first
    rejected = built.find { _1.start_with?("reject_") } || abort("cases: no rejected case is built")
    faults = {
      "#{named} named as deferred" =>
        [named, coverage_problems(cases, refused, expected, DEFERRED.merge(named => "a seeded fault"))],
      "the findings of #{rejected} dropped" =>
        [rejected, case_disagreements([rejected], expected.merge(rejected => []))]
    }
    DEFERRED.keys.first(1).each do |left_out|
      faults["#{left_out} left out of the deferred cases"] =
        [left_out, coverage_problems(cases, refused, expected, DEFERRED.except(left_out))]
    end
    faults.each do |name, (reported, found)|
      abort "seeded fault: #{name} does not report it: #{found.inspect}" unless found.any? { _1.start_with?("#{reported}: ") }
    end
  end

  # TEXT with the first mark FROM of a RELATION of the types of callbacks made
  # TO; TEXT where there is none.
  def self.remarked(text, relation, from:, to:)
    types = text.scan(/^scoped\(type: (:\w+)\)/).flatten
    text.sub(/^(#{relation}\(type: (?:#{Regexp.union(types)}), index: \d+, mark: ):#{from}\b/) { "#{$1}:#{to}" }
  end

  # What each seeded fault does to a print, and what the run must report:
  # a relation name the schema does not have (an engine error), a function's
  # row removed (a dangling reference), and two rows removed that an
  # integrity constraint reads, which must report that constraint by name;
  # and in the type of a scoped operation's callback the mark dropped from
  # what is lent, or one added to what comes back, each of which its own
  # constraint reports.
  FAULTS = {
    "a relation name" => [->(text) { text.sub(/^fn\(/, "fn_corrupt(") }, "fn_corrupt"],
    "a function's row" => [->(text) { text.sub(/^fn\([^\n]*\n/, "") }, "no row of fn begins"],
    "a parameter's row" => [->(text) { text.sub(/^param\([^\n]*\n/, "") }, "constraint value_undefined holds"],
    "a direct call's row" => [->(text) { text.sub(/^direct\([^\n]*\n/, "") }, "constraint call_target holds"],
    "the mark of what a callback is lent" =>
      [->(text) { remarked(text, "type_param", from: "local", to: "plain") }, "constraint scoped_parameter_not_local holds"],
    "the mark of what a callback gives" =>
      [->(text) { remarked(text, "type_result", from: "plain", to: "local") }, "constraint scoped_result_local holds"]
  }.freeze

  # Each fault must make the run report what it names, on the first print
  # that has what it corrupts.
  def self.seeded_faults(specification, prints, directory)
    texts = prints.to_h { [_1, File.read(_1)] }
    fault = File.join(directory, "seeded_fault.facts.dl")
    FAULTS.each do |name, (corrupt, reported)|
      path, corrupted = texts.lazy.map { |path, text| [path, corrupt.call(text)] }
                             .find { |path, text| text != texts[path] }
      abort "seeded fault: no print has #{name}" unless path
      File.write(fault, corrupted)
      found = specification.problems(fault)
      next if found.any? { _1.downcase.include?(reported) }

      abort "seeded fault: #{name} corrupted in #{path} does not report #{reported}: #{found.inspect}"
    end
    FileUtils.rm_f(fault)
  end

  def self.main(spec, exe, *suites)
    rules = File.join(spec, "locality.dl")
    specification = Specification.new(Strata.program(files: [rules]), integrity_labels(rules) + VALIDATED)
    cases = write_cases(spec, "cases")
    run_dump(exe, "facts", [*suites, "cases"])
    prints = Dir["facts/*.facts.dl"].sort
    skipped = Dir["facts/*.skipped"].sort

    # Every source case is built or deferred, checked first so that a
    # deferred case the front end accepts is reported as such; the case's
    # findings on its own facts are its verdict, which a built case's
    # print must give.
    all_rules = rule_labels(rules, specification.integrity) + VALIDATED
    expected = cases.keys.to_h { [_1, specification.judge(File.join(spec, "cases", "#{_1}.dl"), all_rules).last] }
    refused = skipped.filter_map do |path|
      suite, name = File.basename(path, ".skipped").split(".", 2)
      [name, File.read(path).strip] if suite == "cases"
    end.to_h
    coverage = coverage_problems(cases, refused, expected, DEFERRED)
    abort coverage.join("\n") unless coverage.empty?

    suite_names = suites.map { File.basename(_1) }
    stopped = skipped.select { suite_names.include?(File.basename(_1).split(".").first) }
    # A program the front end accepted must compile to its print: a stop
    # after the front end is a compiler defect, or a case with no `main`.
    stopped += Dir["facts/*.failed"].sort
    abort stopped.map { "#{_1}: #{File.read(_1)}" }.join if stopped.any?
    abort "facts: no print" if prints.empty?
    unbuilt = DRIVERS.keys.reject { prints.include?("facts/cases.#{_1}.facts.dl") }
    abort "drivers of cases that print nothing: #{unbuilt.join(", ")}" if unbuilt.any?

    built = cases.keys.reject { refused.key?(_1) }
    expected = without_view_origins(expected, spec)
    verdicts = view_origin_problems(built) + case_disagreements(built, expected)
    abort verdicts.join("\n") unless verdicts.empty?
    seeded_coverage_faults(cases, refused, expected, built)

    # The checker's findings on each print must be the specification's
    # violations of the rules the checker reports, which dump.exe lists.
    labels = File.readlines("facts/labels", chomp: true).map(&:to_sym)
    judged = prints.map { [_1, *specification.judge(_1, labels)] }
    problems = judged.flat_map { _2 }
    abort problems.join("\n") unless problems.empty?
    disagreements = judged.filter_map do |path, _, specified|
      disagreement(path, specified, File.readlines(findings_path(path), chomp: true))
    end
    abort disagreements.join("\n") unless disagreements.empty?
    pairs = pair_problems(judged, labels.map(&:to_s))
    abort pairs.join("\n") unless pairs.empty?
    seeded_faults(specification, prints, "facts")

    agreed = judged.sum { _3.size }
    unchecked = rule_labels(rules, specification.integrity) - labels
    by_front_end = refused.keys - DEFERRED.keys
    broken, compared = built.partition { _1.start_with?("broken_") }
    puts "locality facts: #{prints.size} programs have no integrity finding"
    puts "locality check: the compiler's #{agreed} findings are the specification's; " \
         "#{labels.size} rules each fire on their rejected program and on no accepted one; " \
         "rules no print breaks: #{VALIDATED.join(", ")}; rules not checked: #{unchecked.join(", ")}"
    puts "locality cases: of #{cases.size}, #{compared.size} compiled with the case's findings, " \
         "#{by_front_end.size} refused by the front end for the rule of their findings (#{by_front_end.join(", ")}), " \
         "#{broken.size} broken_ compiled and checked on their print alone, #{DEFERRED.size} deferred"
    DEFERRED.each { puts "  deferred #{_1}: #{_2}" }
  end
end

LocalityFacts.main(*ARGV) if $PROGRAM_NAME == __FILE__
