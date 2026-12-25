#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Makes the file that a person drags onto a board in its loader: the ready-made
# firmware in the UF2 format, named by the release and the board that the
# firmware's identity line states.
#
#   ruby tools/board/firmware_file.rb --picotool PROGRAM --slot HEADER --out DIR ELF...
#
# HEADER is the generated header of the app slot's format. picotool converts the
# firmware, and the file gets its name only once a reading of it here, which
# shares no code with picotool, finds the firmware's bytes, erased bytes over the
# header's unit of the app slot, zero bytes up to the end of each sector, and
# nothing else. The files that DIR held before go first, so it never holds one
# that this run did not make.
#
# The chip's loader writes a block's 256 bytes at the block's address, but it
# decides when to erase by the block's number, once for each sixteen numbers. So
# blocks 16n to 16n + 15 must be the pages of one sector, in order.

require "fileutils"
require "optparse"
require "tmpdir"
require_relative "app_slot"
require_relative "elf_image"
require_relative "rp2040_host"
require_relative "target_text"
require_relative "tool_run"

module FirmwareFile
  BLOCK = 512
  PAGE = 256
  SECTOR = 4096
  PAGES = SECTOR / PAGE
  FAMILY = 0xE48BFF56          # the RP2040's
  FAMILY_PRESENT = 0x2000      # the one flag: the family's field holds one
  STARTS = [0x0A324655, 0x9E5D5157].freeze
  END_MARK = 0x0AB16F30
  FLASH = (0x10000000...0x10800000)
  BOARDS = { "KB2040" => "kb2040", "Raspberry Pi Pico" => "pico" }.freeze
  SECONDS = 20

  Refused = Class.new(StandardError)

  module_function

  # What is wrong with the file's bytes, a sentence for each kind of fault, for a
  # firmware of these ranges, [address, bytes] each.
  def findings(file, ranges, slot)
    blocks = Array.new(file.bytesize / BLOCK) { file.byteslice(_1 * BLOCK, BLOCK) }
    return ["it is not whole blocks of #{BLOCK} bytes"] if blocks.empty? || blocks.size * BLOCK != file.bytesize

    pages = {}
    found = blocks.each_with_index.flat_map do |block, index|
      wrong, address = block_findings(block, index, blocks.size)
      wrong << "holds 0x#{address.to_s(16)} twice" if pages.key?(address)
      pages[address] = block.byteslice(32, PAGE)
      wrong.map { "block #{index} #{_1}" }
    end
    found + sector_findings(pages.keys) + content_findings(pages, ranges, slot)
  end

  # One block's own faults, and the address it is for.
  def block_findings(block, index, count)
    *starts, flags, address, size, number, total, family = block.unpack("V8")
    wrong = []
    wrong << "lacks a mark of the format" unless starts == STARTS && block.byteslice(-4, 4).unpack1("V") == END_MARK
    wrong << "has the flags 0x#{flags.to_s(16)}" unless flags == FAMILY_PRESENT
    wrong << "is for the family 0x#{family.to_s(16)}" unless family == FAMILY
    wrong << "holds #{size} bytes" unless size == PAGE
    wrong << "is numbered #{number}" unless number == index
    wrong << "states #{total} blocks of #{count}" unless total == count
    [wrong, address]
  end

  # The sectors that sixteen numbers do not fill in order.
  def sector_findings(addresses)
    addresses.each_slice(PAGES).filter_map do |group|
      whole = Array.new(group.size) { group.first + _1 * PAGE }
      next if group == whole && (group.first % SECTOR).zero?

      "the blocks from 0x#{group.first.to_s(16)} are not one sector"
    end
  end

  # Where the file's pages are not exactly those of the firmware's sectors, and what
  # they do to the slot.
  def content_findings(pages, ranges, slot)
    want = pages_of(ranges)
    differ = (want.keys | pages.keys).reject { pages[_1] == want[_1] }.min
    over = pages.select { |address, _| address >= slot.header_address }.sort
    unit = slot.erased_unit
    erases = over.map(&:last).join == unit && over.first.first == slot.header_address
    [("0x#{differ.to_s(16)} is not as the firmware has it" if differ),
     ("it does not erase the slot's header, or reaches past it" unless erases)].compact
  end

  # The pages of each sector that the ranges touch, zero where no range is.
  def pages_of(ranges)
    sectors = Hash.new { |all, start| all[start] = "\0".b * SECTOR }
    ranges.each do |start, bytes|
      bytes.each_byte.with_index(start) { |byte, at| sectors[at - at % SECTOR].setbyte(at % SECTOR, byte) }
    end
    sectors.flat_map { |start, bytes| Array.new(PAGES) { [start + _1 * PAGE, bytes.byteslice(_1 * PAGE, PAGE)] } }.to_h
  end

  # What the firmware's segments put into flash.
  def ranges_of(elf)
    flash = elf.loaded(FLASH)
    elf.segments.select { _1.filesz.positive? }.map { [_1.paddr, flash[_1.paddr - FLASH.begin, _1.filesz]] }
  end

  # The release and the board's word in the file's name, from the identity line.
  def release_and_board(elf, slot)
    line = elf.loaded(FLASH)[slot.identity_address - FLASH.begin, slot.line_bytes]
    release, board = line.match(/\Asmlmicro \h{8} (\d+(?:\.\d+)+) ([ -~]+)\n/)&.captures
    word = BOARDS[board] or raise Refused, "the firmware names no board that has a file"
    [release, word]
  end

  def picotool(*argv)
    outcome = ToolRun.run(argv, SECONDS)
    raise Refused, "#{argv.first(3).join(' ')}: #{outcome.ending}: #{TargetText.new(outcome.output)}" unless outcome.ok?

    outcome.output
  end

  # The path of the file made of the firmware at path.
  def make(picotool, path, slot, out)
    elf = ElfImage.new(File.binread(path))
    release, board = release_and_board(elf, slot)
    to = File.join(out, "smlmicro-#{release}-#{board}.uf2")
    Dir.mktmpdir("firmware", out) do |dir|
      made = File.join(dir, "made.uf2")
      picotool(picotool, "uf2", "convert", path, made, "--family", "rp2040")
      found = findings(File.binread(made), ranges_of(elf), slot)
      raise Refused, "the file of #{path}: #{found.first(8).join('; ')}" if found.any?

      File.rename(made, to)
    end
    to
  end

  def main(argv)
    options = {}
    OptionParser.new { |o| %i[picotool slot out].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } } }.parse!(argv)
    abort "usage: firmware_file.rb --picotool PROGRAM --slot HEADER --out DIR ELF..." unless options.size == 3 && argv.any?

    out = options[:out]
    FileUtils.mkdir_p(out)
    FileUtils.rm_f(Dir.glob("smlmicro-*.uf2", base: out).map { File.join(out, _1) })
    raise Refused, "picotool is older than #{Rp2040Host::FLOOR.join('.')}" unless
      Rp2040Host.version_fits?(picotool(options[:picotool], "version"))

    slot = AppSlot.new(File.read(options[:slot]))
    argv.each { |path| make(options[:picotool], path, slot, out).then { puts "#{_1}: #{File.size(_1)} bytes" } }
    0
  rescue Refused, ElfImage::Malformed, ToolRun::Unreaped, SystemCallError => e
    warn "firmware_file.rb: #{e.message}"
    1
  end
end

exit FirmwareFile.main(ARGV) if $PROGRAM_NAME == __FILE__
