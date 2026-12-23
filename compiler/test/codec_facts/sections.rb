# frozen_string_literal: true

# The schema sections of the dump against its facts: the independent decoder
# of spec/bytes reads each app's section, and the facts it finds are those the
# dump states of the compiler's tables, which check.rb compares with
# spec/codec's cases.
#
#   ruby -I tools/strata/lib sections.rb SPEC_DIR FACTS...
#
# FACTS is a dump with an `# image` line for each app. The seeded faults, each
# planted in the first section that has a place for it, must each be caught:
# refused by the decoder, or read as other facts.

require "strata"
require File.join(File.expand_path(ARGV.fetch(0)), "bytes/schema_decoder")

module SchemaFacts
  SPEC = ARGV.shift
  FILES = %w[isa/code_unit.dl layout/object.dl image/entry.dl image/image.dl].freeze
  IMAGE = /^# image (\w+) shapes (\h*) constants (\h*) schemas (\h*)$/

  def self.bytes(hex) = [hex].pack("H*")

  # Each app's sections, and its facts in the order of their text.
  def self.apps(path)
    text = File.read(path)
    stated = text.lines(chomp: true).grep(/\A[a-z]/).reject { _1.start_with?("app(") }
    text.scan(IMAGE).map do |name, shapes, constants, schemas|
      section = SchemaDecoder::Section.new(schemas: bytes(schemas), shapes: bytes(shapes), constants: bytes(constants))
      [name, section, stated.grep(/:#{name}_/).sort]
    end
  end

  def self.words(section) = section.schemas.unpack("V*")

  # The first word of the first table that is of this kind, from an index on.
  def self.word_of(words, kind, from = words[1])
    (from...words.length).find { words[_1] & 15 == kind }
  end

  LEAF = 1
  OBJECT = 3
  DATATYPE = 4
  # Each fault: the words changed, or nil where the section has no place for it.
  FAULTS = {
    "a table one word short" => lambda { |words|
      words[0] > 1 && words.tap { _1[4] -= 1 }
    },
    "a run one entry short" => lambda { |words|
      at = word_of(words, DATATYPE) and words.tap { _1[at] -= 1 << 16 }
    },
    "a shape number off by one" => lambda { |words|
      at = word_of(words, OBJECT) and words.tap { _1[at] += 1 << 16 }
    },
    "an unused field that is not zero" => lambda { |words|
      at = word_of(words, LEAF) and words.tap { _1[at] |= 1 << 8 }
    },
    "two entries exchanged" => lambda { |words|
      at = (words[1]...(words.length - 1)).find do
        words[_1] & 15 == LEAF && words[_1 + 1] & 15 == LEAF && words[_1] != words[_1 + 1]
      end
      at and words.tap { _1[at], _1[at + 1] = _1[at + 1], _1[at] }
    }
  }.freeze

  def self.caught?(decoder, name, section, facts)
    decoder.facts(name, section).sort != facts
  rescue SchemaDecoder::Refused
    true
  end

  def self.missed(decoder, apps)
    FAULTS.reject do |_, plant|
      planted = apps.lazy.filter_map do |name, section, facts|
        words = plant.call(words(section)) if section.schemas.bytesize.positive?
        [name, section.with(schemas: words.pack("V*")), facts] if words
      end.first
      planted && caught?(decoder, *planted)
    end.keys
  end

  def self.main(paths)
    model = Strata.program(files: FILES.map { File.join(SPEC, _1) }).database(text: [], name: []).check!
    decoder = SchemaDecoder.new(model)
    apps = paths.flat_map { apps(_1) }
    abort "no image in #{paths.join(', ')}" if apps.empty?
    apps.each do |name, section, facts|
      found = decoder.facts(name, section).sort
      next if found == facts

      abort "#{name}: the section and the tables differ\n#{((found - facts) + (facts - found)).first(20).join("\n")}"
    end
    missed = missed(decoder, apps)
    abort "not caught: #{missed.join('; ')}" unless missed.empty?
    puts "schema sections: #{apps.length} apps read back, #{FAULTS.length} faults caught"
  end
end

SchemaFacts.main(ARGV)
