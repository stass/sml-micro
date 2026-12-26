# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "strata"

# The tables of spec/isa, spec/image, spec/trace, spec/codec, spec/sched, spec/run, spec/slot and spec/bluetooth, read from the checked Strata model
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
  # value of the enumeration's key column, or nil), one cell per column, and
  # whether the runtime runs it (EnumSource without_step).
  Member = Data.define(:name, :key, :cells, :runs)
  # An enumerated relation. key is the Column whose value a member encodes
  # (an opcode's number), or nil when members are only distinct.
  Enum = Data.define(:name, :key, :columns, :members)
  Constant = Data.define(:name, :value, :hex)
  # size is nil for the bytes a record carries, whose count the record
  # gives; max_carry is the most such bytes a layout's record holds, or nil
  # when it carries none. codes are the named values of an enumerated field
  # (Code), in the order of their values; empty for any other field.
  Code = Data.define(:name, :value)
  # octets: whether the field is bytes written in their order (a digest)
  # rather than an unsigned little-endian number.
  Field = Data.define(:name, :offset, :size, :type, :meaning, :codes, :octets)
  Layout = Data.define(:name, :size, :fields, :max_carry)
  # encoders: whether the renderers also write each layout's fields, which
  # a writer of ours needs (spec/trace), or only give their offsets and
  # sizes to readers. text: the TextKinds of a specification with a text
  # form (spec/trace), by kind code; empty for the others.
  Tables = Data.define(:spec, :path, :constants, :enums, :layouts, :encoders, :text)
  # A field of a line of the text form (spec/trace, text_field): its text
  # name, whether it is the header's (else its kind's payload's), the Field
  # it spells there, the most bytes it carries (nil for a field of fixed
  # size), and the Name of its value_form.
  TextField = Data.define(:name, :header, :field, :max_carry, :form)
  # The fields a line of one kind writes, in the line's order.
  TextKind = Data.define(:kind, :fields)

  # Where a specification's tables are. path: its file; uses: files of
  # facts it shares with another specification, which its program loads
  # before path; constants: a relation of (name, value) rows, or several;
  # texts: one whose values are strings, for a specification read in C
  # alone; enums: relations whose rows become an enumeration, named by the `name` column
  # and encoded by the `key` column, and, with of_layouts, whose members name
  # layouts; layouts: the shape of the spec's `layout` and `field` relations,
  # :sized (each layout states its bytes and each field its offset and size),
  # :indexed (fields are numbered and typed, and the spec derives `offset`,
  # `fixed_bytes`, `carry` and `max_carry`, and names the codes of an
  # enumerated field in `enum_value`, as spec/trace does), or false.
  # encoders: whether C of ours writes the layouts, as it does those of
  # spec/trace and spec/slot, while those of spec/image are only read in C.
  # sets: columns the members gain from other relations (SetColumn);
  # joins: columns they gain from a relation of one row per member
  # (JoinColumn).
  # without_step: a relation that names the members the runtime does not run
  # yet, which its own table leaves out.
  EnumSource = Data.define(:relation, :name, :key, :of_layouts, :sets, :joins, :without_step) do
    def initialize(relation:, name:, key: nil, of_layouts: false, sets: [], joins: [], without_step: nil)
      super
    end
  end
  # A column named after relation whose cell, for each member of an
  # enumeration, is the column value of relation's one row that names the
  # member in its column member, of the type that value's declaration
  # gives. So a fact the spec states once per opcode in a relation of its
  # own (spec/isa `balance_effect`) is a column of the opcode's row.
  JoinColumn = Data.define(:relation, :member, :value)
  # A column named after relation whose cell, for each member of an
  # enumeration, is a set as a bit mask: bit n is set when a row of
  # relation names the member in its column member and, in its column
  # element, a row of the relation of whose id is n. So each accepted shape
  # kind of an opcode (spec/isa `accepts`) is one bit, at the kind's number
  # in a shape entry (spec/layout `shape_kind`), which a reader tests
  # without a list of its own.
  SetColumn = Data.define(:relation, :member, :element, :of)
  # section: the name of the one section of path ("# @section name" to
  # "# @end name") that holds every table, read alone because the rest of
  # the file is checked only with a configuration (spec/sched's cases), or
  # nil for the whole file. languages: the renderers whose output has a
  # consumer; spec/sched has none in OCaml, so it renders no OCaml module.
  Source = Data.define(:spec, :path, :uses, :constants, :texts, :enums, :layouts, :section,
                       :languages, :encoders) do
    def initialize(spec:, path:, uses:, constants:, enums:, layouts:, texts: nil, section: nil,
                   languages: %w[c ocaml], encoders: layouts == :indexed)
      super
    end

    # The Strata program of the specification in the tree at root: its
    # uses, then the file at path (or its section), or text read in place
    # of that file.
    def program(root, text: nil)
      text ||= section_text(root) if section
      files = [*uses, *(path unless text)].map { File.join(root, _1) }
      text ? Strata.program(files:, text:, name: path) : Strata.program(files:)
    end

    private

    def section_text(root)
      File.read(File.join(root, path))[/^# @section #{section}\n.*?^# @end #{section}\n/m] or
        raise Error, "#{path} has no section #{section}"
    end
  end

  CODE_UNIT = "spec/isa/code_unit.dl"
  OBJECT = "spec/layout/object.dl"
  ENTRY = "spec/image/entry.dl"
  POLICY = "spec/budget/policy.dl"

  SOURCES = [
    Source.new(
      spec: :isa, path: "spec/isa/isa.dl", uses: [CODE_UNIT, OBJECT],
      constants: :constant,
      enums: [EnumSource.new(relation: :operand_field, name: :name),
              EnumSource.new(relation: :window_field, name: :name),
              EnumSource.new(relation: :trailing, name: :name),
              EnumSource.new(relation: :operand, name: :name),
              EnumSource.new(relation: :flow, name: :name),
              EnumSource.new(relation: :pricing, name: :name),
              EnumSource.new(relation: :balance_action, name: :name),
              EnumSource.new(relation: :element_form, name: :name),
              EnumSource.new(relation: :opcode, name: :mnemonic, key: :number,
                             sets: [SetColumn.new(relation: :accepts,
                                                  member: :mnemonic,
                                                  element: :kind,
                                                  of: :shape_kind)],
                             joins: [JoinColumn.new(relation: :length,
                                                    member: :mnemonic,
                                                    value: :bytes),
                                     JoinColumn.new(relation: :balance_effect,
                                                    member: :mnemonic,
                                                    value: :effect),
                                     JoinColumn.new(relation: :stated_element,
                                                    member: :mnemonic,
                                                    value: :form),
                                     JoinColumn.new(relation: :in_loop,
                                                    member: :mnemonic,
                                                    value: :holds)],
                             without_step: :without_step),
              EnumSource.new(relation: :send_outcome, name: :name, key: :number),
              EnumSource.new(relation: :append_outcome, name: :name, key: :number),
              EnumSource.new(relation: :origin_kind, name: :name, key: :number),
              EnumSource.new(relation: :reason, name: :name, key: :rank),
              EnumSource.new(relation: :verifier_rule, name: :name),
              EnumSource.new(relation: :class_rule, name: :name, key: :rank),
              EnumSource.new(relation: :fault, name: :name, key: :number),
              EnumSource.new(relation: :result, name: :name),
              EnumSource.new(relation: :status, name: :name),
              EnumSource.new(relation: :role, name: :name)],
      layouts: false
    ),
    Source.new(
      spec: :image, path: "spec/image/image.dl", uses: [CODE_UNIT, OBJECT, ENTRY],
      constants: :constant,
      enums: [EnumSource.new(relation: :section_kind, name: :name, key: :id),
              EnumSource.new(relation: :word, name: :name),
              EnumSource.new(relation: :word_field, name: :name),
              EnumSource.new(relation: :place, name: :name),
              EnumSource.new(relation: :form_rule, name: :name, key: :rank),
              EnumSource.new(relation: :description, name: :name),
              EnumSource.new(relation: :shape_kind, name: :name, key: :id),
              EnumSource.new(relation: :builtin_shape, name: :name, key: :id),
              EnumSource.new(relation: :kind_fields, name: :kind, key: :id),
              EnumSource.new(relation: :shape_rule, name: :name, key: :rank),
              EnumSource.new(relation: :checker, name: :name),
              EnumSource.new(relation: :constant_rule, name: :name, key: :rank),
              EnumSource.new(relation: :root_map_rule, name: :name, key: :rank),
              EnumSource.new(relation: :process_memory, name: :name, key: :id),
              EnumSource.new(relation: :fault_policy, name: :name, key: :id),
              EnumSource.new(relation: :device_form, name: :name, key: :id),
              EnumSource.new(relation: :exit_policy, name: :name, key: :id),
              EnumSource.new(relation: :debug_source, name: :name, key: :id),
              EnumSource.new(relation: :quota_rule, name: :name, key: :rank),
              EnumSource.new(relation: :endpoint_rule, name: :name, key: :rank),
              EnumSource.new(relation: :run_kind, name: :name, key: :id),
              EnumSource.new(relation: :run_fields, name: :kind, key: :id),
              EnumSource.new(relation: :table_representation, name: :name, key: :id),
              EnumSource.new(relation: :table_leaving, name: :name, key: :id),
              EnumSource.new(relation: :table_alternative, name: :name, key: :id),
              EnumSource.new(relation: :table_leaf, name: :name, key: :id),
              EnumSource.new(relation: :schema_rule, name: :name, key: :rank)],
      layouts: :sized
    ),
    Source.new(
      spec: :trace, path: "spec/trace/trace.dl", uses: [POLICY, ENTRY],
      constants: :constant,
      enums: [EnumSource.new(relation: :role, name: :name),
              EnumSource.new(relation: :kind, name: :name, key: :code,
                             of_layouts: true),
              EnumSource.new(relation: :refusal_rule, name: :name, key: :rank),
              EnumSource.new(relation: :policy_list_name, name: :id, key: :code),
              EnumSource.new(relation: :value_form, name: :name),
              EnumSource.new(relation: :text_mark, name: :name, key: :code)],
      layouts: :indexed
    ),
    # The codec's leaves and bounds: the compiler's sendable check and the
    # admission of a schema section read them.
    Source.new(
      spec: :codec, path: "spec/codec/codec.dl", uses: [],
      constants: :constant,
      enums: [EnumSource.new(relation: :extension, name: :id),
              EnumSource.new(relation: :leaf, name: :id)],
      layouts: false
    ),
    Source.new(
      spec: :sched, path: "spec/sched/sched.dl", uses: [], section: "figures",
      languages: %w[c],
      constants: :constant,
      enums: [EnumSource.new(relation: :collector_step, name: :phase)],
      layouts: false
    ),
    # The board runs' console lines: the port's C writes and reads them;
    # the runner's Ruby reads the model itself (tools/board/run_format.rb).
    Source.new(
      spec: :run, path: "spec/run/run.dl", uses: [], languages: %w[c],
      constants: :constant,
      enums: [EnumSource.new(relation: :direction, name: :name),
              EnumSource.new(relation: :place, name: :name),
              EnumSource.new(relation: :form, name: :name),
              EnumSource.new(relation: :line_kind, name: :name),
              EnumSource.new(relation: :line_field, name: :id),
              EnumSource.new(relation: :checksum, name: :kind),
              EnumSource.new(relation: :result, name: :name),
              EnumSource.new(relation: :refusal, name: :name)],
      layouts: false
    ),
    # The figures that a build writes for what a project file leaves out: the
    # compiler writes them, and a test of the runtime counts what they reserve.
    Source.new(
      spec: :budget, path: "spec/budget/budget.dl", uses: [], section: "defaults",
      constants: :class_default, enums: [], layouts: false
    ),
    # The app slot: the ready-made firmware reads its header and writes the
    # report's lines; smlm writes the header and reads the lines. With it the
    # loader over a serial port: its lines, and the mark that brings a start
    # into it.
    Source.new(
      spec: :slot, path: "spec/slot/loader.dl", uses: ["spec/slot/slot.dl"], languages: %w[c],
      constants: %i[constant loader_constant loader_bound], texts: :text_constant,
      enums: [EnumSource.new(relation: :slot_state, name: :name),
              EnumSource.new(relation: :app_state, name: :name),
              EnumSource.new(relation: :process_state, name: :name),
              EnumSource.new(relation: :alphabet, name: :name),
              EnumSource.new(relation: :form, name: :name),
              EnumSource.new(relation: :line_kind, name: :name),
              EnumSource.new(relation: :line_field, name: :id),
              EnumSource.new(relation: :line_order, name: :id),
              EnumSource.new(relation: :side, name: :name),
              EnumSource.new(relation: :loader_alphabet, name: :name),
              EnumSource.new(relation: :shape, name: :name),
              EnumSource.new(relation: :loader_line, name: :name),
              EnumSource.new(relation: :field_name, name: :name),
              EnumSource.new(relation: :loader_line_field, name: :id),
              EnumSource.new(relation: :brought_by, name: :name),
              EnumSource.new(relation: :refusal, name: :name),
              EnumSource.new(relation: :mark_kind, name: :name, key: :value),
              EnumSource.new(relation: :reset_reason, name: :name),
              EnumSource.new(relation: :start_mode, name: :name)],
      layouts: :sized, encoders: true
    ),
    # Bluetooth for programs: the compiler lays out a project file's lines and
    # judges them, the board's check judges an image's bindings, and the
    # radio's driver makes the packets and the table and answers a phone.
    Source.new(
      spec: :bluetooth, path: "spec/bluetooth/bluetooth.dl", uses: [],
      constants: :constant, texts: :text_constant,
      enums: [EnumSource.new(relation: :kept, name: :name),
              EnumSource.new(relation: :right, name: :name),
              EnumSource.new(relation: :packet, name: :name),
              EnumSource.new(relation: :packet_field, name: :name),
              EnumSource.new(relation: :sort, name: :name),
              EnumSource.new(relation: :check_rule, name: :name, key: :number),
              EnumSource.new(relation: :row_kind, name: :name),
              EnumSource.new(relation: :answer, name: :name)],
      layouts: false
    )
  ].freeze

  module Reader
    module_function

    # The tables of source, from program (Strata.program of its file). A
    # specification with findings raises Strata::Rejected.
    def read(source, program)
      model = program.database.check!
      enum_relations = source.enums.map(&:relation)
      layouts = case source.layouts
                in :sized then layouts(model)
                in :indexed then indexed_layouts(model)
                in false then []
                end
      Tables.new(
        spec: Name.of(source.spec), path: source.path,
        constants: constants(source, program, model) + texts(source, model),
        enums: source.enums.map { enum(_1, program, model, enum_relations) },
        layouts:, encoders: source.encoders,
        text: source.layouts == :indexed ? text_kinds(model, layouts) : []
      )
    end

    # The fields each kind's line writes (text_field), each found among the
    # layouts' Fields, so its offset and size are the ones its layout gives.
    def text_kinds(model, layouts)
      by_name = layouts.to_h { [_1.name, _1] }
      kinds = model.rows(:text_field).group_by(&:kind)
      kinds.sort_by { |kind, _| model.rows(:kind, name: kind).first.code }.map do |kind, rows|
        TextKind.new(kind: Name.of(kind), fields: rows.sort_by(&:position).map { text_field(model, by_name, _1) })
      end
    end

    def text_field(model, by_name, row)
      layout = by_name.fetch(Name.of(row.layout))
      field = layout.fields.find { _1.name == Name.of(row.field) }
      form = model.rows(:field_form, layout: row.layout, field: row.field).first.form
      TextField.new(name: Gen.plain(row.name.to_s, origin: "text_field #{row.kind} #{row.name}"),
                    header: row.layout == :header, field:,
                    max_carry: field.size ? nil : layout.max_carry, form: Name.of(form))
    end

    def texts(source, model)
      return [] unless source.texts

      model.rows(source.texts).map { Constant.new(name: Name.of(_1.name), value: Gen.plain(_1.value, origin: _1.name.to_s), hex: false) }
    end

    def constants(source, program, model)
      Array(source.constants).flat_map do |relation|
        hex = hex?(program[relation].find_column(:value))
        model.rows(relation).map { Constant.new(name: Name.of(_1.name), value: _1.value, hex:) }
      end
    end

    def enum(source, program, model, enum_relations)
      declared = program[source.relation].columns
      names = declared.map(&:name)
      columns = declared.map do |column|
        Column.new(name: Name.of(column.name),
                   type: type(column, enum_relations, key: column.name == source.key))
      end
      rows = model.rows(source.relation).map(&:to_h)
      rows = rows.sort_by { _1.fetch(source.key) } if source.key
      if source.of_layouts
        columns += LAYOUT_COLUMNS
        rows = rows.map { _1.merge(layout_cells(model, _1.fetch(source.name))) }
      end
      source.sets.each do |set|
        columns += [set_column(set, program)]
        rows = rows.map do |row|
          row.merge(set.relation => set_mask(set, model, row.fetch(source.name)))
        end
      end
      source.joins.each do |join|
        declared_value = program[join.relation].find_column(join.value)
        columns += [Column.new(name: Name.of(join.relation),
                               type: type(declared_value, enum_relations))]
        rows = rows.map do |row|
          row.merge(join.relation => join_cell(join, model, row.fetch(source.name)))
        end
      end
      stepless = source.without_step ? model.rows(source.without_step).map { _1.to_h.values.first } : []
      members = rows.map do |row|
        origin = "#{source.relation} #{row}"
        Member.new(name: Name.of(row.fetch(source.name)),
                   key: source.key && row.fetch(source.key),
                   runs: !stepless.include?(row.fetch(source.name)),
                   cells: row.values.map { cell(_1, origin:) })
      end
      key = source.key && columns[names.index(source.key)]
      Enum.new(name: Name.of(source.relation), key:, columns:, members:)
    end

    # The columns an enumeration whose members name layouts gains: the
    # layout's fixed bytes and whether its record carries bytes after them.
    LAYOUT_COLUMNS = [
      Column.new(name: Name.of(:fixed_bytes), type: Int.new(low: 0, high: 65_535, hex: false)),
      Column.new(name: Name.of(:carries), type: Flag.new)
    ].freeze

    def layout_cells(model, layout)
      { fixed_bytes: model.rows(:fixed_bytes, layout:).first.bytes,
        carries: model.rows(:carry, layout:).none? ? 0 : 1 }
    end

    # The value of the one row of join's relation that names member: a
    # spec stating none or two for a member gives no cell.
    def join_cell(join, model, member)
      found = model.rows(join.relation, join.member => member)
      raise Error, "#{join.relation} has #{found.size} rows for #{member}, not one" unless found.size == 1

      found.first.to_h.fetch(join.value)
    end

    # A set column's type: a mask with a bit for every id that the
    # declaration of the id column of `of` allows.
    def set_column(set, program)
      id = program[set.of].find_column(:id).type
      unless (id in Strata::Interval[low: 0, high: 0..63])
        raise Error, "#{set.of} id has type #{id.inspect}, which gives no " \
                     "bit of a mask"
      end

      Column.new(name: Name.of(set.relation),
                 type: Int.new(low: 0, high: 2**(id.high + 1) - 1, hex: true))
    end

    # The element's row of `of` is the one whose first column holds it, as
    # for a Ref cell (Gen.target).
    def set_mask(set, model, member)
      first = model.rows(set.of).first&.to_h&.keys&.first
      model.rows(set.relation, set.member => member).sum do |row|
        element = row.to_h.fetch(set.element)
        1 << model.rows(set.of, first => element).first.id
      end
    end

    # A key numbers the members, so one of only two numbers is no flag.
    def type(column, enum_relations, key: false)
      case column.type
      in Strata::Interval[low: 0, high: 1] unless key then Flag.new
      in Strata::Interval[low:, high:, base:]
        Int.new(low:, high:, hex: base == :hex && low >= 0)
      in :integer then Int.new(low: nil, high: nil, hex: false)
      in :string | :symbol then Text.new
      in Strata::Domain[relation:] if enum_relations.include?(relation)
        Ref.new(enum: Name.of(relation))
      # A reference into a relation that is no enumeration here, such as a
      # kind's layout, is its name.
      in Strata::Domain then Text.new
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
                   fields: fields.map { field(layout, _1) }, max_carry: nil)
      end
    end

    # Layouts whose fields are numbered, with their offsets and sizes from
    # the spec's derivation.
    def indexed_layouts(model)
      model.rows(:layout).map do |layout|
        name = layout.name
        fields = model.rows(:field, layout: name).sort_by(&:index).map do |f|
          offset = model.rows(:offset, layout: name, index: f.index).first.offset
          size = f.type == :bytes ? nil : model.rows(:width, type: f.type).first.bytes
          origin = "field #{name} #{f.name}"
          Field.new(name: Name.of(f.name), offset:, size:,
                    type: Gen.plain(f.type.to_s, origin:),
                    meaning: Gen.plain(f.meaning, origin:),
                    codes: codes(model, name, f.name),
                    octets: model.rows(:octets, type: f.type).any?)
        end
        Layout.new(name: Name.of(name),
                   size: model.rows(:fixed_bytes, layout: name).first.bytes,
                   fields:, max_carry: model.rows(:max_carry, layout: name).first&.bytes)
      end
    end

    # The named codes of one field of an :indexed layout, by value.
    def codes(model, layout, field)
      model.rows(:enum_value, layout:, field:).sort_by(&:code).map do
        Code.new(name: Name.of(_1.name), value: _1.code)
      end
    end

    # A field of more bytes than the widest number has is bytes in their order.
    def field(layout, field)
      origin = "field #{layout.name} #{field.name}"
      Field.new(name: Name.of(field.name), offset: field.offset,
                size: field.size, type: Gen.plain(field.type.to_s, origin:),
                meaning: Gen.plain(field.meaning, origin:), codes: [], octets: field.size > 8)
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
