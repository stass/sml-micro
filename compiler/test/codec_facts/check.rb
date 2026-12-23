# frozen_string_literal: true

# The comparison of the sendable dump with spec/codec: the figures the
# compiler gives a message type are those the specification derives from its
# codec table, and its codec table is the case's.
#
#   ruby -I tools/strata/lib check.rb SPEC_DIR FIGURES TABLES GENERATED
#
# SPEC_DIR is spec/codec; the others are what dump.exe prints for the types
# of its cases and for generated types. The tables of both are checked by
# every rule of the specification, which must find nothing wrong with them,
# and the table of each case's type is written out as the case's is. Nothing
# compares a generated type's table with its type.
#
# Each descriptor of the cases has the name of a type of the dump. For each
# message limit of the dump, the figures the cases record are replaced by the
# compiler's, and the specification must
# find nothing wrong with them: it derives every figure again and refuses a
# recorded one that differs (figure_differs). Where the compiler refuses the
# type, the specification must find the constraint it names, at the figure
# it names. A descriptor the dump does not name is a problem, but for one of
# a type the language does not have.

require "strata"

module CodecFacts
  # Descriptors of address leaves, which the language gains with the
  # operations that make them.
  WITHOUT_A_TYPE = %w[back].freeze
  # The case each case is loaded with, if one: receive.dl states receives
  # of nine.dl's message.
  BESIDE = { "receive.dl" => "nine.dl" }.freeze
  # The rows of receives, refused ones among them, which are about no table.
  RECEIVE = /^receive\(.*$/
  # The figure each constraint finds past its bound, from its bindings.
  EXCEEDED = {
    too_many_slots: ->(found) { found[:s].length },
    too_many_objects: ->(found) { found[:k] },
    too_many_words: ->(found) { found[:w] },
    no_value_within_limit: ->(found) { found[:m] }
  }.freeze
  DESCRIPTOR = /^descriptor\(id: :(\w+),/
  ACCEPTED = /\Aslots (\d+) objects (\d+) words (\d+) smallest (\d+) largest (\d+)\z/
  REFUSED = /\Arefused (\w+) (\d+)\z/

  # The cases with limit as every app's and the compiler's figures under it in
  # place of those they record; a refused type keeps the recorded ones, which then differ.
  def self.restated(text, limit, verdicts)
    verdicts.reduce(text.gsub(/(?<=, limit: )\d+/, limit.to_s)) do |stated, (name, verdict)|
      accepted = ACCEPTED.match(verdict) or next stated
      _, slots, objects, words, smallest, largest = accepted.to_a
      next stated unless text.match?(/^descriptor\(id: :#{name},/)

      stated = replaced(stated, /^descriptor\(id: :#{name}, .* slots: \K\d+/, slots)
      replaced(stated, /^figures\(descriptor: :#{name}, \K.*$/,
               "objects: #{objects}, words: #{words}, smallest: #{smallest}, largest: #{largest}).")
    end
  end

  # A row left as the case records it would be compared with itself.
  def self.replaced(text, row, figures)
    text.sub!(row, figures) or abort "a case has no row #{row.source}"
    text
  end

  # The findings about the figures of each descriptor of a case, by name.
  # Its other rules are the subject of the specification's own test; but a
  # case whose facts are malformed is not checked at all.
  def self.findings(program, text)
    found = program.database(text: [text], name: ["case"]).check.findings
    malformed = found.reject { _1.is_a?(Strata::Violation) }
    abort malformed.map(&:to_s).join("\n") unless malformed.empty?
    found.select { [:figure_differs, *EXCEEDED.keys].include?(_1.label) }.group_by { _1.bindings[:d].to_s }
  end

  def self.agrees?(verdict, found)
    refused = REFUSED.match(verdict)
    return found.empty? unless refused

    found.any? do |finding|
      finding.label == refused[1].to_sym &&
        EXCEEDED.fetch(finding.label).call(finding.bindings) == Integer(refused[2])
    end
  end

  def self.problems(program, cases, limit, verdicts)
    named = cases.flat_map { _1.scan(DESCRIPTOR).flatten } - WITHOUT_A_TYPE
    unlike = (named - verdicts.keys) | (verdicts.keys - named)
    return ["no descriptor and type both named #{unlike.join(', ')}"] unless unlike.empty?

    found = cases.map { findings(program, restated(_1, limit, verdicts)) }.reduce({}, :merge)
    verdicts.reject { |name, verdict| agrees?(verdict, found.fetch(name, [])) }.map do |name, verdict|
      "limit #{limit}: #{name}: #{verdict}, but spec/codec finds #{found.fetch(name, []).map(&:to_s)}"
    end
  end

  # The figures that differ from those of the cases, at each limit. A type
  # refused at every limit would have had no figure compared but the refused.
  def self.figure_problems(program, cases, dump)
    lines = File.readlines(dump, chomp: true).map { _1.split(" ", 3) }
    accepted = lines.filter_map { |name, _, verdict| name if ACCEPTED.match?(verdict) }
    unaccepted = lines.map(&:first).uniq - accepted
    abort "#{dump}: no figures" if lines.empty?
    abort "#{dump}: no limit accepts #{unaccepted.join(', ')}" unless unaccepted.empty?

    lines.group_by { Integer(_1[1]) }.flat_map do |limit, stated|
      problems(program, cases, limit, stated.to_h { |name, _, verdict| [name, verdict] })
    end
  end

  # The model of the facts of a dump, without a finding.
  def self.accepted(program, path)
    database = program.database(text: [File.read(path)], name: [path])
    found = database.check.findings
    abort "#{path}: spec/codec finds\n#{found.first(20).join("\n")}" unless found.empty?
    database.check!
  end

  # What each shape and image object of a model is, by name.
  def self.shapes(model)
    says = model.rows(:shape).to_h { [_1.id.to_s, _1.to_h.except(:id)] }
    says.update(model.rows(:array_shape).to_h { [_1.id.to_s, _1.to_h.except(:id)] })
    objects = model.rows(:image_object).to_h do |object|
      [object.id.to_s, { object_of: says.fetch(object.shape.to_s) }]
    end
    says.merge(objects)
  end

  # The text of each table, with what each shape and image object is in place
  # of its name, which each image chooses, and which places name the same one.
  def self.table_texts(model)
    says = shapes(model)
    model.rows(:table_text).to_h do |row|
      met = []
      text = row.text.gsub(/(?<=\bvector |\bbox |\bsingleton )\w+/) do |name|
        met |= [name]
        "<#{met.index(name)}: #{says.fetch(name)}>"
      end
      [row.descriptor.to_s, text]
    end
  end

  # The types whose table is not that of the case.
  def self.table_problems(program, cases, path)
    ours = table_texts(accepted(program, path))
    number = File.read(path).scan(/^# (\w+) (\w+)$/).to_h
    models = cases.map { program.database(text: [_1], name: ["case"]).check! }
    stated = models.map { table_texts(_1) }.reduce({}, :merge)
    stated = stated.except(*WITHOUT_A_TYPE)
    unless stated.keys.sort == number.keys.sort
      abort "#{path}: the types are not those of the cases"
    end

    stated.filter_map do |name, text|
      found = ours.fetch(number.fetch(name))
      next if found == text

      "#{name}: the table is\n  #{found}\nbut the case has\n  #{text}"
    end
  end

  # The number of generated descriptors, all accepted and none lost.
  def self.generated_count(program, path)
    count = accepted(program, path).rows(:descriptor).count
    printed = File.read(path)[/\A# descriptors (\d+)$/, 1]
    abort "#{path}: #{count} descriptors of #{printed}" unless count.positive? && count.to_s == printed
    count
  end

  def self.main(spec, figures, tables, generated)
    program = Strata.program(files: [File.join(spec, "codec.dl")])
    files = Dir.children(File.join(spec, "cases")).sort
    texts = files.to_h { [_1, File.read(File.join(spec, "cases", _1))] }
    cases = texts.except(*BESIDE.values).map do |file, text|
      [*texts.values_at(*BESIDE[file]), text].join("\n")
    end
    alone = texts.values.map { _1.gsub(RECEIVE, "") }
    problems = figure_problems(program, cases, figures) +
               table_problems(program, alone, tables)
    abort problems.uniq.join("\n") unless problems.empty?
    count = generated_count(program, generated)
    puts "codec facts: figures and tables agree with spec/codec, " \
         "#{count} generated descriptors among them"
  end
end

CodecFacts.main(*ARGV) if $PROGRAM_NAME == __FILE__
