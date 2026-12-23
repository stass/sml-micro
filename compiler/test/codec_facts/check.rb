# frozen_string_literal: true

# The comparison of the sendable dump: the figures the compiler gives a
# message type are those spec/codec derives from its codec table.
#
#   ruby -I tools/strata/lib check.rb SPEC_DIR DUMP
#
# SPEC_DIR is spec/codec. Each descriptor of its cases has the name of a
# type of the dump. For each message limit of the dump, the figures the
# cases record are replaced by the compiler's, and the specification must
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

  def self.main(spec, dump)
    program = Strata.program(files: [File.join(spec, "codec.dl")])
    files = Dir.children(File.join(spec, "cases")).sort - BESIDE.values
    cases = files.map { |file| [*BESIDE[file], file].map { File.read(File.join(spec, "cases", _1)) }.join("\n") }
    lines = File.readlines(dump, chomp: true).map { _1.split(" ", 3) }
    abort "#{dump}: no figures" if lines.empty?
    problems = lines.group_by { Integer(_1[1]) }.flat_map do |limit, stated|
      problems(program, cases, limit, stated.to_h { |name, _, verdict| [name, verdict] })
    end
    abort problems.uniq.join("\n") unless problems.empty?
    puts "codec facts: #{lines.size} verdicts agree with spec/codec"
  end
end

CodecFacts.main(*ARGV) if $PROGRAM_NAME == __FILE__
