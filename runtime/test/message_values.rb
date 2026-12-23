# frozen_string_literal: true

# Values of message types: the memory that holds them, an encoder written from
# the wire widths alone, and values made at random, some with a word changed.

require_relative "schema_tables"

# The heap of a sender and the constants of its image, as the words a reference
# names. An object is its shape's ID, its count of elements and its payload.
class MessageMemory
  Thing = Data.define(:shape, :count, :words)
  HEAP_AT = 1
  IMAGE = 1 << 31

  attr_reader :heap, :writer

  # model: spec/image's checked database; writer: of the image.
  def initialize(model, writer)
    @writer = writer
    @strings = model.rows(:builtin_shape).to_h { [_1.name, _1.id] }
    @shift = model.rows(:bound).to_h { [_1.id, _1.n] }.fetch(:object_header_shape_shift)
    @heap = []
    @next = HEAP_AT
    @things = {}
  end

  # The reference of a new object of the heap.
  def add(shape, count, words)
    reference = 4 * @next
    @things[reference] = Thing.new(shape:, count:, words:).tap { @heap << _1 }
    @next += 1 + words.length
    reference
  end

  # A byte string whose last word is filled with ones past its bytes, as no
  # object is, so that a byte sent from there shows.
  def string(bytes)
    padded = bytes + ("\xFF".b * (-bytes.bytesize % 4))
    add(@strings.fetch(:byte_string), bytes.bytesize, [bytes.bytesize, *padded.unpack("V*")])
  end

  def bit_string(bits)
    add(@strings.fetch(:bit_string), bits, [bits, *[0x61616161] * ((bits + 31) / 32)])
  end

  def shaped(shape, count, words) = add(@writer.shape(shape), count, words)
  def constant(shape) = IMAGE | (4 * @writer.singleton(shape))

  # What a word names, nil unless it is the reference of an object.
  def thing(word)
    return @things[word] if (word & IMAGE).zero?

    constants = @writer.constants.unpack("V*")
    at = 0
    while at < constants.length
      header = constants[at]
      size = header & ((1 << @shift) - 1)
      return Thing.new(header >> @shift, constants[at + 1], constants[at + 1, size]) if word == IMAGE | (4 * at)

      at += 1 + size
    end
  end

  # The bytes of an owner and its extent in bits.
  def owner(word)
    thing = thing(word)
    case thing&.shape
    when @strings[:byte_string] then [thing.words.drop(1).pack("V*"), 8 * thing.count]
    when @strings[:bit_string] then [thing.words.drop(1).pack("V*"), thing.count]
    end
  end

  # The objects of the heap as fuzz_messages.h frames them.
  def frame
    @heap.map do |thing|
      shape = @writer.shape_of(thing.shape)
      counted = shape.nil? || (shape.kind == :vector && (shape.link.width.positive? || shape.link.letters.empty?))
      [thing.shape, thing.count, *thing.words.drop(counted ? 1 : 0)].pack("vVV*")
    end.join
  end
end

# The encoding of a value, or the outcome of its first failed check or of the
# first part past the limit.
class MessageEncoder
  include SchemaTables

  BYTES = { u8: 1, i8: 1, char: 1, u16: 2, i16: 2, u32: 4, i32: 4, f32: 4, service: 4,
            u64: 8, i64: 8, real: 8, pid: 8, reply_to: 12 }.freeze

  attr_reader :objects, :wire

  def initialize(memory, limit)
    @memory = memory
    @limit = limit
    @wire = "".b
    @objects = 0
  end

  # :sized with wire set, :bad_message or :too_large.
  def encode(run, slots)
    catch(:stopped) do
      run(run, slots, 0)
      :sized
    end
  end

  private

  def bad = throw(:stopped, :bad_message)

  # Appends what the block gives once there is room for so many bytes.
  def part(bytes)
    throw :stopped, :too_large if @wire.bytesize + bytes > @limit
    before = @wire.bytesize
    written = yield
    raise "a part of another size" unless written.bytesize == bytes && @wire.bytesize == before

    @wire << written
  end

  def run(run, words, at) = run.reduce(at) { |i, entry| entry(entry, words, i) }

  def entry(entry, words, at)
    case entry
    when :bytes, :string then view(entry, *words[at, 3]).then { at + 3 }
    when Symbol
      bytes = BYTES.fetch(entry)
      part(bytes) { words[at, 3].pack("V*").byteslice(0, bytes) }
      at + ((bytes + 3) / 4)
    when Vector then vector(entry, words[at]).then { at + 1 }
    when Datatype then datatype(entry, words, at)
    end
  end

  def view(type, reference, offset, length)
    @objects += 1
    throw :stopped, :too_large if @wire.bytesize + 4 > @limit
    bytes, extent = @memory.owner(reference)
    bad unless bytes && (offset % 8).zero? && (length % 8).zero? && offset + length <= extent
    part(4) { [length / 8].pack("V") }
    part(length / 8) { bytes.byteslice(offset / 8, length / 8) }
    bad if type == :string && !@wire.byteslice(@wire.bytesize - (length / 8), length / 8).force_encoding("UTF-8").valid_encoding?
  end

  def vector(entry, reference)
    @objects += 1
    throw :stopped, :too_large if @wire.bytesize + 4 > @limit
    thing = @memory.thing(reference)
    bad unless thing && thing.shape == @memory.writer.shape(entry.shape)
    part(4) { [thing.count].pack("V") }
    width = entry.shape.link.width
    if width.positive?
      part(width * thing.count) { thing.words.drop(1).pack("V*").byteslice(0, width * thing.count) }
    elsif !entry.run.empty?
      thing.count.times.reduce(0) { |i, _| run(entry.run, thing.words, i) }
    end
  end

  def datatype(entry, words, at)
    tag = { 1 => 0 }.fetch(entry.alternatives.length) { _1 > 256 ? 2 : 1 }
    throw :stopped, :too_large if @wire.bytesize + tag > @limit
    word = words[at]
    number, thing = constructor(entry, word)
    bad unless number && number < entry.alternatives.length
    part(tag) { [number].pack("v").byteslice(0, tag) }
    alternative = entry.alternatives[number]
    if entry.repr != :flat
      payload(entry, alternative, word, thing)
      return at + 1
    end
    at += 1
    at = run(alternative.run, words, at) if alternative.is_a?(Run)
    at + alternative.unused
  end

  # The constructor of a datatype's first slot, and the object it names.
  def constructor(entry, word)
    return [word, nil] if entry.repr == :flat
    return [entry.alternatives.index(:null), nil] if word.zero?
    return [entry.alternatives.index { _1 != :null }, nil] if entry.repr == :nullable

    thing = @memory.thing(word)
    shape = thing && @memory.writer.shape_of(thing.shape)
    shape&.kind == :constructor ? [shape.link, thing] : nil
  end

  # What the one reference of a nullable or a boxed datatype stands for.
  def payload(entry, alternative, word, thing)
    case alternative
    when :null then bad unless word.zero?
    when Singleton then bad unless thing.shape == @memory.writer.shape(alternative.shape)
    when Run
      return run(alternative.run, [word], 0) if entry.repr == :nullable

      bad unless thing.shape == @memory.writer.shape(alternative.shape)
      @objects += 1
      run(alternative.run, thing.words, 0)
    end
  end
end

# Values of a type made at random.
class MessageValues
  include SchemaTables

  TEXTS = ["", "a", "plain text", "caf\u00E9", "\u20AC", "\u{10FFFF}\u{10000}", "\uD7FF\uE000", "\u0800", "aaa\u0080"].freeze
  BAD_TEXTS = ["\x80", "a\xC0\x80", "\xED\xA0\x80", "\xE0\x9F\xBF", "abcd\xF4\x90\x80\x80", "\xE2\x82", "\xF5"].freeze

  def initialize(random, memory)
    @random = random
    @memory = memory
  end

  def pick(list) = list[@random.rand(list.length)]
  def chance(n) = @random.rand(n).zero?
  def word = pick([0, 1, @random.rand(256), @random.rand(1 << 32), 0xFFFFFFFF])

  def slots(run) = run.flat_map { entry(_1) }

  # One word of the slots or of an object changed: to another, a neighbor or
  # the reference of any object, or the owner of a view to a bit string.
  def broken(slots)
    lists = [slots, *@memory.heap.map(&:words)].reject(&:empty?)
    words = pick(lists)
    at = @random.rand(words.length)
    # A count is the object memory's.
    return if !words.equal?(slots) && at.zero? && counted?(words)

    any = @memory.heap.each_with_object([MessageMemory::HEAP_AT * 4]) { |t, all| all << (all.last + (4 * (1 + t.words.length))) }
    words[at] = case @random.rand(5)
                when 0 then word
                when 1 then words[at] ^ (1 << @random.rand(32))
                when 2 then pick(any)
                when 3 then (words[at] + pick([4, 8, -8])) & 0xFFFFFFFF
                else MessageMemory::IMAGE | (4 * @random.rand(8))
                end
  end

  private

  def counted?(words)
    shape = @memory.writer.shape_of(@memory.heap.find { _1.words.equal?(words) }.shape)
    shape.nil? || shape.kind == :vector
  end

  def entry(entry)
    case entry
    when :bytes then view(@random.bytes(@random.rand(24)))
    when :string then view((chance(12) ? pick(BAD_TEXTS) : pick(TEXTS)).b)
    when Symbol then Array.new((MessageEncoder::BYTES.fetch(entry) + 3) / 4) { word }
    when Vector then [vector(entry)]
    when Datatype then datatype(entry)
    end
  end

  def view(bytes)
    return [@memory.bit_string(40), 8, 24] if chance(16)

    before = chance(2) ? 0 : @random.rand(6)
    [@memory.string("\x80".b * before + bytes + ("\x80".b * @random.rand(3))), 8 * before, 8 * bytes.bytesize]
  end

  def vector(entry)
    count = @random.rand(7)
    array = entry.shape.link
    words = if array.width.positive?
              [count, *@random.bytes(((count * array.width) + 3) / 4 * 4).unpack("V*")]
            elsif entry.run.empty? then [count]
            else Array.new(count) { slots(entry.run) }.flatten
            end
    @memory.shaped(entry.shape, count, words)
  end

  # A slot that a constructor leaves unused holds what must never be sent.
  def datatype(entry)
    number = @random.rand(entry.alternatives.length)
    alternative = entry.alternatives[number]
    run = alternative.is_a?(Run) ? slots(alternative.run) : []
    return [number, *run, *Array.new(alternative.unused) { 0xDEADBEEF }] if entry.repr == :flat

    case alternative
    when :null then [0]
    when Singleton then [@memory.constant(alternative.shape)]
    else entry.repr == :nullable ? run : [@memory.shaped(alternative.shape, 0, run)]
    end
  end
end
