# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "strata"

# The tables of spec/isa and spec/image, read from the checked Strata model
# into a value both renderers (c.rb, ocaml.rb) share. Every name, number and
# type comes from the model and the declarations of its relations; SOURCES
# says only which relations are tables and what shape each has. gen.rb is
# the entry point.
module Gen
  class Error < StandardError; end

  # An identifier as lower-case words; a renderer joins them in its own
  # case. Built from a symbol (:turn_size) or a string ("GET8", "Root maps").
  Name = Data.define(:words) do
    def self.of(text)
      words = text.to_s.downcase.split(/[^a-z0-9]+/).reject(&:empty?)
      unless words.first&.match?(/\A[a-z]/)
        raise Error, "#{text.inspect} gives no identifier that starts with " \
                     "a letter"
      end

      new(words: words.freeze)
    end

    def +(other) = Name.new(words: (words + other.words).freeze)
    def snake = words.join("_")
    def upper = snake.upcase
    def capital = snake.capitalize
  end

  # Every text the generator copies into a string literal or a comment
  # passes here. Anything else could change meaning there (a backslash
  # escape, a quote, a comment delimiter) or break the ASCII-only rule.
  PLAIN_TEXT = %r{\A[A-Za-z0-9_ ,.;:()+=/-]*\z}

  def self.plain(text, origin:)
    return text if text.match?(PLAIN_TEXT)

    raise Error, "#{origin}: #{text.inspect} has a character the generator " \
                 "does not copy into source"
  end

  # Words of text in lines of at most width characters (a longer word has
  # a line of its own), for comments.
  def self.wrap(text, width)
    text.split.each_with_object([]) do |word, lines|
      if lines.empty? || lines.last.size + 1 + word.size > width
        lines << word.dup
      else
        lines.last << " " << word
      end
    end
  end

  # Column types as the renderers see them. A 0..1 interval is a flag (the
  # specifications write flags so; Strata has no boolean type). Ref names
  # the enumeration a domain column points into.
  Flag = Data.define
  Int = Data.define(:low, :high, :hex)
  Text = Data.define
  Ref = Data.define(:enum)

  Column = Data.define(:name, :type)
  # A row of an enumerated relation: its constructor name, its key (the
  # value of the enumeration's key column, or nil) and one cell per column.
  Member = Data.define(:name, :key, :cells)
  # An enumerated relation. key is the Column whose value a member encodes
  # (an opcode's number), or nil when members are only distinct.
  Enum = Data.define(:name, :key, :columns, :members)
  Constant = Data.define(:name, :value, :hex)
  Field = Data.define(:name, :offset, :size, :type, :meaning)
  Layout = Data.define(:name, :size, :fields)
  Tables = Data.define(:spec, :path, :constants, :enums, :layouts)

  # Where a specification's tables are. path: its file; uses: files of
  # facts it shares with another specification, which its program loads
  # before path; constants: a relation of (name, value) rows; enums:
  # relations whose rows become an enumeration, named by the `name` column
  # and encoded by the `key` column; layouts: whether the spec has `layout`
  # and `field` relations of fixed-size records.
  #
  # An enumeration's details are relations with one row per member, whose
  # first column is typed by the enumeration's relation: their other
  # columns join the member's info, as `sem` gives each opcode its flow.
  EnumSource = Data.define(:relation, :name, :key, :details) do
    def initialize(relation:, name:, key: nil, details: [])
      super
    end
  end
  Source = Data.define(:spec, :path, :uses, :constants, :enums, :layouts) do
    # The Strata program of the specification in the tree at root: its
    # uses, then the file at path, or text read in place of that file.
    def program(root, text: nil)
      files = [*uses, *(path unless text)].map { File.join(root, _1) }
      text ? Strata.program(files:, text:, name: path) : Strata.program(files:)
    end
  end

  CODE_UNIT = "spec/isa/code_unit.dl"

  SOURCES = [
    Source.new(
      spec: :isa, path: "spec/isa/isa.dl", uses: [CODE_UNIT],
      constants: :constant,
      enums: [EnumSource.new(relation: :word_field, name: :name),
              EnumSource.new(relation: :trailing, name: :name),
              EnumSource.new(relation: :form, name: :name),
              EnumSource.new(relation: :flow, name: :name),
              EnumSource.new(relation: :opcode, name: :mnemonic, key: :number,
                             details: [:sem]),
              EnumSource.new(relation: :reason, name: :name, key: :rank),
              EnumSource.new(relation: :fault, name: :name),
              EnumSource.new(relation: :result, name: :name),
              EnumSource.new(relation: :status, name: :name)],
      layouts: false
    ),
    Source.new(
      spec: :image, path: "spec/image/image.dl", uses: [CODE_UNIT],
      constants: :constant,
      enums: [EnumSource.new(relation: :section_kind, name: :name, key: :id),
              EnumSource.new(relation: :word, name: :name),
              EnumSource.new(relation: :word_field, name: :name),
              EnumSource.new(relation: :place, name: :name),
              EnumSource.new(relation: :form_rule, name: :name, key: :rank)],
      layouts: true
    )
  ].freeze

  module Reader
    module_function

    # The tables of source, from program (Strata.program of its file). A
    # specification with findings raises Strata::Rejected.
    def read(source, program)
      model = program.database.check!
      enum_relations = source.enums.map(&:relation)
      Tables.new(
        spec: Name.of(source.spec), path: source.path,
        constants: constants(source, program, model),
        enums: source.enums.map { enum(_1, program, model, enum_relations) },
        layouts: source.layouts ? layouts(model) : []
      )
    end

    def constants(source, program, model)
      hex = hex?(program[source.constants].find_column(:value))
      model.rows(source.constants).map do |row|
        Constant.new(name: Name.of(row.name), value: row.value, hex:)
      end
    end

    def enum(source, program, model, enum_relations)
      declared = declared_columns(source, program)
      names = declared.map(&:name)
      columns = declared.map do |column|
        Column.new(name: Name.of(column.name),
                   type: type(column, enum_relations))
      end
      rows = model.rows(source.relation).map(&:to_h)
      rows = rows.sort_by { _1.fetch(source.key) } if source.key
      members = rows.map do |own|
        row = own
        source.details.each { |detail| row = join_detail(model, detail, row) }
        origin = "#{source.relation} #{row}"
        Member.new(name: Name.of(row.fetch(source.name)),
                   key: source.key && row.fetch(source.key),
                   cells: row.values.map { cell(_1, origin:) })
      end
      key = source.key && columns[names.index(source.key)]
      Enum.new(name: Name.of(source.relation), key:, columns:, members:)
    end

    # The enumeration's columns, then the columns each detail adds; refused
    # when two share a name, which would let one overwrite the other.
    def declared_columns(source, program)
      declared = program[source.relation].columns +
                 source.details.flat_map { detail_columns(source, program[_1]) }
      names = declared.map(&:name)
      if names.uniq.size != names.size
        raise Error, "#{source.relation} and its details " \
                     "#{source.details.join(', ')} share a column name"
      end

      declared
    end

    # The columns a detail adds: all but its first, which must be typed by
    # the enumeration's relation.
    def detail_columns(source, detail)
      first, *rest = detail.columns
      unless first.type in Strata::Domain[relation: ^(source.relation)]
        raise Error, "#{detail.name} is no detail of #{source.relation}: " \
                     "its first column #{first.name} is not typed " \
                     "#{source.relation}"
      end

      rest
    end

    # Returns row extended by the columns, after the first, of the one row of
    # the detail relation whose first column holds row's first value. A
    # `one per` detail has exactly that row; any other count is refused.
    def join_detail(model, relation, row)
      first = row.values.first
      matches = model.rows(relation).map(&:to_h).select do
        _1.values.first == first
      end
      unless matches.size == 1
        raise Error, "#{relation} has #{matches.size} rows for " \
                     "#{first.inspect}; a detail needs one"
      end

      row.merge(matches.first.drop(1).to_h)
    end

    def type(column, enum_relations)
      case column.type
      in Strata::Interval[low: 0, high: 1] then Flag.new
      in Strata::Interval[low:, high:, base:]
        Int.new(low:, high:, hex: base == :hex && low >= 0)
      in :integer then Int.new(low: nil, high: nil, hex: false)
      in :string | :symbol then Text.new
      in Strata::Domain[relation:] if enum_relations.include?(relation)
        Ref.new(enum: Name.of(relation))
      else
        raise Error, "column #{column.name} has type #{column.type.inspect}, " \
                     "which the generator does not render"
      end
    end

    # A symbol becomes its text. A Ref cell holds the first value of the
    # row it points to, as the model does; Gen.target finds the member.
    def cell(value, origin:)
      value.is_a?(Integer) ? value : Gen.plain(value.to_s, origin:)
    end

    def layouts(model)
      model.rows(:layout).map do |layout|
        fields = model.rows(:field, layout: layout.name).sort_by(&:offset)
        Layout.new(name: Name.of(layout.name), size: layout.bytes,
                   fields: fields.map { field(layout, _1) })
      end
    end

    def field(layout, field)
      origin = "field #{layout.name} #{field.name}"
      Field.new(name: Name.of(field.name), offset: field.offset,
                size: field.size, type: Gen.plain(field.type.to_s, origin:),
                meaning: Gen.plain(field.meaning, origin:))
    end

    def hex?(column) = (column.type in Strata::Interval[base: :hex])
  end

  # The member of the enumeration a Ref cell points into: the row whose
  # first column holds the cell's value.
  def self.target(tables, ref, value)
    enum = tables.enums.find { _1.name == ref.enum }
    member = enum.members.find { _1.cells.first.to_s == value.to_s }
    return member if member

    raise Error, "no #{ref.enum.snake} row has #{value.inspect} first"
  end
end
