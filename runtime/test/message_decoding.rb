# frozen_string_literal: true

# Holds the decoder (message_decode.c) to spec/codec's samples and to a decoder
# of its own, on the encodings of values of types made at random, and on the
# short ones cut at each byte and with each byte changed.
#
#   ruby -I tools/strata/lib runtime/test/message_decoding.rb VERDICTS [TYPES [SEED]]
#   ruby -I tools/strata/lib runtime/test/message_decoding.rb --seeds DIR
#
# VERDICTS is the built record_verdicts; --seeds writes the frames of a run as
# the corpus of a fuzzing engine.

require_relative "message_encoding"

# A record decoded from the widths of its parts alone, into the slots of the
# message and its objects in the order they are met. A word is a number, a Made
# object by its place or the Constant of a shape.
class RecordReader
  include SchemaTables

  Made = Data.define(:place)
  Constant = Data.define(:shape)
  # words with the count word, of a counted object; boxed: a constructor's.
  Thing = Data.define(:shape, :words, :boxed)
  SIGNED = %i[i8 i16].freeze

  attr_reader :objects, :read, :slots

  def initialize(record)
    @record = record
    @read = 0
    @objects = []
  end

  # Whether the record decodes. read is then its bytes, and otherwise those of
  # the parts before the one that does not.
  def decode(run)
    catch(:refused) do
      @slots = run(run)
      @read == @record.bytesize
    end
  end

  def words = @objects.sum { 1 + _1.words.length }

  private

  def refuse = throw(:refused, false)

  def take(bytes)
    refuse if @read + bytes > @record.bytesize
    @record.byteslice(@read, bytes).tap { @read += bytes }
  end

  def number(bytes) = take(bytes).ljust(4, "\0").unpack1("V")
  def count = number(4).tap { refuse if _1 >= 1 << 31 }
  def run(run) = run.flat_map { entry(_1) }

  def make(shape, boxed: false)
    place = @objects.length
    @objects << nil
    @objects[place] = Thing.new(shape:, words: yield, boxed:)
    [Made[place]]
  end

  def counted(length, bytes) = [length, *bytes.ljust((bytes.bytesize + 3) / 4 * 4, "\0").unpack("V*")]

  def entry(entry)
    case entry
    when :bytes, :string
      length = count
      make(:byte_string) { counted(length, take(length)) } + [0, 8 * length]
    when Symbol then leaf(entry, MessageEncoder::BYTES.fetch(entry))
    when Vector then vector(entry, count)
    when Datatype then datatype(entry)
    end
  end

  def leaf(type, bytes)
    return take(bytes).unpack("V*") if bytes >= 4

    value = number(bytes)
    [SIGNED.include?(type) && value[(8 * bytes) - 1] == 1 ? value + (1 << 32) - (1 << (8 * bytes)) : value]
  end

  def vector(entry, length)
    width = entry.shape.link.width
    make(entry.shape) do
      if width.positive? then counted(length, take(width * length))
      else
        # An element takes a byte at least, so more elements than bytes end
        # with the record.
        Array.new([length, @record.bytesize + 1].min) { run(entry.run) }.flatten
      end
    end
  end

  def datatype(entry)
    constructors = entry.alternatives.length
    number = constructors == 1 ? 0 : number(constructors > 256 ? 2 : 1)
    refuse if number >= constructors
    alternative = entry.alternatives[number]
    if entry.repr == :flat
      run = alternative.is_a?(Run) ? run(alternative.run) : []
      return [number, *run, *[0] * alternative.unused]
    end
    case alternative
    when :null then [0]
    when Singleton then [Constant[alternative.shape]]
    else entry.repr == :nullable ? run(alternative.run) : make(alternative.shape, boxed: true) { run(alternative.run) }
    end
  end
end

class MessageDecoding < MessageEncoding
  CASES = MessageEncoding::CASES
  VALUES = 6
  # The words of the table that one visit reads, and those of the figures and
  # of the table's start and end.
  LOADS_PER_VISIT = 3
  LOADS_PER_WALK = 3
  # A record short enough to be cut and changed at every byte.
  SHORT = 24
  CHANGES = [0x01, 0x40, 0x80, 0xFF].freeze

  # Types that few made at random reach: a count whose words wrap a slot's
  # range, and an object that is opened in one that is open, three deep.
  PAIR = %i[pid pid].freeze
  DEEP = SchemaAdmission.boxed(SchemaAdmission.box(0, [
    :bytes, SchemaAdmission.boxed(SchemaAdmission.box(0, [:u8, SchemaAdmission.boxed(SchemaAdmission.box(0, %i[bytes i16])), :i8]), :null), :i8
  ]), SchemaAdmission.box(1, [:u32]))
  CHOSEN = [
    *MessageEncoding::CHOSEN,
    [Vector[SchemaTables.vector(0, "ssss"), PAIR]],
    [DEEP, :i8]
  ].freeze

  # Flat datatypes of 100 slots, of which a constructor uses one or two.
  WIDE_EMPTY = SchemaAdmission.flat("s" * 100, Empty[99], Empty[99])
  WIDE_INLINE = SchemaAdmission.flat("s" * 100, Empty[99], SchemaAdmission.inline([:u8], 98))

  # Types whose largest message fills their figures, each with its limit,
  # that message and the units of work of its decode, counted by hand.
  LARGEST = {
    "bytes" => [[:bytes], 41, [37].pack("V") + ("\xA5" * 37), 4],
    "elements" => [[Vector[SchemaTables.vector(0, "ssss"), PAIR]], 52, [3].pack("V") + ("\x5A" * 48), 13],
    "narrow elements in slots" => [[Vector[SchemaTables.vector(0, "s"), [:u8]]], 64, [60].pack("V") + ("\x80" * 60), 20],
    "more tags than a step takes" =>
      [[Vector[SchemaTables.vector(0, "s"), [SchemaAdmission.flat("s", *[Empty[0]] * 2)]]], 128, [124].pack("V") + ("\x01\x00" * 62), 36],
    "a box of unused slots" => [[SchemaAdmission.boxed(SchemaAdmission.box(0, [WIDE_EMPTY]), :null)], 2, "\x00\x01", 19],
    "a box of slots after a payload" => [[SchemaAdmission.boxed(SchemaAdmission.box(0, [WIDE_INLINE]), :null)], 3, "\x00\x01\x07", 21],
    "signed numbers beside a tag" =>
      [[Vector[SchemaTables.vector(0, "sss"), [:i8, SchemaAdmission.flat("s", *[Empty[0]] * 2), :i16]]], 24,
       [5].pack("V") + ([-2, 1, -3].pack("cCs<") * 5), 14],
    "boxes" => [[DEEP], 54, [0, 33].pack("CV") + ("t" * 33) + [0, 7, 6].pack("CCV") + "string" + [-2, -3, -4].pack("s<cc"), 27]
  }.freeze

  # Records longer than the limit that a decoder must refuse for the room alone,
  # each with the type of a largest one: a word more than the room, and a count
  # whose words are few in 32 bits, with more elements than the room has.
  PAST_ROOM = {
    "bytes" => [41].pack("V") + ("\xA5".b * 41),
    "elements" => [0x40000001].pack("V") + ("\x5A" * 64)
  }.freeze

  # reader: the reader whose value the decoder must give, nil if refused;
  # units: those of the decode of a value that fills the figures, or nil; type:
  # that of the record.
  Record = Data.define(:name, :type, :wire, :reader, :units, :frame, :space)

  def run(types, seed)
    wanted = records(types, seed)
    wanted.zip(lines(wanted)) { |w, line| compare(w, line) }
    tally = wanted.map { _1.reader ? "decoded" : "refused" }.tally.map { |outcome, n| "#{n} #{outcome}" }.join(", ")
    puts "message_decoding: #{wanted.length} records: #{tally}"
    @failures.zero?
  end

  def write_seeds(dir)
    records(10, 1).each_with_index { |w, i| File.binwrite(File.join(dir, format("%05d", i)), w.frame) if (i % 9).zero? }
  end

  private

  def records(types, seed)
    @random = Random.new(seed)
    whole = samples + largest + encodings(types, seed)
    whole + whole.select { _1.wire.bytesize <= SHORT }.uniq { [_1.type, _1.wire] }.flat_map { changed(_1) }
  end

  def record(name, type, wire, units: nil)
    memory = memory(type)
    writer = memory.writer
    # Half the types are the second of their image, after a byte's.
    number = @random.rand(2)
    tables = [type.run, [:u8]].map { writer.table(_1) }.rotate(number)
    words = writer.schemas(tables, [type.figures, [1, 0, 0, 1, 1]].rotate(number))
    # An object under a shape of the message's own slots holds the value.
    letters = SchemaTables.letters(type.run)
    holder = letters.empty? ? 0 : writer.shape(SchemaTables.constructor(0, letters))
    image = SchemaAdmission::Sample.new(limit: type.limit, shapes: writer.shapes, constants: writer.constants, words:).frame
    space = @random.rand(2)
    reader = RecordReader.new(wire)
    Record.new(name:, type:, wire:, units:, space:, reader: (reader if reader.decode(type.run)),
               frame: [image.bytesize].pack("v") + image + [space + (2 * number), @random.rand(wire.bytesize + 2) & 255, holder].pack("CCv") + wire)
  end

  # A record that a byte more, a byte less or another byte makes.
  def changed(record)
    wire = record.wire
    cut = Array.new(wire.bytesize) { |n| ["cut to #{n}", wire.byteslice(0, n)] }
    other = wire.bytes.each_with_index.flat_map do |byte, i|
      CHANGES.map { |bits| ["byte #{i} ^ #{bits}", wire.dup.tap { _1.setbyte(i, byte ^ bits) }] }
    end
    [*cut, *other, ["a byte more", wire + "\0"]].map { |how, bytes| record("#{record.name}, #{how}", record.type, bytes) }
  end

  def largest
    types(LARGEST.values.map(&:first), LARGEST.values.map { _2 }).zip(LARGEST).flat_map do |type, (name, (_, limit, wire, units))|
      raise "#{name}: not the limit's bytes" unless wire.bytesize == limit

      past = PAST_ROOM[name]
      [record("the largest of #{name}", type, wire.b, units:),
       *(record("#{name} past the room", type, past.b).with(reader: nil) if past)]
    end
  end

  def encodings(count, seed)
    hostile = SchemaAdmission::Hostile.new(seed)
    runs = CHOSEN + Array.new(count) { hostile.table(3) }
    types(runs, runs.map { [200, 24, 64].sample(random: @random) }).each_with_index.flat_map do |type, t|
      Array.new(VALUES) do |v|
        memory = memory(type)
        encoder = MessageEncoder.new(memory, type.limit)
        next unless encoder.encode(type.run, MessageValues.new(@random, memory).slots(type.run)) == :sized

        record("type #{t} value #{v} of seed #{seed}", type, encoder.wire)
      end.compact
    end
  end

  # Every sample of the specification, the reader held to what it states.
  def samples
    sample_rows.map do |db, row, type|
      wire = [row.wire].pack("H*")
      record("sample #{row.id}", type, wire).tap { hold(db, row, _1.reader) }
    end
  end

  def hold(db, row, reader)
    slots = db.rows(:decoded).find { _1.sample == row.id }&.slots
    objects = db.rows(:decoded_object).select { _1.sample == row.id }.sort_by(&:ord).map(&:words)
    text = ->(words) { words.map { spelled(_1) }.join(" ") }
    return if row.outcome == :decodes ? reader && text.(reader.slots) == slots && reader.objects.map { text.(_1.words) } == objects : reader.nil?

    raise "sample #{row.id}: the reader of this test differs from spec/codec"
  end

  def spelled(word)
    case word
    when RecordReader::Made then format("@%07d", word.place)
    when RecordReader::Constant then format("^%07d", word.shape.link)
    else format("%08x", word)
    end
  end

  def compare(wanted, line)
    head, *values = line.split(" | ")
    outcome, room, loads, copied, closed, units = head.split
    differs = difference(wanted, outcome, values, copied.to_i, closed.to_i) ||
              ("fills #{wanted.reader.words} of #{room}" if wanted.units && wanted.reader.words != room.to_i) ||
              ("does #{units} units of work" if wanted.units && wanted.units != units.to_i) ||
              ("reads #{loads} words" if loads.to_i > most_loads(wanted))
    return unless differs

    @failures += 1
    puts "#{wanted.name} (#{wanted.wire.unpack1("H*")}): #{differs}", "  #{line}" if @failures <= 40
  end

  # Of a refused record, every byte and the objects of the type may be paid.
  def most_loads(wanted)
    objects = wanted.reader ? wanted.reader.objects.length : wanted.type.figures[1]
    LOADS_PER_WALK + (LOADS_PER_VISIT * (1 + (VISITS_PER_BYTE * wanted.wire.bytesize) + (VISITS_PER_OBJECT * objects)))
  end

  def difference(wanted, outcome, values, copied, closed)
    return ("wanted a refusal" unless outcome == "bad_record") unless wanted.reader
    return "wanted a value" unless outcome == "decoded"
    return "copied #{copied} bytes" unless copied == wanted.wire.bytesize
    return "closed #{closed} objects" unless closed == wanted.reader.objects.count(&:boxed)
    return "the value was not held" unless values.length == 2 || wanted.reader.slots.empty?

    values.filter_map { Value.new(wanted, _1).difference }.first
  end

  # A value as record_verdicts prints it, held to what the reader made.
  class Value
    include SchemaTables

    BYTE_STRING = SchemaAdmission::IMAGE.rows(:builtin_shape).to_h { [_1.name, _1.id] }.fetch(:byte_string)
    SHAPE_SHIFT = SchemaAdmission::IMAGE.rows(:bound).to_h { [_1.id, _1.n] }.fetch(:object_header_shape_shift)

    def initialize(wanted, text)
      slots, words = text.split(":").map(&:split)
      @wanted = wanted
      @at = slots.shift.to_i
      @slots = slots.map(&:hex)
      @words = words.to_a.map(&:hex)
      @writer = Writer.new(SchemaAdmission::IMAGE).tap { _1.table(wanted.type.run) }
      @met = []
    end

    def difference
      reader = @wanted.reader
      return "words that no object of the value has" unless @words.length == reader.words
      return "slots" unless same?(reader.slots, @slots.first(reader.slots.length))

      "an object that is not there once" unless @met.sort == (0...reader.objects.length).to_a
    end

    private

    def same?(wanted, words)
      wanted.length == words.length && wanted.zip(words).all? do |want, word|
        case want
        when RecordReader::Made then object?(want.place, (word / 4) - @at, word)
        when RecordReader::Constant then word == MessageMemory::IMAGE | (4 * @writer.singleton(want.shape))
        else want == word
        end
      end
    end

    def object?(place, at, word)
      thing = @wanted.reader.objects[place]
      @met << place
      shape = thing.shape == :byte_string ? BYTE_STRING : @writer.shape(thing.shape)
      (word % 4).zero? && at.between?(0, @words.length - 1) && @words[at] == (shape << SHAPE_SHIFT) | thing.words.length &&
        same?(thing.words, @words[at + 1, thing.words.length])
    end
  end
end

if ARGV.first == "--seeds"
  MessageDecoding.new(nil).write_seeds(ARGV.fetch(1))
else
  exit MessageDecoding.new(ARGV.fetch(0)).run(Integer(ARGV.fetch(1, "40")), Integer(ARGV.fetch(2, "1")))
end
