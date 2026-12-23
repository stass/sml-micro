# frozen_string_literal: true

# Codec tables as data, and their writer: the shape, constant and schema
# sections of an image that holds them. The place of every field comes from
# spec/image's facts. A run is an array of entries:
#
#   :u8                          a leaf, by its name
#   Vector[shape, run]           with the run of one element
#   Datatype[repr, layout, alternatives]
#                                the layout in the letters of spec/codec, or
#                                nil for a datatype that is not flat
#
# and an alternative is :null, Singleton[shape], Empty[unused] or
# Run[shape, run, unused], the shape nil unless the datatype is boxed.

module SchemaTables
  # link: a constructor's tag, a closure's function or a vector's array Shape;
  # width: that of a packed element, or 0; letters: s and r, a word each.
  Shape = Data.define(:kind, :link, :width, :letters)
  Vector = Data.define(:shape, :run)
  Datatype = Data.define(:repr, :layout, :alternatives)
  Singleton = Data.define(:shape)
  Empty = Data.define(:unused)
  Run = Data.define(:shape, :run, :unused)

  def self.constructor(tag, letters) = Shape.new(kind: :constructor, link: tag, width: 0, letters: letters.tr("n", "r"))

  def self.vector(width, letters)
    Shape.new(kind: :vector, link: Shape.new(kind: :array, link: 0, width:, letters:), width: 0, letters: "")
  end

  LETTERS = Hash.new("s").merge(u64: "ss", i64: "ss", real: "ss", pid: "ss", reply_to: "sss",
                                bytes: "rss", string: "rss").freeze

  # The slots of an entry and of a run, a reference that may be null as n.
  def self.letters(entry)
    case entry
    when Array then entry.map { letters(_1) }.join
    when Symbol then LETTERS[entry]
    when Vector then "r"
    when Datatype
      entry.layout || (entry.repr == :nullable || entry.alternatives.include?(:null) ? "n" : "r")
    end
  end

  # An image's sections being written.
  class Writer
    # model: spec/image's checked database.
    def initialize(model)
      @fields = model.rows(:word_field).group_by(&:word)
      @ids = %i[run_kind table_representation table_leaving table_alternative table_leaf shape_kind]
             .to_h { |relation| [relation, model.rows(relation).to_h { [_1.name, _1.id] }] }
      bounds = model.rows(:bound).to_h { [_1.id, _1.n] }
      @builtin = bounds.fetch(:builtin_shapes)
      @shift = bounds.fetch(:object_header_shape_shift)
      @shapes = []
      # A byte string of four bytes, whose last word reads as the header of an
      # object of the first shape of the table and starts none.
      string = model.rows(:builtin_shape).find { _1.name == :byte_string }.id
      @constants = [(string << @shift) | 2, 4, @builtin << @shift]
    end

    # The word past the constants' first object that starts none.
    INSIDE = 2

    # The shape's ID.
    def shape(shape)
      shape(shape.link) if shape.link.is_a?(Shape)
      @shapes << shape unless @shapes.include?(shape)
      @builtin + @shapes.index(shape)
    end

    # The shape of an ID, nil for a built-in one.
    def shape_of(id) = id >= @builtin ? @shapes[id - @builtin] : nil

    # The word of the constant section that starts a constructor's singleton.
    def singleton(shape)
      words = shape.letters.length
      header = (shape(shape) << @shift) | words
      at = (INSIDE + 1...@constants.length).find { @constants[_1] == header }
      at || @constants.length.tap { @constants.push(header, *[0] * words) }
    end

    def table(run)
      @words = []
      run.each { entry(_1) }
      @words
    end

    # The schema section of the tables with their figures: slots, objects,
    # words, smallest and largest.
    def schemas(tables, figures)
      at = 1 + (3 * tables.length)
      records = tables.zip(figures).flat_map do |table, (slots, objects, words, smallest, largest)|
        record = [at, slots | (objects << 8) | (words << 16), smallest | (largest << 16)]
        at += table.length
        record
      end
      [tables.length, *records, *tables.flatten]
    end

    def constants = @constants.pack("V*")

    def shapes
      bitmaps = []
      entries = @shapes.flat_map do |shape|
        index = shape.letters.empty? ? 0 : bitmaps.length
        bitmaps.concat(bits(shape.letters))
        link = shape.link.is_a?(Shape) ? shape(shape.link) : shape.link
        [word(:shape_form, kind: @ids[:shape_kind].fetch(shape.kind), width: shape.width, bitmap_index: index),
         word(:shape_names, slots: shape.letters.length, link:)]
      end
      [@shapes.length, *entries, *bitmaps].pack("V*")
    end

    private

    def word(name, **values)
      places = @fields.fetch(name).to_h { [_1.name, _1] }
      values.sum { |field, value| value << places.fetch(field).shift }
    end

    def bits(letters)
      letters.scan(/.{1,32}/).map { |part| part.chars.each_with_index.sum { |c, i| c == "s" ? 0 : 1 << i } }
    end

    def run_word(kind, names, **fields) = word(:run_word, run_kind: @ids[:run_kind].fetch(kind), names:, **fields)

    def entry(entry)
      at = @words.length
      case entry
      when Symbol then @words << run_word(:leaf, @ids[:table_leaf].fetch(entry))
      when Vector
        @words << 0
        payload(Run[entry.shape, entry.run, 0], at, :element)
        @words[at] = run_word(:vector, @words.length)
      when Datatype
        @words << 0
        datatype(entry, at)
        repr = @ids[:table_representation].fetch(entry.repr)
        @words[at] = run_word(:datatype, @words.length, representation: repr)
      end
    end

    def payload(run, at, leaves)
      @words << run_word(:object, shape(run.shape)) if run.shape
      run.run.each { entry(_1) }
      @words << run_word(:end, at, leaves: @ids[:table_leaving].fetch(leaves), unused_slots: run.unused)
    end

    def datatype(entry, at)
      layout = entry.layout.to_s
      slots_or_null = entry.repr == :flat ? layout.length : (entry.alternatives.index(:null) || -1) + 1
      @words << word(:datatype_size, constructors: entry.alternatives.length, slots_or_null:)
      @words.concat(bits(layout))
      from = @words.length
      @words.concat([0] * entry.alternatives.length)
      entry.alternatives.each_with_index do |alternative, i|
        kind, operand = alternative(alternative)
        @words[from + i] = word(:alternative_word, alternative_kind: @ids[:table_alternative].fetch(kind), operand:)
        payload(alternative, at, entry.repr == :boxed ? :object : :inline) if kind == :run
      end
    end

    def alternative(alternative)
      case alternative
      when :null then [:null, 0]
      when Empty then [:empty, alternative.unused]
      when Run then [:run, @words.length]
      when Singleton then [:singleton, singleton(alternative.shape)]
      end
    end
  end

  # The tables of a checked database of spec/codec, by the name of their
  # descriptor.
  class Reader
    def initialize(model)
      @entries = model.rows(:entry).group_by(&:run).transform_values { |rows| rows.sort_by(&:ord) }
      @rows = %i[datatype_entry vector_shape element_run].to_h { |r| [r, model.rows(r).to_h { [_1.entry, _1] }] }
      @by_ctor = %i[alternative run_of box singleton null_alternative]
                 .to_h { |r| [r, model.rows(r).to_h { [[_1.entry, _1.ctor], _1] }] }
      @shapes = model.rows(:shape).to_h { [_1.id, _1] }
      @arrays = model.rows(:array_shape).to_h { [_1.id, _1] }
      @roots = model.rows(:descriptor).to_h { [_1.id, _1.root] }
    end

    def tables = @roots.transform_values { run(_1) }

    private

    def run(name) = @entries.fetch(name, []).map { entry(_1) }

    def entry(row)
      case row.type
      when :vector
        shape = @arrays.fetch(@rows[:vector_shape].fetch(row.id).shape)
        Vector[SchemaTables.vector(shape.width, shape.kinds), run(@rows[:element_run].fetch(row.id).run)]
      when :datatype
        stated = @rows[:datatype_entry].fetch(row.id)
        Datatype[stated.repr, stated.repr == :flat ? stated.layout : nil,
                 Array.new(stated.ctors) { alternative(stated.repr, [row.id, _1]) }]
      else row.type
      end
    end

    def alternative(repr, key)
      unused = @by_ctor[:alternative].fetch(key).unused
      if (of = @by_ctor[:run_of][key])
        box = @by_ctor[:box][key]
        shape = box && SchemaTables.constructor(key.last, @shapes.fetch(box.shape).payload)
        Run[shape, run(of.run), unused]
      elsif repr == :flat then Empty[unused]
      elsif @by_ctor[:null_alternative][key] then :null
      else Singleton[SchemaTables.constructor(key.last, "")]
      end
    end
  end
end
