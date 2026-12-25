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
require_relative "../isa/samples"
require_relative "schema_decoder"

class TestBytes < Minitest::Test
  DIR = __dir__
  IMAGE = File.join(DIR, "..", "image")

  # ---- empty_image.hex ----------------------------------------------------

  # Header values that depend on an image rather than on the version, each
  # with the design text it comes from. The others are facts of spec/image
  # (`version_values`).
  UNMODELED = {
    required_features: 0,   # no settings in this container
    process_class_count: 0  # no process class in this container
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

  # ---- schemas_every.hex --------------------------------------------------

  # What the image holds, as the facts of spec/codec that its two tables are.
  SCHEMAS_EVERY = <<~FACTS.lines(chomp: true).sort.freeze
    descriptor(id: :m_d0, app: :m, root: :m_d0_r, slots: 2).
    figures(descriptor: :m_d0, objects: 0, words: 0, smallest: 6, largest: 6).
    entry(id: :m_d0_r_0, run: :m_d0_r, ord: 0, type: :i32).
    entry(id: :m_d0_r_1, run: :m_d0_r, ord: 1, type: :u16).
    descriptor(id: :m_d1, app: :m, root: :m_d1_r, slots: 4).
    figures(descriptor: :m_d1, objects: 2, words: 19, smallest: 2, largest: 507).
    entry(id: :m_d1_r_0, run: :m_d1_r, ord: 0, type: :datatype).
    datatype_entry(entry: :m_d1_r_0, repr: :boxed, ctors: 3, layout: "n").
    alternative(entry: :m_d1_r_0, ctor: 0, unused: 0).
    null_alternative(entry: :m_d1_r_0, ctor: 0).
    alternative(entry: :m_d1_r_0, ctor: 1, unused: 0).
    shape(id: :m_h0, kind: :constructor, tag: 1, payload: "").
    image_object(id: :m_h0_only, shape: :m_h0).
    singleton(entry: :m_d1_r_0, ctor: 1, object: :m_h0_only).
    alternative(entry: :m_d1_r_0, ctor: 2, unused: 0).
    shape(id: :m_h1, kind: :constructor, tag: 2, payload: "sr").
    box(entry: :m_d1_r_0, ctor: 2, shape: :m_h1).
    run_of(entry: :m_d1_r_0, ctor: 2, run: :m_d1_r_0_c2).
    end_mark(run: :m_d1_r_0_c2, leaves: :object).
    entry(id: :m_d1_r_0_c2_0, run: :m_d1_r_0_c2, ord: 0, type: :u32).
    entry(id: :m_d1_r_0_c2_1, run: :m_d1_r_0_c2, ord: 1, type: :datatype).
    datatype_entry(entry: :m_d1_r_0_c2_1, repr: :nullable, ctors: 2, layout: "n").
    alternative(entry: :m_d1_r_0_c2_1, ctor: 0, unused: 0).
    null_alternative(entry: :m_d1_r_0_c2_1, ctor: 0).
    alternative(entry: :m_d1_r_0_c2_1, ctor: 1, unused: 0).
    run_of(entry: :m_d1_r_0_c2_1, ctor: 1, run: :m_d1_r_0_c2_1_c1).
    end_mark(run: :m_d1_r_0_c2_1_c1, leaves: :inline).
    entry(id: :m_d1_r_0_c2_1_c1_0, run: :m_d1_r_0_c2_1_c1, ord: 0, type: :vector).
    array_shape(id: :m_h2, kind: :vector, width: 2, kinds: "").
    vector_shape(entry: :m_d1_r_0_c2_1_c1_0, shape: :m_h2).
    element_run(entry: :m_d1_r_0_c2_1_c1_0, run: :m_d1_r_0_c2_1_c1_0_e).
    end_mark(run: :m_d1_r_0_c2_1_c1_0_e, leaves: :element).
    entry(id: :m_d1_r_0_c2_1_c1_0_e_0, run: :m_d1_r_0_c2_1_c1_0_e, ord: 0, type: :u16).
    entry(id: :m_d1_r_1, run: :m_d1_r, ord: 1, type: :datatype).
    datatype_entry(entry: :m_d1_r_1, repr: :flat, ctors: 3, layout: "sss").
    alternative(entry: :m_d1_r_1, ctor: 0, unused: 2).
    alternative(entry: :m_d1_r_1, ctor: 1, unused: 1).
    run_of(entry: :m_d1_r_1, ctor: 1, run: :m_d1_r_1_c1).
    end_mark(run: :m_d1_r_1_c1, leaves: :inline).
    entry(id: :m_d1_r_1_c1_0, run: :m_d1_r_1_c1, ord: 0, type: :u8).
    alternative(entry: :m_d1_r_1, ctor: 2, unused: 0).
    run_of(entry: :m_d1_r_1, ctor: 2, run: :m_d1_r_1_c2).
    end_mark(run: :m_d1_r_1_c2, leaves: :inline).
    entry(id: :m_d1_r_1_c2_0, run: :m_d1_r_1_c2, ord: 0, type: :u16).
    entry(id: :m_d1_r_1_c2_1, run: :m_d1_r_1_c2, ord: 1, type: :u16).
  FACTS

  # The image's schema section, read by the decoder of schema_decoder.rb: the
  # facts above, line for line, which spec/codec admits under the message
  # limit that the image states, the figures among them.
  def test_schemas_every
    model = image_model
    bytes = hex_bytes(lines("schemas_every.hex").flat_map(&:split))
    section = lambda do |name|
      kind = model.rows(:section_kind).find { _1.name == name }.id
      offset, size = bytes[32 + (12 * (kind - 1)) + 4, 8].pack("C*").unpack("V2")
      bytes[offset, size].pack("C*")
    end
    facts = SchemaDecoder.new(model).facts(
      "m", SchemaDecoder::Section.new(schemas: section.call("Message schemas"), shapes: section.call("Shapes"),
                                      constants: section.call("Constants"))
    )
    assert_equal SCHEMAS_EVERY, facts.sort
    # The quota section opens with the message limit, a u32.
    quotas = section.call("Needs, quotas and process classes")
    assert_equal [64], quotas.unpack("V*")
    codec = Strata.program(files: [File.join(DIR, "..", "codec", "codec.dl")])
    text = "app(id: :m, limit: #{quotas.unpack1("V")}).\n#{facts.join("\n")}\n"
    assert_empty codec.database(text: [text], name: ["schemas_every"]).check.findings.map(&:to_s)
  end

  # ---- devices_every.hex --------------------------------------------------

  # The needs of an image and the calls that name them, read by a decoder that
  # knows the layouts alone: the entries of each class follow the restarts, a
  # name ends where its entry says, and so does a request behind the names, with
  # which the section ends. A request is its header, its values and its name.
  # The calls are judged by spec/isa under a table of the two kinds.
  def test_devices_every
    model = image_model
    bytes = hex_bytes(lines("devices_every.hex").flat_map(&:split))
    header = decode(model, :header, bytes, 0)
    assert_equal bytes.size, header.fetch(:total_bytes)
    assert_equal version_values(model).slice(:major, :minor), header.slice(:major, :minor)
    crc = model.rows(:field, layout: :header).find { _1.name.to_s.include?("crc") }
    zeroed = bytes.dup.fill(0, crc.offset, crc.size)
    assert_equal Zlib.crc32(zeroed.pack("C*")), little_endian(bytes[crc.offset, crc.size])
    section = lambda do |name|
      kind = model.rows(:section_kind).find { _1.name == name }.id
      bytes[*bytes[32 + (12 * (kind - 1)) + 4, 8].pack("C*").unpack("V2")]
    end
    quotas = section.call("Needs, quotas and process classes")
    size = model.rows(:layout).to_h { [_1.name, _1.bytes] }
    counts = [0, 1].map { decode(model, :process_class, quotas, size[:app_quota] + (_1 * size[:process_class])).fetch(:needs) }
    assert_equal [2, 1], counts
    at = size[:app_quota] + (2 * size[:process_class])
    needs = Array.new(3) { decode(model, :process_need, quotas, at + (_1 * size[:process_need])) }
    names = quotas[(at + (3 * size[:process_need]))..]
    requests = names[needs.last.fetch(:name_end)..]
    assert_equal requests.size, needs.last.fetch(:request_end)
    asked = [0, *needs.map { _1.fetch(:request_end) }].each_cons(2).map { |from, to| request_of(model, requests[from...to]) }
    assert_equal [nil, { end_policy: 1, values: [-2], name: "I2C0" }, { end_policy: 4, values: [], name: "D7" }], asked
    pin, bus = ["0011223344556677", "8899aabbccddeeff"].map { [_1].pack("H*") }
    assert_equal [pin, bus, pin], needs.map { _1.fetch(:kind) }
    starts = [0, *needs.map { _1.fetch(:name_end) }]
    assert_equal %w[led line led], starts.each_cons(2).map { |from, to| names[from...to].pack("C*") }
    check_device_calls(section.call("Code"))
  end

  def request_of(model, bytes)
    return if bytes.empty?

    head, value = %i[device_request request_value].map { |name| model.rows(:layout).find { _1.name == name }.bytes }
    stated = decode(model, :device_request, bytes, 0)
    values = Array.new(stated.fetch(:value_count)) { bytes[head + (_1 * value), value].pack("C*").unpack1("q<") }
    name = bytes[(head + (values.size * value))..]
    assert_equal stated.fetch(:name_bytes), name.size
    { end_policy: stated.fetch(:end_policy), values:, name: name.pack("C*") }
  end

  def check_device_calls(bytes)
    code = ->(range) { bytes[range].each_with_index.map { |byte, i| "code(at: #{i}, size: 1, value: #{byte})." }.join(" ") }
    m = IsaSamples.program.database(text: [<<~DL], name: "devices_every").check!
      device_operation(kind: :pin, number: 0, form: :call, arguments: 1, results: 0, units: 1).
      device_operation(kind: :bus, number: 0, form: :call, arguments: 3, results: 1, units: 4).
      device_operation(kind: :bus, number: 1, form: :call, arguments: 0, results: 2, units: 2).
      program(id: :p, role: :app) {
        need(number: 0, kind: :pin). need(number: 1, kind: :bus). need(number: 2, kind: :pin).
        function(id: 0, last_slot: 3) { #{code.(0...15)} }
        function(id: 1, last_slot: 0) { #{code.(15..)} }
      }
    DL
    assert_equal [:p], m.rows(:admitted).map(&:prog)
    assert_equal [[0, 0, :pin, 0], [0, 6, :bus, 1]], m.rows(:device_call).map { [_1.fn, _1.pc, _1.kind, _1.number] }.sort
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
