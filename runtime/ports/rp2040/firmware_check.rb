# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The link check of an RP2040 firmware, run on its linked ELF.  Two rules, beside
# the stack bound that the M-profile ports share (stack_bound.rb):
#
# no_flash_routine  The firmware links no flash routine: no symbol of
#   pico-sdk's or the boot ROM's flash code (a name holding "flash_") and
#   none of pico-sdk's generic boot ROM lookups, through which one could be
#   fetched.  The stage 2's setup stays the only flash command, so a loaded
#   image's bytes never change while the firmware runs.
#
# boot_calls  Phases 1 and 2 of startup run from flash before the copy to
#   SRAM, so the reset and HardFault vectors name code in .boot, and code
#   in .boot calls only code in .boot, the boot ROM, and the entry of phase
#   3, which runs after the copy.  A call through one of the linker's thunks
#   counts as a call of its target.
#
#   ruby firmware_check.rb OBJDUMP NM FIRMWARE
#
# OBJDUMP and NM are llvm-objdump and llvm-nm.  Findings go to standard error, one
# per line, with exit 1.
module FirmwareCheck
  # The linker's range-extension thunk names its target.
  THUNK = /\A__Thumbv6M\w*LongThunk_(.+)\z/
  FLASH_ROUTINE = /(\A|_)flash_|\Arom_(func|funcs|data|table)_lookup\z/
  VECTORS = ".vectors"
  BOOT = ".boot"
  PHASE_THREE = "phase_three"

  # A function of the disassembly: the functions it calls by name, and the
  # section that holds it.
  Function = Struct.new(:name, :callees, :section)

  def self.symbols(nm, elf)
    out = run(nm, "--defined-only", elf)
    out.lines.filter_map do |line|
      address, type, name = line.split
      [name, Integer(address, 16), type] if name
    end
  end

  def self.all_names(nm, elf)
    run(nm, elf).lines.filter_map { |line| line.split.last }
  end

  # Each function of the disassembly, keyed by name.  A call through a
  # register names no function; the stack bound refuses those it does not know.
  def self.functions(objdump, elf)
    functions = {}
    current = nil
    section = nil
    run(objdump, "-d", "--no-show-raw-insn", elf).each_line do |line|
      if (m = line.match(/\ADisassembly of section (\S+):/))
        section = m[1]
      elsif (m = line.match(/\A\h+ <(.+)>:\s*\z/))
        current = functions[m[1]] = Function.new(m[1], [], section)
      elsif current && (m = line.match(/\A\s*\h+:\s+(?:bl|b|b\.w)\s.*<([^>+]+)>/))
        current.callees << m[1] unless m[1] == current.name
      end
    end
    functions
  end

  # The calls out of .boot that are neither to .boot nor to the entry of
  # phase 3.
  def self.boot_calls(functions)
    functions.values.select { |f| f.section == BOOT }.flat_map do |function|
      function.callees.uniq.filter_map do |callee|
        target = callee[THUNK, 1] || callee
        next if target == PHASE_THREE || functions[target]&.section == BOOT

        "boot_calls: #{function.name} calls #{target}, which is not in #{BOOT}"
      end
    end
  end

  # The vectors that run before the copy, reset and HardFault, when the
  # code they name is not in .boot.
  def self.boot_vectors(functions, entries)
    { "reset" => entries[0], "HardFault" => entries[2] }.filter_map do |vector, name|
      next if functions[name]&.section == BOOT

      "boot_calls: the #{vector} vector names #{name}, which is not in #{BOOT}"
    end
  end

  # The names of the vector table's entries after the initial stack
  # pointer, in the table's order.
  def self.vectors(objdump, elf, by_address)
    words = run(objdump, "-s", "-j", VECTORS, elf).lines.flat_map do |line|
      m = line.match(/\A\s*\h+ ((?:\h{1,8} ?){1,4})/)
      m ? m[1].split.map { |word| [word].pack("H*").unpack1("V") } : []
    end
    words.drop(1).map { |address| by_address.fetch(address & ~1) }
  end

  def self.check(objdump, nm, elf)
    findings = all_names(nm, elf).grep(FLASH_ROUTINE).uniq.map do |name|
      "no_flash_routine: the firmware links #{name}"
    end
    functions = functions(objdump, elf)
    by_address = symbols(nm, elf).select { |name, _, type| type.match?(/[TtWw]/) && functions.key?(name) }
                                 .to_h { |name, address, _| [address, name] }
    findings + boot_calls(functions) + boot_vectors(functions, vectors(objdump, elf, by_address))
  end

  def self.run(*argv)
    out = IO.popen(argv, &:read)
    abort "firmware_check.rb: #{argv.first} failed" unless $?.success?
    out
  end

  def self.main(argv)
    abort "usage: ruby firmware_check.rb OBJDUMP NM FIRMWARE" unless argv.size == 3
    findings = check(*argv)
    findings.each { |finding| warn "#{argv.last}: #{finding}" }
    exit(findings.empty? ? 0 : 1)
  end
end

FirmwareCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
