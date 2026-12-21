# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The HP port's check that no code stores to the MRAM range, run on the
# runtime archive, the port's libraries and each linked firmware.  MRAM
# holds the boot table and the images the Secure Enclave loads, and only
# the attended setup writes it, so a store there from a firmware is a
# write the setup did not make.
#
# A store reaches MRAM through an address that is either a symbol's, which
# the link cannot give (its memories are ITCM and DTCM alone, alif_hp.ld),
# or a constant the code builds.  This check finds the second: within each
# function, in order, it follows the constants that movw and movt, a move
# of an immediate and a load from a literal pool put in a register, and
# refuses a store whose base register holds an address in MRAM's range.  A
# register's constant is forgotten when an instruction writes the register
# and, for the caller-saved registers, at a call.  An address that code
# computes from data is not followed: the runtime is handed its memory and
# the port names its addresses as constants, which is what this sees.
#
#   ruby store_check.rb OBJDUMP FILE...
#
# OBJDUMP is llvm-objdump; each FILE an ELF, an object or an archive.
# Findings go to standard error, one per line, with exit 1.
module StoreCheck
  # MRAM's region in the global memory map, from 0x8000_0000 for 48 MB
  # (Alif's E3 hardware reference manual, AHRM0007 v2.11, Table 9-1).
  MRAM = (0x8000_0000...0x8300_0000)
  FUNCTION = /\A\h+ <(.+)>:\z/
  # An instruction: its address, its mnemonic and its operands.
  INSTRUCTION = /\A\s*(\h+):\s+(\S+)\s*(.*)\z/
  STORE = /\A(str|stm|stl|vstr|vstm|vst)/
  CALL = /\Abl/
  CALLER_SAVED = %w[r0 r1 r2 r3 r12 lr].freeze
  REGISTER = /\A(r\d+|sb|sl|fp|ip|lr)\b/

  def self.value(text)
    Integer(text.delete_prefix("#"))
  end

  # The words of every literal pool, by address: a disassembly prints them
  # as .word directives within the code.
  def self.words(lines)
    lines.filter_map do |line|
      m = INSTRUCTION.match(line) or next
      [m[1].hex, value(m[3])] if m[2] == ".word"
    end.to_h
  end

  # The address a store's operands name when its base register holds a
  # known constant, or nil.
  def self.target(operands, known)
    base = operands[/\[(\w+)/, 1] || operands[/\A(\w+)!?,/, 1]
    return nil unless base && known.key?(base)

    offset = operands[/\[\w+,\s*#(-?0x\h+|-?\d+)\]/, 1]
    known[base] + (offset ? value(offset) : 0)
  end

  def self.track(mnemonic, operands, known, words)
    destination = operands[REGISTER, 1]
    case mnemonic
    when /\Amovw/
      known[destination] = value(operands[/#(\S+)\z/, 1])
    when /\Amovt/
      low = known[destination]
      known.delete(destination)
      known[destination] = (low & 0xffff) | (value(operands[/#(\S+)\z/, 1]) << 16) if low
    when /\Amovs?(\.w)?\z/
      immediate = operands[/,\s*#(\S+)\z/, 1]
      immediate ? known[destination] = value(immediate) & 0xffff_ffff : known.delete(destination)
    when /\Aldr(\.w)?\z/
      literal = operands[/\[pc.*@\s*0x(\h+)/, 1]
      word = literal && words[literal.hex]
      word ? known[destination] = word : known.delete(destination)
    when CALL
      CALLER_SAVED.each { |r| known.delete(r) }
    else
      operands[/\{([^}]*)\}/, 1]&.split(",")&.each { |r| known.delete(r.strip) }
      known.delete(destination) if destination
    end
  end

  def self.findings(lines)
    words = words(lines)
    function = nil
    known = {}
    lines.each_with_object([]) do |line, found|
      if (m = FUNCTION.match(line))
        function = m[1]
        known = {}
        next
      end
      m = INSTRUCTION.match(line) or next
      address, mnemonic, operands = m[1], m[2], m[3].sub(/\s*@.*\z/, "")
      if STORE.match?(mnemonic)
        to = target(operands, known)
        found << format("%s at 0x%s: %s stores to 0x%08x, in the MRAM range",
                        function, address, mnemonic, to) if to && MRAM.cover?(to)
      else
        track(mnemonic, m[3], known, words)
      end
    end
  end

  def self.main(argv)
    objdump, *files = argv
    abort "usage: store_check.rb OBJDUMP FILE..." if objdump.nil? || files.empty?
    found = files.flat_map do |file|
      out = IO.popen([objdump, "-d", "--no-show-raw-insn", "--print-imm-hex", file], &:read)
      abort "store_check.rb: #{objdump} failed on #{file}" unless $?.success?
      findings(out.lines(chomp: true)).map { |f| "#{File.basename(file)}: #{f}" }
    end
    found.each { |f| warn f }
    exit(found.empty? ? 0 : 1)
  end
end

StoreCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
