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
  # The compiler enters a program only at a `main` that takes unit, and a
  # case is written as functions of arguments. A case the front end accepts
  # has the call that enters it here, appended to its source; one with no
  # entry fails the run, as does an entry whose case prints nothing.
  DRIVERS = {
    "accept_alloc_in_region_param" => "fun main () = use ()",
    "accept_call_after_block" => "fun main () = loop (3, 0w0 : u32)",
    "accept_count_standalone" => "fun main () = (make 1, both (1, ref 2))",
    "accept_fn_identity_at_plain_type" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in keep (ref b, b) end",
    "accept_heap_closure_returns_param_capture" => "fun main () = const (Vector.fromList [0w1 : u8]) ()",
    "accept_heap_closure_updates_captured_ref" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in remember (ref b, b) () end",
    "accept_identity_at_plain_type" => "fun main () = use (Vector.fromList [0w1 : u8])",
    "accept_mutual_recursion" => "fun main () = let val b = Vector.fromList [0w1 : u8] in use (b, b, ref b) end",
    "accept_region_closure_over_recursive_function" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in f (ref b, b) end",
    "accept_region_points_at_heap" => "fun main () = f ()",
    "accept_use_demo" => "fun main () = demo (Vector.fromList [0w1 : u8])",
    "broken_inner_value_in_outer_result" => "fun main () = f ()",
    "broken_return_of_block_value" => "fun main () = f ()",
    "reject_fn_use_result_borrows" => "fun main () = Same.same (Vector.fromList [0w1 : u8])",
    "reject_fn_use_retains_local_param" =>
      "fun main () = let val b = Vector.fromList [0w1 : u8] in Stash.stash (ref b, b) end",
    "reject_keep_pair_datatype" => "fun main () = keepP (Array.array (4, 0w0 : u32))",
    "reject_local_param_stored" => "fun main () = let val b = Vector.fromList [0w1 : u8] in note (ref b, b) end",
    "reject_tail_call_in_nested_region" => "fun main () = drain 3",
    "reject_tail_call_in_region" => "fun main () = pump ((), 3)",
    "reject_vector_from_list_checked_through_body" =>
      "fun main () = (table (), save hello, ints (), keep [hello], views hello)"
  }.freeze

  # The source cases the compiler cannot build yet, each with what its
  # program uses that the compiler lacks and the plan item that brings it.
  # The front end must refuse each: a deferred case it accepts fails the
  # run. The reasons are read from the programs; the run does not check
  # that the refusal is for the construct named, so a case refused for
  # another stays deferred unnoticed when its item lands.
  BYTES = "the Basis structure Bytes and its type bytes: M7.6"
  SEND = "send, a native of the process interface: M8.6"
  SCOPED = "scoped calls (Tx.send, Rx.withFrame) and the writer of Buffer: M9b.2a"
  BITS = "bit syntax: M7.1"
  SPECIFIED = "a line that declares a native by its specification, which is no source"
  IMPORTED = "a native no Basis structure has (Sched.later, Histogram.fill, Histogram.maximum), " \
             "which only an import declares: M9a.2"
  DEFERRED = {
    "accept_call_through_alias_of_val_bound_fn" => BYTES,
    "accept_direct_call_of_region_closure_over_heap_value" => BYTES,
    "accept_first_returns_outer" => BYTES,
    "accept_inner_points_at_outer" => BYTES,
    "accept_known_closure_through_lifted_parameter" => BYTES,
    "accept_region_closure_returns_heap_capture" => "#{SPECIFIED}; #{IMPORTED}; #{BYTES}",
    "accept_region_closure_to_local_param" => BYTES,
    "accept_results_by_position" => BYTES,
    "accept_send_local" => "#{SEND}; #{BYTES}",
    "accept_summarize" => IMPORTED,
    "accept_writer_used_in_callback" => "#{SCOPED}; #{BITS}",
    "reject_block_returns_own_slice" => BYTES,
    "reject_call_through_local_alias_of_known_fn" => BYTES,
    "reject_heap_closure_captures_region_value" => BYTES,
    "reject_heap_object_holds_region_value" => BYTES,
    "reject_heap_ref_holds_region_value" => BYTES,
    "reject_inner_object_leaves_both_blocks" => BYTES,
    "reject_later_by_arity" => BYTES,
    "reject_length_later_as_local_value" => BYTES,
    "reject_list_map_retains_list" => BYTES,
    "reject_local_stored_in_array" => BYTES,
    "reject_local_to_param_stored_in_region_array" => BYTES,
    "reject_mutual_recursion_escape" => BYTES,
    "reject_pack_ascribed_unmarked" => BYTES,
    "reject_pack_escape" => BYTES,
    "reject_r1_closure_returns_capture" => BYTES,
    "reject_r1_higher_order" => BYTES,
    "reject_r3_loan_callback_returns_slice" => "#{SPECIFIED}; #{SCOPED}; #{BYTES}",
    "reject_region_closure_over_param_at_plain_type" => "#{SPECIFIED}; #{IMPORTED}; #{BYTES}",
    "reject_region_closure_over_recursive_function_escapes" => BYTES,
    "reject_region_closure_result_at_plain_type" => "#{SPECIFIED}; #{IMPORTED}; #{BYTES}",
    "reject_region_closure_stores_capture" => BYTES,
    "reject_region_closure_stores_one_capture_reads_another" => BYTES,
    "reject_region_value_through_function_value" => BYTES,
    "reject_region_value_to_abstract_function" => BYTES,
    "reject_region_value_to_inferred_retainer" => BYTES,
    "reject_through_escape" => BYTES,
    "reject_writer_escapes_callback" => SCOPED,
    "reject_writer_returned_in_err" => SCOPED
  }.freeze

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

  # What each seeded fault does to a print, and what the run must report:
  # a relation name the schema does not have (an engine error), a function's
  # row removed (a dangling reference), and two rows removed that an
  # integrity constraint reads, which must report that constraint by name.
  FAULTS = {
    "a relation name" => [->(text) { text.sub(/^fn\(/, "fn_corrupt(") }, "fn_corrupt"],
    "a function's row" => [->(text) { text.sub(/^fn\([^\n]*\n/, "") }, "no row of fn begins"],
    "a parameter's row" => [->(text) { text.sub(/^param\([^\n]*\n/, "") }, "constraint value_undefined holds"],
    "a direct call's row" => [->(text) { text.sub(/^direct\([^\n]*\n/, "") }, "constraint call_target holds"]
  }.freeze

  # Each fault must make the run report what it names, on a print that has
  # a call and a parameter.
  def self.seeded_faults(specification, prints, directory)
    path = prints.find { (text = File.read(_1)).match?(/^call\(/) && text.match?(/^param\(/) } ||
           abort("facts: no print has a call and a parameter")
    text = File.read(path)
    fault = File.join(directory, "seeded_fault.facts.dl")
    FAULTS.each do |name, (corrupt, reported)|
      File.write(fault, corrupt.call(text))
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
    verdicts = case_disagreements(built, expected)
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
