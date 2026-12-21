# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/bytes/test_bytes.rb
#
# Checks the byte fixtures of this directory against sources that do not
# read them: the empty container against the facts of spec/image and
# Zlib's CRC-32, the telemetry vectors against the parse rules of a prefix.
require "minitest/autorun"
require "strata"
require "zlib"
require_relative "../image/samples"

class TestBytes < Minitest::Test
  DIR = __dir__
  IMAGE = File.join(DIR, "..", "image")

  # ---- empty_image.hex ----------------------------------------------------

  # Header values that depend on an image rather than on the version, each
  # with the design text it comes from. The others are facts of spec/image
  # (`version_values`).
  UNMODELED = {
    required_features: 0,   # "Version 1 defines no bit."
    process_class_count: 0  # no process class in an empty quota section
  }.freeze

  # The magic is the design text "ASCII SMLM" read as the spec states it,
  # a little-endian u32.
  def test_magic_is_smlm
    magic = version_values(image_model)[:magic]
    assert_equal "SMLM", [magic].pack("V")
  end

  def test_empty_image
    check_container(:empty, "valid_empty.dl", "empty_image.hex")
  end

  # Checks the fixture `hex` against image `id` of case `file`: its size,
  # header values, CRC-32 and directory records. Returns the model and the
  # bytes.
  def check_container(id, file, hex)
    m = image_model(file)
    header = m.rows(:image_header, image: id).first
    records = m.rows(:record, image: id).sort_by(&:index)
    bytes = hex_bytes(lines(hex).flat_map(&:split))
    assert_equal header.total_bytes, bytes.size

    fields = decode(m, :header, bytes, 0)
    assert_equal header.to_h.except(:image).merge(UNMODELED)
                       .merge(version_values(m)),
                 fields.except(:crc32).merge(magic: little_endian(bytes[0, 4]))

    crc = m.rows(:field, layout: :header, name: :crc32).first
    zeroed = bytes.dup.fill(0, crc.offset, crc.size)
    assert_equal Zlib.crc32(zeroed.pack("C*")), fields[:crc32]

    size = m.rows(:layout, name: :directory_record).first.bytes
    directory = records.map do |r|
      decode(m, :directory_record, bytes,
             header.directory_offset + (size * r.index))
    end
    assert_equal records.map { _1.to_h.except(:image, :index) }, directory

    [m, bytes]
  end

  # ---- telemetry.txt ------------------------------------------------------

  # The parse form of a prefix, field by field in wire order:
  #   <<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le, body:bytes(n max 512)>>
  # A field has a width in bits, or takes its size in bytes from an earlier
  # field (`bytes_from`). `le` fields are read little-endian, `signed` ones
  # as two's complement. A `literal` field must equal it; a field with a
  # `max` is a count that must not exceed it (the `max 512` of the body,
  # checked as soon as the count is complete). A bytes field yields the bit
  # where it starts.
  Field = Data.define(:name, :width, :bytes_from, :max, :le, :signed,
                      :literal) do
    def initialize(name:, width: nil, bytes_from: nil, max: nil, le: false,
                   signed: false, literal: nil)
      super
    end
  end

  TELEMETRY = [
    Field.new(name: :magic, width: 8, literal: 0xA7),
    Field.new(name: :version, width: 3, literal: 1),
    Field.new(name: :flags, width: 5),
    Field.new(name: :length, width: 16, max: 512),
    Field.new(name: :temperature, width: 16, le: true, signed: true),
    Field.new(name: :body_at, bytes_from: :length)
  ].freeze

  Need = Data.define(:bits)
  Bad = Data.define(:reason, :bit)
  Done = Data.define(:bits, :fields)

  def test_telemetry_frames
    frames = telemetry_frames
    assert_equal 5, frames.size # the rows of the design's table
    frames.each do |bytes, expected|
      got = parse(bits(bytes))
      if got in Done # a line states only some fields; compare those
        got = got.with(fields: got.fields.slice(*expected.fields.keys))
      end
      assert_equal expected, got, bytes.map { format("%02X", _1) }.join(" ")
    end
  end

  # The first frame cut at every bit position k: its first k bits are a
  # prefix that needs the distance to the next boundary.
  def test_first_frame_split_at_every_bit
    bits = bits(telemetry_frames.first.first)
    boundaries = lines("telemetry.txt").grep(/\Aboundaries /).first
                                       .split.drop(1).map { decimal(_1) }
    assert_equal bits.size, boundaries.last
    (0...bits.size).each do |k|
      need = boundaries.find { _1 > k } - k
      assert_equal Need.new(need), parse(bits[0, k]), "split at bit #{k}"
    end
  end

  # ---- trace_base.hex, trace_load.hex -------------------------------------

  # The decoder of a trace, written here from the trace's description and not
  # from the generators: each record is a header of the kind (u8), a zero
  # byte, the payload's length (u16), the sequence number (u32) and the fuel
  # count (u64), little-endian, then the payload. Of spec/trace it reads only
  # the facts it states (the kind codes, and each field's type, a number or
  # octets, whose offsets it sums here); each fixture must give back every
  # record of its case and every value the case states: base, a run, and
  # load, a load with its entries, list elements and storage observations.
  def test_trace_base = check_trace(:base, "trace_base.hex", 644)
  def test_trace_load = check_trace(:load, "trace_load.hex", 644)

  def check_trace(id, hex, size)
    rules = Strata.program(files: [File.join(DIR, "..", "budget", "policy.dl"), File.join(DIR, "..", "image", "entry.dl"),
                                    File.join(DIR, "..", "trace", "trace.dl")])
    model = rules.database(files: [File.join(DIR, "..", "trace", "cases", "#{id}.dl")]).check!
    bytes = hex_bytes(lines(hex).flat_map(&:split)).pack("C*")
    assert_equal size, bytes.bytesize
    codes = model.rows(:kind).to_h { [_1.code, _1.name] }
    widths = model.rows(:scalar).to_h { [_1.type, _1.bytes] }
    widths.merge!(model.rows(:octets).to_h { [_1.type, _1.bytes] })
    at = 0
    model.rows(:rec, trace: id).sort_by(&:index).each do |rec|
      code, zero, length, sequence, fuel = bytes.byteslice(at, 16).unpack("CCvVQ<")
      assert_equal [rec.kind, rec.zero, rec.length, rec.sequence, rec.fuel],
                   [codes[code], zero, length, sequence, fuel]
      payload = bytes.byteslice(at + 16, length)
      offset = 0
      model.rows(:field, layout: rec.kind).sort_by(&:index).each do |field|
        size = widths[field.type] or next
        stated = model.rows(:value, trace: id, index: rec.index, field: field.name).first
        got = payload.byteslice(offset, size).bytes.reverse.reduce(0) { (_1 << 8) | _2 }
        assert_equal stated.value, got, "#{rec.index} #{field.name}" if stated
        offset += size
      end
      at += 16 + length
    end
    assert_equal bytes.bytesize, at
  end

  # ---- constants_every.hex ------------------------------------------------

  # The constant section of sample every_constant, read by a decoder that
  # knows only the object header: the payload size in the low 16 bits, the
  # shape in the 15 above, the top bit clear, the payload right after it.
  # Walking the headers from word 0 must end exactly at the end of the
  # section, and give back the model's words, starts and objects.
  def test_constants_every
    model = ImageSamples.form_database(**ImageSamples.constant_samples.fetch(:every_constant)).check!
    bytes = hex_bytes(lines("constants_every.hex").flat_map(&:split))
    assert_equal model.rows(:constant_section, image: :f).first.bytes, bytes.size
    assert_equal 0, bytes.size % 4
    words = bytes.each_slice(4).map { little_endian(_1) }
    stated = model.rows(:constant_word, image: :f).to_h { [_1.index, _1.value] }
    assert_equal words.each_index.map { stated.fetch(_1, 0) }, words

    objects = []
    at = 0
    while at < words.size
      header = words[at]
      assert_equal 0, header >> 31, "header at word #{at}"
      objects << [4 * at, header & 0xffff, (header >> 16) & 0x7fff]
      at += 1 + (header & 0xffff)
    end
    assert_equal words.size, at
    assert_equal model.rows(:constant_start, image: :f).map(&:offset).sort, objects.map(&:first)
    assert_equal model.rows(:constant_object, image: :f).map { [_1.offset, _1.size, _1.shape] }.sort, objects
    assert_equal 1, model.rows(:constants_admitted, image: :f).count
  end

  # ---- root_maps_every.hex ------------------------------------------------

  # The root-map table of sample every_window, read by a decoder that knows
  # only an entry: a key word, its low 3 bits the window and the bits above
  # the PC, then a bitmap word whose bit j marks slot 32 * window + j. The
  # keys must ascend, and the slots found at each PC are the model's.
  def test_root_maps_every
    model = ImageSamples.form_database(**ImageSamples.root_map_samples.fetch(:every_window)).check!
    bytes = hex_bytes(lines("root_maps_every.hex").flat_map(&:split))
    assert_equal model.rows(:root_map_section, image: :f).first.bytes, bytes.size
    assert_equal 0, bytes.size % 8
    entries = bytes.each_slice(8).map { [little_endian(_1[0, 4]), little_endian(_1[4, 4])] }
    assert_equal entries.map(&:first).sort.uniq, entries.map(&:first)
    slots = entries.flat_map do |key, bits|
      (0...32).select { bits[_1] == 1 }.map { [key >> 3, 32 * (key & 7) + _1] }
    end
    assert_equal model.rows(:root_map_slot, image: :f).map { [_1.pc, _1.slot] }.sort, slots.sort
    assert_equal 1, model.rows(:root_maps_admitted, image: :f).count
  end

  private

  # The lines of a fixture with comments ('#' to the end of the line) and
  # blank lines removed.
  def lines(name)
    File.readlines(File.join(DIR, name))
        .map { _1.sub(/#.*/, "").strip }.reject(&:empty?)
  end

  def hex_bytes(tokens)
    tokens.map do |t|
      raise ArgumentError, "not a hex byte: #{t.inspect}" unless t.match?(HEX)

      Integer(t, 16)
    end
  end

  HEX = /\A\h\h\z/
  DECIMAL = /\A-?(0|[1-9]\d*)\z/

  # Result numbers are signed decimal with no leading zero.
  def decimal(token)
    raise ArgumentError, "not decimal: #{token.inspect}" unless token =~ DECIMAL

    Integer(token, 10)
  end

  def image_model(file = "valid_empty.dl")
    # The program of spec/image, with the files it loads first.
    ImageSamples.program.database(files: [File.join(IMAGE, "cases", file)]).check!
  end

  # The header fields whose values version 1 fixes, from the constants of
  # spec/image, by field name.
  def version_values(model)
    c = model.rows(:constant).to_h { [_1.name, _1.value] }
    { magic: c.fetch(:magic), major: c.fetch(:major_version),
      minor: c.fetch(:minor_version), cost_profile: c.fetch(:cost_profile),
      import_abi: c.fetch(:import_abi) }
  end

  # The values of the fields of `layout` in the instance at `base`, by
  # name. Offsets, sizes and types are the spec's; integers are
  # little-endian.
  def decode(model, layout, bytes, base)
    model.rows(:field, layout: layout).to_h do |f|
      raw = bytes[base + f.offset, f.size]
      [f.name, f.type == :bytes ? raw.pack("C*") : little_endian(raw)]
    end
  end

  def little_endian(bytes) = bytes.each_with_index.sum { |b, i| b << (8 * i) }

  def bits(bytes) = bytes.map { format("%08b", _1) }.join

  # `parse` of TELEMETRY over `bits`, a string of "0" and "1", read from
  # the design's rules: a field is checked once it is complete, so input
  # that ends inside a field needs the deficit to that field's end; a
  # literal mismatch is Literal and a count over its max is Length, each at
  # the field's start.
  def parse(bits)
    pos = 0
    fields = {}
    TELEMETRY.each do |f|
      width = f.bytes_from ? 8 * fields.fetch(f.bytes_from) : f.width
      return Need.new(pos + width - bits.size) if bits.size < pos + width

      value = f.bytes_from ? pos : field_value(f, bits[pos, width])
      return Bad.new(:literal, pos) if f.literal && value != f.literal
      return Bad.new(:length, pos) if f.max && value > f.max

      fields[f.name] = value
      pos += width
    end
    Done.new(pos, fields)
  end

  def field_value(field, bits)
    if field.le
      bits = bits.scan(/.{8}/).reverse.join # whole bytes, little-endian
    end
    value = bits.to_i(2)
    field.signed && bits[0] == "1" ? value - (1 << bits.size) : value
  end

  # [[bytes, expected result]] from the frame lines.
  def telemetry_frames
    lines("telemetry.txt").grep(/\Aframe /).map do |line|
      hex, result = line.delete_prefix("frame ").split("=").map(&:split)
      [hex_bytes(hex), frame_result(*result)]
    end
  end

  def frame_result(kind, *rest)
    case [kind, *rest]
    in ["need", bits] then Need.new(decimal(bits))
    in ["bad", reason, bit] then Bad.new(reason.to_sym, decimal(bit))
    in ["done", bits, *pairs]
      fields = pairs.each_slice(2).to_h { [_1.to_sym, decimal(_2)] }
      Done.new(decimal(bits), fields)
    end
  end
end
