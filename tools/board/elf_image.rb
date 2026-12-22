# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# What a board runner reads of a firmware's ELF: a 32-bit little-endian Arm
# file's loadable segments, the bytes they load, and where a named symbol's
# bytes lie. The file is read strictly and within its own size; anything
# that does not fit raises Malformed.
class ElfImage
  class Malformed < StandardError; end

  BYTES = 16 * 1024 * 1024 # the largest file read
  PT_LOAD = 1
  SHT_SYMTAB = 2
  ARM = 40
  SYMBOL_BYTES = 16

  Segment = Data.define(:index, :offset, :vaddr, :paddr, :filesz, :memsz) do
    # Whether the segment lies wholly within one of ranges, where it is
    # loaded and where it runs.
    def loaded_within?(ranges) = covered?(ranges, paddr, filesz)
    def runs_within?(ranges) = covered?(ranges, vaddr, memsz)

    def to_s = format("segment %d (at 0x%08x, loaded at 0x%08x)", index, vaddr, paddr)

    private

    def covered?(ranges, start, size)
      size.zero? || ranges.any? { _1.cover?(start) && start + size <= _1.end }
    end
  end

  attr_reader :segments

  def initialize(bytes)
    raise Malformed, "the ELF is larger than #{BYTES} bytes" if bytes.bytesize > BYTES

    @bytes = bytes.b.freeze
    raise Malformed, "not a 32-bit little-endian ELF" unless @bytes.start_with?("\x7fELF\x01\x01".b) && @bytes.bytesize >= 52
    raise Malformed, "not an Arm ELF" unless field(18, 2, "v") == [ARM]

    @segments = read_segments.freeze
  end

  # The first segment loaded outside loads or running outside runs, or nil.
  def stray(loads:, runs:) = segments.find { !(_1.loaded_within?(loads) && _1.runs_within?(runs)) }

  # The bytes the segments load into range, zero where none does.
  def loaded(range)
    segments.reject { _1.filesz.zero? }.each_with_object("\0".b * range.size) do |segment, image|
      raise Malformed, "#{segment} is loaded outside the range" unless segment.loaded_within?([range])

      image[segment.paddr - range.begin, segment.filesz] = slice(segment.offset, segment.filesz)
    end
  end

  # The address the one symbol of this name marks.
  def address(name) = symbol(name).first

  # The load address of the size bytes the one symbol of this name marks.
  def load_address(name, size)
    value, bytes = symbol(name)
    raise Malformed, "#{name} is of #{bytes} bytes, not #{size}" unless bytes == size

    home = segments.find { value >= _1.vaddr && value + size <= _1.vaddr + _1.filesz }
    raise Malformed, "#{name} is in no loaded segment" unless home

    home.paddr + (value - home.vaddr)
  end

  private

  def slice(offset, size)
    raise Malformed, "#{size} bytes at #{offset} pass the file's end" if offset + size > @bytes.bytesize

    @bytes.byteslice(offset, size)
  end

  def field(offset, size, form) = slice(offset, size).unpack(form)

  # count records of size bytes at offset, as strings.
  def table(offset, size, count) = slice(offset, size * count).then { |t| Array.new(count) { |i| t.byteslice(i * size, size) } }

  def read_segments
    offset, = field(28, 4, "V")
    size, count = field(42, 4, "vv")
    raise Malformed, "program headers of #{size} bytes" unless size == 32

    table(offset, size, count).each_with_index.filter_map do |header, index|
      type, from, vaddr, paddr, filesz, memsz = header.unpack("V6")
      Segment.new(index:, offset: from, vaddr:, paddr:, filesz:, memsz:) if type == PT_LOAD
    end
  end

  # The value and size of the one symbol of this name.
  def symbol(name)
    found = symbols(name)
    raise Malformed, "#{found.size} symbols named #{name}" unless found.size == 1

    found.first
  end

  # [value, size] of every symbol of this name.
  def symbols(name)
    offset, = field(32, 4, "V")
    size, count = field(46, 4, "vv")
    raise Malformed, "section headers of #{size} bytes" unless size == 40

    sections = table(offset, size, count).map { _1.unpack("V10") }
    symtab = sections.find { _1[1] == SHT_SYMTAB } or raise Malformed, "no symbol table"
    names = sections[symtab[6]] or raise Malformed, "no symbol names"
    strings = slice(names[4], names[5])
    wanted = "#{name}\0".b
    table(symtab[4], SYMBOL_BYTES, symtab[5] / SYMBOL_BYTES).filter_map do |symbol|
      at, value, bytes = symbol.unpack("V3")
      [value, bytes] if strings.byteslice(at, wanted.bytesize) == wanted
    end
  end
end
