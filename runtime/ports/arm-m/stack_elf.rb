# frozen_string_literal: true

# SPDX-License-Identifier: BSD-2-Clause
#
# The reader of the linked ELF for the whole-program stack bound.  The file
# is untrusted: every offset and count is checked and every table bounded.

module StackBound
  class Error < StandardError; end

  MAX_INPUT_BYTES = 64 * 1024 * 1024
  MAX_SECTIONS = 4096
  MAX_SYMBOLS = 1_000_000
  MAX_RELOCATIONS = 1_000_000
  MAX_FRAME_BYTES = 1024 * 1024

  Function = Data.define(:name, :start, :size) do
    def finish = start + size
  end

  # The facts of one linked ELF the bound needs: its functions, their
  # frames, the bytes and addresses of its symbols, and the relocations of
  # its loaded image.
  class Elf
    Section = Data.define(:name, :type, :flags, :addr, :offset, :size,
                          :link, :info)
    Symbol = Data.define(:name, :value, :size, :type, :section)
    Relocation = Data.define(:place, :kind, :symbol)

    SYMTAB = 2
    RELA = 4
    NOBITS = 8
    REL = 9
    ALLOC = 2
    EXECINSTR = 4
    WRITE = 1
    OBJECT = 1
    FUNC = 2
    SECTION = 3
    UNDEFINED = 0

    # code is the names of the sections that the port's link gives its code.
    def initialize(bytes, code:)
      raise Error, "ELF larger than #{MAX_INPUT_BYTES} bytes" if bytes.bytesize > MAX_INPUT_BYTES

      @bytes = bytes
      check_header
      @sections = read_sections
      @code = @sections.select { |s| code.include?(s.name) }
      @symtab = @sections.index { |s| s.type == SYMTAB }
      @symbols = read_symbols
    end

    # Where the image and the port's sections of code disagree, as pairs of a
    # rule and a detail.
    def misplaced_code
      holding = @sections.select { |s| loaded?(s) && s.size.positive? && (s.flags & EXECINSTR).positive? }
      outside = @symbols.select { |s| s.type == FUNC && s.section != UNDEFINED && !code?(s) }
      objects = @symbols.select { |s| s.type == OBJECT && code?(s) }
      (holding - @code).map { |s| [:unnamed_code, "section #{s.name} holds instructions, and the port names it as no code"] } +
        outside.map { |s| [:unnamed_code, "function #{s.name} lies in no section that the port names as code"] } +
        (@code.select { |s| s.size.positive? } - holding).map { |s| [:unread_code, "section #{s.name} is not marked as instructions, so nothing reads its calls"] } +
        @code.select { |s| (s.flags & WRITE).positive? }.map { |s| [:writable_code, "section #{s.name} is writable"] } +
        objects.map { |s| [:data_in_code, "object #{s.name} lies in a section of code"] }
    end

    # The functions by start.  The run-time library's assembly and the linker
    # give some entry points no size; such a function runs to the next one's
    # start or its section's end.
    def functions
      starts = @symbols.select { |s| s.type == FUNC }
                       .group_by { |s| s.value & ~1 }
                       .map { |start, all| [start, all.max_by(&:size)] }.sort_by(&:first)
      starts.each_with_index.filter_map do |(start, symbol), i|
        size = symbol.size.positive? ? symbol.size : [starts[i + 1]&.first, section_end(symbol)].compact.min - start
        Function.new(name: symbol.name, start:, size:) if size.positive?
      end
    end

    # How many names the image gives the function at an address.
    def names_of_function(start)
      @symbols.count { |s| s.type == FUNC && s.value & ~1 == start }
    end

    def fetch_symbol(name)
      found = @symbols.select { |s| s.name == name }
      raise Error, "symbol #{name} is #{found.empty? ? 'absent' : 'defined more than once'}" unless found.size == 1

      found.first
    end

    # The one symbol of the name, or nil.
    def symbol(name) = @symbols.any? { _1.name == name } ? fetch_symbol(name) : nil

    # The words of a symbol's initialized contents.
    def words(symbol)
      section = @sections.fetch(symbol.section) { raise Error, "symbol #{symbol.name} has no section" }
      raise Error, "symbol #{symbol.name} has no contents" if section.type == NOBITS
      raise Error, "symbol #{symbol.name} is not a whole number of words" unless (symbol.size % 4).zero?

      at = symbol.value - section.addr
      raise Error, "symbol #{symbol.name} lies outside its section" if at.negative? || at + symbol.size > section.size

      slice(section.offset + at, symbol.size).unpack("V*")
    end

    # The one object of a name when the image holds it and nothing can write
    # it, or nil.
    def constant_table(name)
      found = @symbols.select { |s| s.name == name && s.type == OBJECT }
      return nil unless found.size == 1 && found.first.section < @sections.size

      section = @sections[found.first.section]
      held = loaded?(section) && section.type != NOBITS
      found.first if held && (section.flags & WRITE).zero?
    end

    # The word a relocation resolved, as the linked image holds it.
    def resolved_word(relocation) = word_at(relocation.place)

    # The word of the loaded image at an address.
    def word_at(address)
      section = @sections.find do |s|
        loaded?(s) && s.type != NOBITS && address >= s.addr &&
          address + 4 <= s.addr + s.size
      end
      raise Error, "the word at 0x#{address.to_s(16)} lies in no loaded contents" if section.nil?

      slice(section.offset + address - section.addr, 4).unpack1("V")
    end

    # The frame of each function start, from .stack_sizes: an address word
    # then a ULEB128 size per function.
    def frames
      section = @sections.find { |s| s.name == ".stack_sizes" }
      raise Error, "the ELF has no .stack_sizes section (compile with -fstack-size-section)" if section.nil?

      data = slice(section.offset, section.size)
      at = 0
      frames = {}
      while at < data.bytesize
        raise Error, ".stack_sizes ends inside an entry" if at + 4 > data.bytesize

        address = data.byteslice(at, 4).unpack1("V") & ~1
        size, at = uleb128(data, at + 4)
        raise Error, "frame of #{size} bytes at 0x#{address.to_s(16)} exceeds #{MAX_FRAME_BYTES}" if size > MAX_FRAME_BYTES

        frames[address] = [frames.fetch(address, 0), size].max
      end
      frames
    end

    # The relocations the linker resolved in the loaded image, from the
    # REL sections --emit-relocs keeps: one per place, with its kind and
    # its symbol.  The relocations of sections that are not loaded (debug
    # information, .stack_sizes) put nothing into the image and are left
    # out.  A relocation table that is itself loaded is a dynamic one,
    # which a static firmware has none of.
    def relocations = @relocations ||= read_all_relocations

    # Whether a symbol lies in a section of code.
    def code?(symbol)
      symbol.section < @sections.size && @code.include?(@sections[symbol.section])
    end

    # Whether an address lies in a section of code.
    def in_code?(address) = @code.any? { |s| address >= s.addr && address < s.addr + s.size }

    # The name of the loaded section that holds an address, or nil.
    def section_at(address)
      @sections.find { |s| loaded?(s) && address >= s.addr && address < s.addr + s.size }&.name
    end

    def section_symbol?(symbol) = symbol.type == SECTION

    private

    def section_end(symbol) = @sections[symbol.section]&.then { |s| s.addr + s.size }

    def read_all_relocations
      tables = @sections.select { |s| s.type == REL || s.type == RELA }
                        .select { |table| loaded?(relocated(table)) }
      if tables.empty?
        raise Error, "the ELF has no relocation sections for its loaded " \
                     "image (link with --emit-relocs)"
      end
      count = tables.sum { |table| table.size / 8 }
      if count > MAX_RELOCATIONS
        raise Error, "#{count} relocations exceed #{MAX_RELOCATIONS}"
      end

      tables.flat_map { |table| read_relocations(table) }
    end

    # The section a relocation table applies to.
    def relocated(table)
      return @sections[table.info] if table.info < @sections.size

      raise Error, "#{table.name} applies to section #{table.info}, " \
                   "which the ELF does not hold"
    end

    def loaded?(section) = (section.flags & ALLOC).positive?

    def read_relocations(table)
      if loaded?(table)
        raise Error, "#{table.name} is a loaded, dynamic relocation table"
      end
      if table.type == RELA
        raise Error, "#{table.name} holds RELA relocations; " \
                     "the stack bound reads only REL"
      end
      unless table.link == @symtab
        raise Error, "#{table.name} uses section #{table.link} " \
                     "as its symbol table, not the symbol table"
      end
      unless (table.size % 8).zero?
        raise Error, "#{table.name} is not a whole number of entries"
      end

      words = slice(table.offset, table.size).unpack("V*")
      words.each_slice(2).map do |place, info|
        Relocation.new(place:, kind: info & 0xff,
                       symbol: symbol_at(info >> 8, table, place))
      end
    end

    def symbol_at(index, table, place)
      return @symbols[index - 1] if index.between?(1, @symbols.size)

      raise Error, "#{table.name} at 0x#{place.to_s(16)} names symbol " \
                   "#{index}, which the symbol table does not hold"
    end

    def check_header
      raise Error, "not a 32-bit little-endian ELF" unless @bytes.byteslice(0, 6) == "\x7fELF\x01\x01".b
      raise Error, "not an Arm ELF" unless slice(18, 2).unpack1("v") == 40
    end

    def slice(offset, size)
      raise Error, "ELF read of #{size} bytes at #{offset} is out of bounds" if offset.negative? || size.negative? || offset + size > @bytes.bytesize

      @bytes.byteslice(offset, size)
    end

    def read_sections
      shoff = slice(32, 4).unpack1("V")
      shentsize, shnum, shstrndx = slice(46, 6).unpack("vvv")
      raise Error, "section header size #{shentsize} is not 40" unless shentsize == 40
      raise Error, "#{shnum} sections exceed #{MAX_SECTIONS}" if shnum > MAX_SECTIONS
      raise Error, "section name table #{shstrndx} out of range" unless shstrndx < shnum

      raw = (0...shnum).map { |i| slice(shoff + i * 40, 40).unpack("V10") }
      names = raw[shstrndx]
      raw.map do |name, type, flags, addr, offset, size, link, info|
        Section.new(name: string(names[4], names[5], name), type:, flags:, addr:,
                    offset: type == NOBITS ? 0 : offset, size:, link:, info:)
      end
    end

    def read_symbols
      raise Error, "the ELF has no symbol table" if @symtab.nil?

      table = @sections[@symtab]
      raise Error, "symbol table's string table out of range" unless table.link < @sections.size

      strings = @sections[table.link]
      count = table.size / 16
      raise Error, "#{count} symbols exceed #{MAX_SYMBOLS}" if count > MAX_SYMBOLS

      (1...count).map do |i|
        name, value, size, info, _other, shndx = slice(table.offset + i * 16, 16).unpack("VVVCCv")
        Symbol.new(name: string(strings.offset, strings.size, name), value:, size:,
                   type: info & 0xf, section: shndx)
      end
    end

    def string(table_offset, table_size, at)
      raise Error, "string at #{at} outside its table" if at >= table_size && table_size.positive?

      text = slice(table_offset + at, [table_size - at, 4096].min)
      text[0, text.index("\0") || raise(Error, "string at #{at} is not terminated")]
    end

    def uleb128(data, at)
      value = 0
      5.times do |i|
        raise Error, ".stack_sizes ends inside a size" if at >= data.bytesize

        byte = data.getbyte(at)
        at += 1
        value |= (byte & 0x7f) << (7 * i)
        return [value, at] if byte < 0x80
      end
      raise Error, ".stack_sizes holds a size longer than 5 bytes"
    end
  end
end
