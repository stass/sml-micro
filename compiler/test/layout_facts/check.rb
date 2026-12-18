# frozen_string_literal: true

# The comparison of the layout dump: the compiler's layouts equal spec/layout's.
#
#   ruby -I tools/strata/lib check.rb LAYOUT_DL DUMP_DIR
#
# For each NAME.declarations.dl that dump.exe wrote, spec/layout is run over
# the compiler's declarations, which must give no finding, and the rows it
# derives for the relations the compiler decides must be exactly those of
# NAME.results.dl: the results are stated on top of the declarations and
# the derived rows removed again, as spec/layout's own test states its
# vectors. Removing a row that is not stated raises, so every derived row
# is among the compiler's; and the rows left number those of the
# declarations only if every row of the compiler's was derived.

require "strata"

module LayoutFacts
  # The result relations Layout_facts writes. scalar_only is compared for
  # the datatypes alone: the specification also derives it for built-in
  # and declared scalar types, which the compiler states no row for.
  RESULTS = %i[repr layout expansion tag null_constructor singleton box bitmap].freeze

  def self.derived(model)
    datatypes = model.rows(:datatype).map(&:id)
    rows = RESULTS.flat_map { model.rows(_1).to_a }
    rows + model.rows(:scalar_only).select { datatypes.include?(_1.type) }
  end

  # The problems of one program's dump, empty when the layouts agree.
  def self.problems(program, declarations, results)
    database = program.database(text: [File.read(declarations)], name: [declarations])
    findings = database.check.findings
    return findings.map { "#{declarations}: #{_1}" } unless findings.empty?

    stated = database.check.stats.stated
    rest = database.with(text: [File.read(results)], name: [results]).without(*derived(database.check!))
    return [] if rest.check.stats.stated == stated

    ["#{results}: a row that spec/layout does not derive"]
  rescue Strata::Error => e
    ["#{results}: a row spec/layout derives is missing (#{e.message})"]
  end

  def self.main(layout, directory)
    program = Strata.program(files: [layout])
    dumps = Dir[File.join(directory, "*.declarations.dl")].sort
    abort "#{directory}: no dump" if dumps.empty?
    problems = dumps.flat_map do |declarations|
      problems(program, declarations, declarations.sub(/\.declarations\.dl\z/, ".results.dl"))
    end
    abort problems.join("\n") unless problems.empty?
    puts "layout facts: #{dumps.size} programs agree with spec/layout"
  end
end

LayoutFacts.main(*ARGV) if $PROGRAM_NAME == __FILE__
