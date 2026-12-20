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
# accepts. A case the front end refuses is skipped and listed with the
# first line of the diagnostic. Then seeded faults, each a
# print with one thing corrupted, must fail the same run.

require "fileutils"
require "strata"

module LocalityFacts
  # The compiler enters a program only at a `main` that takes unit, and a
  # case is written as functions of arguments. A case the front end accepts
  # has the call that enters it here, appended to its source; one with no
  # entry fails the run, as does an entry whose case prints nothing.
  DRIVERS = {
    "accept_alloc_in_region_param" => "fun main () = use ()",
    "accept_count_standalone" => "fun main () = (make 1, both (1, ref 2))",
    "accept_region_points_at_heap" => "fun main () = f ()",
    "broken_inner_value_in_outer_result" => "fun main () = f ()",
    "broken_return_of_block_value" => "fun main () = f ()",
    "reject_keep_pair_datatype" => "fun main () = keepP (Array.array (4, 0w0 : u32))",
    "reject_tail_call_in_nested_region" => "fun main () = drain 3",
    "reject_tail_call_in_region" => "fun main () = pump ((), 3)"
  }.freeze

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

  def self.write_cases(spec, directory)
    FileUtils.mkdir_p(directory)
    Dir[File.join(spec, "cases", "*.dl")].sort.each do |path|
      source = case_source(path)
      File.write(File.join(directory, File.basename(path, ".dl") + ".sml"), source) if source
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
    write_cases(spec, "cases")
    run_dump(exe, "facts", [*suites, "cases"])
    prints = Dir["facts/*.facts.dl"].sort
    skipped = Dir["facts/*.skipped"].sort
    suite_names = suites.map { File.basename(_1) }
    refused = skipped.select { suite_names.include?(File.basename(_1).split(".").first) }
    # A program the front end accepted must compile to its print: a stop
    # after the front end is a compiler defect, or a case with no `main`.
    stopped = refused + Dir["facts/*.failed"].sort
    abort stopped.map { "#{_1}: #{File.read(_1)}" }.join if stopped.any?
    abort "facts: no print" if prints.empty?
    unbuilt = DRIVERS.keys.reject { prints.include?("facts/cases.#{_1}.facts.dl") }
    abort "drivers of cases that print nothing: #{unbuilt.join(", ")}" if unbuilt.any?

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
    puts "locality facts: #{prints.size} programs have no integrity finding (#{skipped.size} cases skipped)"
    puts "locality check: the compiler's #{agreed} findings are the specification's; " \
         "#{labels.size} rules each fire on their rejected program and on no accepted one; " \
         "rules no print breaks: #{VALIDATED.join(", ")}; rules not checked: #{unchecked.join(", ")}"
    skipped.each { puts "  skipped #{File.basename(_1, ".skipped")}: #{File.read(_1).strip}" }
  end
end

LocalityFacts.main(*ARGV) if $PROGRAM_NAME == __FILE__
