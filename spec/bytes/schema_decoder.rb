# frozen_string_literal: true

# A decoder of the schema section written from spec/image's layout alone: the
# place and the width of every field and every id are read from the
# specification's facts, and no writer's code is shared. It gives an image's
# message descriptors as facts of spec/codec, one line each, under the names
# the compiler's dump gives them (compiler/test/codec_facts/table_facts.mli):
# run R of an entry's constructor K is R's entry's name with _cK, the element
# run of a vector its entry's with _e, and a shape app_hN by its first use.
#
# It is strict: a section that is not the one encoding of some descriptors
# raises Refused with the word it had reached.

class SchemaDecoder
  Refused = Class.new(StandardError)
  Section = Data.define(:schemas, :shapes, :constants)

  # model: spec/image's checked database.
  def initialize(model)
    @fields = model.rows(:word_field).group_by(&:word)
    @layouts = model.rows(:field).group_by(&:layout)
    @sizes = model.rows(:layout).to_h { [_1.name, _1.bytes] }
    @ids = %i[run_kind table_representation table_leaving table_alternative table_leaf shape_kind]
           .to_h { |relation| [relation, model.rows(relation).to_h { [_1.id, _1.name] }] }
    @uses = model.rows(:run_uses).group_by(&:kind).transform_values { |rows| rows.map(&:field) }
    @most = model.rows(:constant).find { _1.name == :max_descriptors }.value
    @bounds = model.rows(:bound).to_h { [_1.id, _1.n] }
  end

  # The facts of the app called name whose image holds these sections.
  def facts(name, section)
    @app = name
    @section = section
    @lines = []
    @at = 0
    @shape_names = {}
    return [] if section.schemas.empty?

    descriptors
    @lines
  end

  private

  def refuse(what)
    raise Refused, "before word #{@at}: #{what}"
  end

  def fact(line)
    @lines << "#{line}."
  end

  def number(bytes, offset, size)
    part = bytes.byteslice(offset, size)
    refuse("past the end") unless part && part.bytesize == size
    part.bytes.each_with_index.sum { |byte, i| byte << (8 * i) }
  end

  def record(bytes, base, layout)
    @layouts.fetch(layout).to_h { [_1.name, number(bytes, base + _1.offset, _1.size)] }
  end

  def split(word, value)
    @fields.fetch(word).to_h { [_1.name, (value >> _1.shift) & ((1 << _1.width) - 1)] }
  end

  def id(relation, value)
    @ids.fetch(relation).fetch(value) { refuse("#{value} is no #{relation}") }
  end

  # The next word of the table.
  def take
    refuse("the table ends inside an entry") if @at >= @stop
    @at += 1
    number(@section.schemas, 4 * (@at - 1), 4)
  end

  # The index of the next word in its table.
  def here = @at - @start

  def descriptors
    head = @sizes.fetch(:schema_head)
    size = @sizes.fetch(:message_descriptor)
    count = record(@section.schemas, 0, :schema_head).fetch(:descriptors)
    refuse("a count of descriptors out of range") unless count.between?(1, @most)
    words, rest = @section.schemas.bytesize.divmod(4)
    refuse("part of a word") unless rest.zero?
    records = Array.new(count) { record(@section.schemas, head + (_1 * size), :message_descriptor) }
    @at = (head + (count * size)) / 4
    stops = records.drop(1).map { _1.fetch(:table) } << words
    records.zip(stops).each_with_index { |(row, stop), n| descriptor("#{@app}_d#{n}", row, stop) }
  end

  def descriptor(name, row, stop)
    refuse("a table that does not start where the one before it ends") unless row.fetch(:table) == @at
    refuse("a table past the section") if stop > @section.schemas.bytesize / 4
    @start = @at
    @stop = stop
    fact("descriptor(id: :#{name}, app: :#{@app}, root: :#{name}_r, slots: #{row.fetch(:slots)})")
    fact("figures(descriptor: :#{name}, objects: #{row.fetch(:objects)}, words: #{row.fetch(:words)}, " \
         "smallest: #{row.fetch(:smallest)}, largest: #{row.fetch(:largest)})")
    ord = 0
    while @at < @stop
      refuse("an end mark in the root run") if entry("#{name}_r", ord, run_word)
      ord += 1
    end
  end

  # A word of a run as its kind and the fields it uses, every other zero.
  def run_word
    fields = split(:run_word, take)
    kind = id(:run_kind, fields.delete(:run_kind))
    unused = fields.except(*@uses.fetch(kind)).reject { |_, value| value.zero? }
    refuse("a #{kind} with #{unused.keys.join(', ')} not zero") unless unused.empty?
    [kind, fields]
  end

  # The entries of a run that owner's word opened, to its end mark, and the
  # mark's unused slots.
  def ended_run(name, owner, leaves)
    fact("end_mark(run: :#{name}, leaves: :#{leaves})")
    ord = 0
    loop do
      word = run_word
      mark = entry(name, ord, word)
      next ord += 1 unless mark

      refuse("a constructor's run without an entry") if ord.zero? && leaves != :element
      refuse("an end mark of another entry") unless mark.fetch(:names) == owner
      refuse("an end mark that leaves elsewhere") unless id(:table_leaving, mark.fetch(:leaves)) == leaves
      return mark.fetch(:unused_slots)
    end
  end

  # An entry of a run, or the fields of the end mark in its place.
  def entry(run, ord, word)
    kind, fields = word
    at = here - 1
    name = "#{run}_#{ord}"
    row = ->(type) { fact("entry(id: :#{name}, run: :#{run}, ord: #{ord}, type: :#{type})") }
    case kind
    when :end then return fields
    when :object then refuse("an object that no entry opens")
    when :leaf then row.call(id(:table_leaf, fields.fetch(:names)))
    when :vector
      row.call(:vector)
      vector(name, at)
    when :datatype
      row.call(:datatype)
      datatype(name, at, id(:table_representation, fields.fetch(:representation)))
    end
    refuse("an entry that ends elsewhere") unless kind == :leaf || fields.fetch(:names) == here
    nil
  end

  def object_shape
    kind, fields = run_word
    refuse("a run without its object") unless kind == :object
    shape(fields.fetch(:names))
  end

  def vector(name, at)
    fact("vector_shape(entry: :#{name}, shape: :#{object_shape})")
    fact("element_run(entry: :#{name}, run: :#{name}_e)")
    refuse("an element with unused slots") unless ended_run("#{name}_e", at, :element).zero?
  end

  def datatype(name, at, repr)
    size = split(:datatype_size, take)
    stated = size.fetch(:slots_or_null)
    layout = layout(repr, stated)
    alternatives = Array.new(size.fetch(:constructors)) { split(:alternative_word, take) }
    kinds = alternatives.map { id(:table_alternative, _1.fetch(:alternative_kind)) }
    refuse("a null constructor other than the null alternative") unless layout || stated == (kinds.index(:null) || -1) + 1
    layout ||= repr == :nullable || kinds.include?(:null) ? "n" : "r"
    fact("datatype_entry(entry: :#{name}, repr: :#{repr}, ctors: #{kinds.length}, layout: \"#{layout}\")")
    alternatives.zip(kinds).each_with_index do |(word, kind), ctor|
      unused = alternative("entry: :#{name}, ctor: #{ctor}", "#{name}_c#{ctor}", at, repr, kind, word.fetch(:operand))
      fact("alternative(entry: :#{name}, ctor: #{ctor}, unused: #{unused})")
    end
  end

  # The layout a flat datatype states; none for any other.
  def layout(repr, slots)
    return if repr != :flat

    refuse("a flat datatype without its tag") if slots.zero?
    bits = Array.new((slots + 31) / 32) { take }.each_with_index.sum { |word, i| word << (32 * i) }
    refuse("a reference past the slots") unless (bits >> slots).zero?
    letters(bits, slots, "n")
  end

  def letters(bits, slots, reference) = Array.new(slots) { bits[_1].zero? ? "s" : reference }.join

  ALLOWED = { flat: %i[empty run], nullable: %i[null run], boxed: %i[null singleton run] }.freeze

  # The facts of one alternative beside its row; its unused slots.
  def alternative(key, run, at, repr, kind, operand)
    refuse("a #{kind} alternative of a #{repr} datatype") unless ALLOWED.fetch(repr).include?(kind)
    case kind
    when :empty then return operand
    when :null
      refuse("a null with an operand") unless operand.zero?
      fact("null_alternative(#{key})")
    when :singleton then fact("singleton(#{key}, object: :#{singleton(operand)})")
    when :run
      refuse("a run that does not start where the one before it ends") unless operand == here
      fact("box(#{key}, shape: :#{object_shape})") if repr == :boxed
      fact("run_of(#{key}, run: :#{run})")
      unused = ended_run(run, at, repr == :boxed ? :object : :inline)
      refuse("unused slots of one reference") unless unused.zero? || repr == :flat
      return unused
    end
    0
  end

  def singleton(word)
    header = number(@section.constants, 4 * word, 4)
    shift = @bounds.fetch(:object_header_shape_shift)
    refuse("a singleton with a payload") unless (header & ((1 << shift) - 1)).zero?
    of = shape(header >> shift)
    name = "#{of}_only"
    line = "image_object(id: :#{name}, shape: :#{of})"
    fact(line) unless @lines.include?("#{line}.")
    name
  end

  # The name of the shape, stated from the shape section at its first use.
  def shape(number)
    @shape_names[number] ||= "#{@app}_h#{@shape_names.size}".tap { state_shape(_1, number) }
  end

  def state_shape(name, number)
    kind, form, names = shape_words(number)
    if kind == :vector
      _, form, names = shape_words(names.fetch(:link))
      fact("array_shape(id: :#{name}, kind: :vector, width: #{form.fetch(:width)}, " \
           "kinds: \"#{payload(form, names)}\")")
    else
      fact("shape(id: :#{name}, kind: :#{kind}, tag: #{names.fetch(:link)}, payload: \"#{payload(form, names)}\")")
    end
  end

  def shape_words(number)
    index = number - @bounds.fetch(:builtin_shapes)
    count = number(@section.shapes, 0, 4)
    refuse("shape #{number} is not in the image") unless index.between?(0, count - 1)
    base = @sizes.fetch(:shape_head) + (8 * index)
    form = split(:shape_form, number(@section.shapes, base, 4))
    [id(:shape_kind, form.fetch(:kind)), form, split(:shape_names, number(@section.shapes, base + 4, 4))]
  end

  def payload(form, names)
    slots = names.fetch(:slots)
    base = @sizes.fetch(:shape_head) + (8 * number(@section.shapes, 0, 4)) + (4 * form.fetch(:bitmap_index))
    bits = Array.new((slots + 31) / 32) { number(@section.shapes, base + (4 * _1), 4) << (32 * _1) }.sum
    letters(bits, slots, "r")
  end
end
