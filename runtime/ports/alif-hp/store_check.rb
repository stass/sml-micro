# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The HP port's check that no code stores to the MRAM range through a
# constant address, run on every archive and firmware of the build.  MRAM
# holds the boot table and the images the Secure Enclave loads, and only
# the attended setup writes it, so a store there from a firmware is a
# write the setup did not make.
#
# A store reaches MRAM through an address that is either a symbol's, which
# the link cannot give (its memories are ITCM and DTCM alone, alif_hp.ld),
# a constant the code builds, or a value computed from data.  This check
# finds the second.  The rule is per function and ignores the order of
# instructions: a register that any instruction of the function sets to a
# constant in MRAM's range (movw then movt, a move of an immediate, a load
# from a literal pool, conditional or not) taints the register for the
# whole function, and any store whose base is a tainted register is
# refused.  So branches, joins and predication cannot hide one, at the
# price of refusing a function that reuses such a register as a pointer
# elsewhere.  An instruction the disassembler cannot decode is refused
# too, since it could be a store.  A computed address is not followed:
# the runtime is handed its memory and the port names its addresses as
# constants.
#
#   ruby store_check.rb OBJDUMP --build DIR PREFIX
#   ruby store_check.rb OBJDUMP FILE...
#
# OBJDUMP is llvm-objdump.  With --build, every archive and ELF under DIR
# whose name does not start with PREFIX (after a "lib") is checked, which
# leaves the seeds out; otherwise each FILE, an ELF, object or archive.
# Findings go to standard error, one per line, with exit 1.
module StoreCheck
  # MRAM's region in the global memory map, from 0x8000_0000 for 48 MB
  # (Alif's E3 hardware reference manual, AHRM0007 v2.11, Table 9-1).
  MRAM = (0x8000_0000...0x8300_0000)
  # MRAM's base is also the bits of INT32_MIN, which the runtime builds
  # for its conversions and checks and then reuses the register as a
  # pointer, so that one value taints nothing; a store to MRAM's first word
  # through it is not found.
  INT32_MIN = 0x8000_0000
  MEMBER = /\A(\S+):\s+file format/
  SECTION = /\ADisassembly of section (\S+):\z/
  FUNCTION = /\A\h+ <(.+)>:\z/
  # An instruction: its address, its mnemonic and its operands.
  INSTRUCTION = /\A\s*(\h+):\s+(\S+)\s*(.*)\z/
  WORD = /\A\s*(\h+):.*\.word\s+0x(\h+)/
  STORE = /\A(str|stm|stl|vstr|vstm|vst)/
  REGISTER = /\A(r\d+|sb|sl|fp|ip|lr)\b/

  # One decoded line of a function: where it is and what it does.
  Line = Struct.new(:place, :function, :address, :mnemonic, :operands)

  # The lines of every function, and the literal-pool words by place
  # (member, section, address): sections each start at 0 in an object.
  def self.parse(text)
    member = section = function = nil
    words = {}
    lines = []
    text.each_line(chomp: true) do |line|
      if (m = MEMBER.match(line)) then member = m[1]
      elsif (m = SECTION.match(line)) then section = m[1]
      elsif (m = FUNCTION.match(line)) then function = m[1]
      elsif (m = WORD.match(line)) then words[[member, section, m[1].hex]] = m[2].hex
      elsif (m = INSTRUCTION.match(line))
        lines << Line.new([member, section], function, m[1], m[2], m[3])
      end
    end
    [lines, words]
  end

  # The constant an instruction puts in its destination register, or nil.
  # A movt takes the low half of the function's last movw of the register.
  def self.constant(line, low, words)
    immediate = line.operands[/,\s*#(-?0x\h+|-?\d+)\s*(@.*)?\z/, 1]
    case line.mnemonic
    when /\Amovw/ then nil
    when /\Amovt/ then low && ((Integer(immediate) << 16) | (low & 0xffff))
    when /\Amov/ then immediate && (Integer(immediate) & 0xffff_ffff)
    when /\Aldr/
      literal = line.operands[/\[pc.*@\s*0x(\h+)/, 1]
      literal && words[line.place + [literal.hex]]
    end
  end

  # The registers each function sets to an address in MRAM.
  def self.tainted(lines, words)
    lows = {}
    lines.each_with_object(Hash.new { |h, k| h[k] = [] }) do |line, taint|
      destination = line.operands[REGISTER, 1] or next
      if line.mnemonic.start_with?("movw")
        lows[[line.function, destination]] = Integer(line.operands[/#(\S+)\z/, 1])
        next
      end
      value = constant(line, lows[[line.function, destination]], words)
      taint[line.function] << destination if value && MRAM.cover?(value) && value != INT32_MIN
    end
  end

  def self.findings(text)
    lines, words = parse(text)
    taint = tainted(lines, words)
    lines.filter_map do |line|
      if line.mnemonic == "<unknown>"
        "#{line.function} at 0x#{line.address}: an instruction the disassembler cannot decode"
      elsif STORE.match?(line.mnemonic)
        # The base: the register in brackets, or a store-multiple's first operand.
        base = line.operands[/\[(\w+)/, 1] || line.operands[/\A(\w+)!?,/, 1]
        if taint[line.function].include?(base)
          "#{line.function} at 0x#{line.address}: #{line.mnemonic} stores through #{base}, " \
            "which the function sets to an address in the MRAM range"
        end
      end
    end
  end

  def self.files(argv)
    return argv unless argv.first == "--build"

    _, dir, prefix = argv
    Dir.glob(File.join(dir, "**", "*.{a,elf}")).sort.reject do |file|
      File.basename(file).delete_prefix("lib").start_with?(prefix)
    end
  end

  def self.main(argv)
    objdump, *rest = argv
    files = files(rest)
    abort "usage: store_check.rb OBJDUMP (--build DIR PREFIX | FILE...)" if objdump.nil? || files.empty?
    found = files.flat_map do |file|
      out = IO.popen([objdump, "-d", "--mcpu=cortex-m55", "--no-show-raw-insn",
                      "--print-imm-hex", file], &:read)
      abort "store_check.rb: #{objdump} failed on #{file}" unless $?.success?
      findings(out).map { |f| "#{File.basename(file)}: #{f}" }
    end
    found.each { |f| warn f }
    exit(found.empty? ? 0 : 1)
  end
end

StoreCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
