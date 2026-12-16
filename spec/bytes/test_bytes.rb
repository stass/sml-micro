# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib spec/bytes/test_bytes.rb
#
# Checks the byte fixtures of this directory against sources that do not
# read them: the empty container against the facts of spec/image and
# Zlib's CRC-32, the telemetry vectors against the parse rules of design
# section 7.
require "minitest/autorun"
require "strata"
require "zlib"

class TestBytes < Minitest::Test
  DIR = __dir__
  IMAGE = File.join(DIR, "..", "image")

  # ---- empty_image.hex ----------------------------------------------------

  # Header values that spec/image does not model (its README, Open 5),
  # each with the design text it comes from.
  UNMODELED = {
    magic: "SMLM",          # "ASCII SMLM"
    major: 1,               # "Container version 1"
    minor: 0,               # not stated: container_header_values_unstated
    required_features: 0,   # no feature bit is defined
    cost_profile: 1,        # section 11, "Cost profile 1"
    process_class_count: 0, # no process class in an empty quota section
    import_abi: 1           # not stated: container_header_values_unstated
  }.freeze

  def test_empty_image
    m = image_model
    header = m.rows(:image_header, image: :empty).first
    records = m.rows(:record, image: :empty).sort_by(&:index)
    bytes = hex_bytes(lines("empty_image.hex").flat_map(&:split))
    assert_equal header.total_bytes, bytes.size

    fields = decode(m, :header, bytes, 0)
    assert_equal header.to_h.except(:image).merge(UNMODELED),
                 fields.except(:crc32)

    crc = m.rows(:field, layout: :header, name: :crc32).first
    zeroed = bytes.dup.fill(0, crc.offset, crc.size)
    assert_equal Zlib.crc32(zeroed.pack("C*")), fields[:crc32]

    size = m.rows(:layout, name: :directory_record).first.bytes
    directory = records.map do |r|
      decode(m, :directory_record, bytes,
             header.directory_offset + (size * r.index))
    end
    assert_equal records.map { _1.to_h.except(:image, :index) }, directory
  end

  # ---- telemetry.txt ------------------------------------------------------

  # The parse form of design section 7, "Parsing a prefix", field by field
  # in wire order:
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

  def image_model
    Strata.program(files: [File.join(DIR, "..", "isa", "code_unit.dl"), File.join(IMAGE, "image.dl")])
          .database(files: [File.join(IMAGE, "cases", "valid_empty.dl")])
          .check!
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
