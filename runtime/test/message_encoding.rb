# frozen_string_literal: true

# Holds the sending walks (codec.c) to spec/codec's samples in the encode
# direction and to an encoder of its own (message_values.rb), on values of
# types made at random and on the same values with words changed.
#
#   ruby -I tools/strata/lib runtime/test/message_encoding.rb VERDICTS [TYPES [SEED]]
#   ruby -I tools/strata/lib runtime/test/message_encoding.rb --seeds DIR
#
# VERDICTS is the built message_verdicts; --seeds writes the frames of a run
# as the corpus of a fuzzing engine.

require_relative "schema_admission"
require_relative "message_values"

class MessageEncoding
  include SchemaTables

  CASES = %w[vectors nested nulls wraps twice texts].freeze
  VALUES = 40
  # The words of the table, the slots and a constant that one visit reads, and
  # those of the table's start and end.
  LOADS_PER_VISIT = 6
  LOADS_PER_WALK = 2
  VISITS_PER_BYTE, VISITS_PER_OBJECT = SchemaAdmission::CODEC.database(text: "", name: "none").check!
                                                      .rows(:bound).to_h { [_1.id, _1.n] }
                                                      .values_at(:visits_per_byte, :visits_per_object)

  # Types that few made at random reach: a tag of two bytes and of one at the
  # most constructors it has room for, a layout past the slots of one word,
  # null as a constructor that is neither the first nor the last, and vectors of
  # elements of numbers and tags alone, whose narrow numbers have signs.
  WIDE = "s" * 40
  CHOSEN = [
    [SchemaAdmission.flat("s", *[Empty[0]] * 300), :u8],
    [SchemaAdmission.flat("s", *[Empty[0]] * 256), :u8],
    [SchemaAdmission.boxed(SchemaAdmission.box(0, [SchemaAdmission.flat(WIDE, SchemaAdmission.inline([:u8], 38),
                                                                        SchemaAdmission.inline([:u16] * 39))]))],
    [SchemaAdmission.boxed(SchemaAdmission.box(0, [:bytes]), :null, SchemaAdmission.box(2, [:u8]),
                           Singleton[SchemaTables.constructor(3, "")]), :string],
    [Vector[SchemaTables.vector(0, "ssss"), [:i8, SchemaAdmission.flat("s", *[Empty[0]] * 3), :i16, :char]], :u8],
    [Vector[SchemaTables.vector(0, "sss"), [:i64, SchemaAdmission.flat("s", *[Empty[0]] * 300)]]],
    [Vector[SchemaTables.vector(0, "s"), [SchemaAdmission.flat("s", *[Empty[0]] * 2)]], :i16]
  ].freeze

  # Values that a random one hardly ever is, each a type, its slots and
  # the limit of its app, 64 where none is given: null as the last of many
  # constructors, which must cost no search, and an object of
  # another datatype's constructor where the type has a singleton; and values
  # whose walk takes several steps.
  FIXED = {
    "null as the last of 300" =>
      [[SchemaAdmission.boxed(*Array.new(299) { SchemaAdmission.box(_1, [:u8]) }, :null)], ->(_) { [0] }],
    "a foreign object for a singleton" =>
      [[SchemaAdmission.boxed(:null, Singleton[SchemaTables.constructor(1, "")], SchemaAdmission.box(2, [:u8])),
        SchemaAdmission.boxed(:null, SchemaAdmission.box(1, [:u8]))],
       ->(memory) { [memory.shaped(SchemaTables.constructor(1, "s"), 0, [7]), 0] }],
    "124 elements of a tag" =>
      [[Vector[SchemaTables.vector(0, "s"), [SchemaAdmission.flat("s", *[Empty[0]] * 2)]]],
       ->(memory) { [memory.shaped(SchemaTables.vector(0, "s"), 124, Array.new(124) { _1 % 2 })] }, 128],
    # Characters of each length, a few bytes from where any step ends.
    **["\u00e9", "\u20ac", "\u{1f600}"].product((0..3).to_a).to_h do |character, before|
      text = "a" * before + character * ((250 - before) / character.bytesize)
      ["#{text.length} characters of up to #{character.bytesize} bytes, #{before} before",
       [[:string], ->(memory) { [memory.string(text.b), 0, 8 * text.bytesize] }, 256]]
    end,
    "a long text with a bad end" =>
      [[:string], ->(memory) { [memory.string(("\u20ac" * 80).b + "\x80".b * 5), 0, 8 * 245] }, 256]
  }.freeze

  # A type with its figures, and a value of it with what must become of it.
  Type = Data.define(:run, :limit, :figures)
  # bytes and objects are those of the parts before the walk stopped.
  Wanted = Data.define(:name, :frame, :outcome, :wire, :objects, :bytes)

  def initialize(verdicts)
    @verdicts = verdicts
    @admission = SchemaAdmission.new(nil)
    @failures = 0
  end

  def run(types, seed)
    wanted = samples + fixed + random(types, seed)
    lines = lines(wanted)
    wanted.zip(lines) { |w, line| compare(w, line) }
    tally = wanted.map(&:outcome).tally.map { |outcome, n| "#{n} #{outcome}" }.join(", ")
    puts "message_encoding: #{wanted.length} values: #{tally}"
    @failures.zero?
  end

  def write_seeds(dir)
    (samples + fixed + random(20, 1)).each_with_index { |w, i| File.binwrite(File.join(dir, format("%03d", i)), w.frame) }
  end

  private

  def lines(wanted)
    out, status = Open3.capture2e(@verdicts, stdin_data: wanted.map { [_1.frame.bytesize].pack("V") + _1.frame }.join, binmode: true)
    abort "#{File.basename(@verdicts)} failed:\n#{out}" unless status.success? && out.lines.length == wanted.length
    out.lines(chomp: true)
  end

  def compare(wanted, line)
    outcome, loads, _judged, wire = line.split
    # A walk that stops has visited one entry more, which none of them pays.
    visits = 1 + (VISITS_PER_BYTE * wanted.bytes) + (VISITS_PER_OBJECT * wanted.objects)
    return if outcome == wanted.outcome.to_s && [wire.to_s].pack("H*") == wanted.wire.to_s &&
              loads.to_i <= LOADS_PER_WALK + (LOADS_PER_VISIT * visits)

    @failures += 1
    puts "#{wanted.name}: #{line}", "  wanted: #{wanted.outcome} #{wanted.wire&.unpack1("H*")}" if @failures <= 40
  end

  # Types with the figures the specification derives for them.
  def types(runs, limits)
    samples = runs.zip(limits).map { |run, limit| @admission.sample(run, limit:) }
    @admission.judge(samples).zip(runs, limits).filter_map do |judged, run, limit|
      Type.new(run:, limit:, figures: judged.figures) if judged && (judged.findings - [:figure_differs]).empty? && judged.figures.all?
    end
  end

  # The value in slots and memory as fuzz_messages.h frames it.
  def frame(type, memory, slots, limit)
    writer = memory.writer
    words = writer.schemas([writer.table(type.run)], [type.figures])
    image = SchemaAdmission::Sample.new(limit: type.limit, shapes: writer.shapes, constants: writer.constants, words:).frame
    [limit - 1, image.bytesize].pack("Cv") + image + (slots + ([0] * (9 - slots.length))).pack("V*") + memory.frame
  end

  # A type's shapes and constants are placed before a value names any.
  def memory(type)
    writer = Writer.new(SchemaAdmission::IMAGE)
    writer.table(type.run)
    MessageMemory.new(SchemaAdmission::IMAGE, writer)
  end

  def wanted(name, type, memory, slots, limit)
    encoder = MessageEncoder.new(memory, [limit, type.limit].min)
    outcome = encoder.encode(type.run, slots)
    Wanted.new(name:, outcome:, wire: (encoder.wire if outcome == :sized), objects: encoder.objects, bytes: encoder.wire.bytesize,
               frame: frame(type, memory, slots, limit))
  end

  def fixed
    types(FIXED.values.map(&:first), FIXED.values.map { _1[2] || 64 }).zip(FIXED).map do |type, (name, (_, slots))|
      memory = memory(type)
      wanted(name, type, memory, slots.(memory), 256)
    end
  end

  def random(count, seed)
    hostile = SchemaAdmission::Hostile.new(seed)
    random = Random.new(seed)
    runs = CHOSEN + Array.new(count) { hostile.table(3) }
    types(runs, Array.new(runs.length) { [200, 24, 64].sample(random:) }).each_with_index.flat_map do |type, t|
      Array.new(VALUES) do |v|
        memory = memory(type)
        values = MessageValues.new(random, memory)
        slots = values.slots(type.run)
        random.rand(3).times { values.broken(slots) } if v.odd?
        limit = v % 4 == 3 ? random.rand(1..type.limit) : 256
        wanted("type #{t} value #{v} of seed #{seed}", type, memory, slots, limit)
      end
    end
  end

  # ------------------------------------------------------------ the samples

  # Each sample that decodes, its value read back into a memory, and the same
  # value under a limit that its last byte passes.
  def samples = sample_rows.select { |_, row, _| row.outcome == :decodes }.flat_map { sample(*_1) }

  # Every sample with its case and its type.
  def sample_rows
    CASES.flat_map do |name|
      db = Strata.program(files: [File.join(SchemaAdmission::SPEC, "codec/codec.dl")])
                 .database(text: File.read(File.join(SchemaAdmission::SPEC, "codec/cases/#{name}.dl")), name:).check!
      runs = SchemaTables::Reader.new(db).tables
      limits = db.rows(:descriptor).to_h { |d| [d.id, db.rows(:app).find { _1.id == d.app }.limit] }
      types = runs.keys.zip(types(runs.values, runs.keys.map { limits.fetch(_1) })).to_h
      db.rows(:sample).map { |row| [db, row, types.fetch(row.descriptor)] }
    end
  end

  def sample(db, row, type)
    memory = memory(type)
    objects = db.rows(:decoded_object).select { _1.sample == row.id }.sort_by(&:ord).map { _1.words.split }
    wire = [row.wire].pack("H*")
    slots = Placed.new(memory, objects, wire).slots(type.run, db.rows(:decoded).find { _1.sample == row.id }.slots.split)
    outcome = db.rows(:sizing).find { _1.sample == row.id }.outcome == :sized ? :sized : :bad_message
    whole = Wanted.new(name: "sample #{row.id}", outcome:, wire: (wire if outcome == :sized), objects: objects.length, bytes: wire.bytesize,
                       frame: frame(type, memory, slots, 256))
    [whole, *(wanted("sample #{row.id} cut", type, memory, slots, wire.bytesize - 1) if wire.bytesize > 1)]
  end

  # The words of a sample as they lie in a memory. A sample names an object by
  # its place among those it lists and gives no shape: that is the table's, and
  # which constructor's the record says.
  class Placed
    include SchemaTables

    def initialize(memory, objects, wire)
      @memory = memory
      @objects = objects
      @wire = wire
      @at = 0
    end

    def slots(run, words)
      words = words.dup
      run.flat_map { entry(_1, words) }
    end

    private

    def number(bytes) = @wire.byteslice(@at, bytes).ljust(4, "\0").unpack1("V").tap { @at += bytes }
    def object(reference) = @objects.fetch(reference.delete_prefix("@").to_i(10))

    def entry(entry, words)
      case entry
      when :bytes, :string
        reference, *place = words.shift(3)
        count, *payload = object(reference).map { _1.to_i(16) }
        @at += 4 + count
        [@memory.string(payload.pack("V*").byteslice(0, count)), *place.map { _1.to_i(16) }]
      when Symbol
        @at += MessageEncoder::BYTES.fetch(entry)
        words.shift((MessageEncoder::BYTES.fetch(entry) + 3) / 4).map { _1.to_i(16) }
      when Vector then [vector(entry, object(words.shift))]
      when Datatype then datatype(entry, words)
      end
    end

    def vector(entry, words)
      count = number(4)
      width = entry.shape.link.width
      @at += count * width
      unless entry.run.empty? || width.positive?
        return @memory.shaped(entry.shape, count, words.each_slice(words.length / [count, 1].max).flat_map { slots(entry.run, _1) })
      end

      @memory.shaped(entry.shape, count, words.map { _1.to_i(16) })
    end

    def datatype(entry, words)
      tag = entry.alternatives.length == 1 ? 0 : number(1)
      alternative = entry.alternatives[tag]
      if entry.repr == :flat
        words.shift
        run = alternative.is_a?(Run) ? alternative.run.flat_map { entry(_1, words) } : []
        words.shift(alternative.unused)
        # Any word may lie in a slot the constructor leaves unused.
        return [tag, *run, *[0xDEADBEEF] * alternative.unused]
      end
      case alternative
      when :null then words.shift.then { [0] }
      when Singleton then words.shift.then { [@memory.constant(alternative.shape)] }
      else
        return entry(alternative.run.first, words) if entry.repr == :nullable

        [@memory.shaped(alternative.shape, 0, slots(alternative.run, object(words.shift)))]
      end
    end
  end
end

return unless $PROGRAM_NAME == __FILE__

if ARGV.first == "--seeds"
  MessageEncoding.new(nil).write_seeds(ARGV.fetch(1))
else
  exit MessageEncoding.new(ARGV.fetch(0)).run(Integer(ARGV.fetch(1, "100")), Integer(ARGV.fetch(2, "1")))
end
