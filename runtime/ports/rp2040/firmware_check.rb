# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The link check of an RP2040 firmware, run on its linked ELF.  Three rules, beside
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
# helper_origin  Every run-time ABI helper the firmware holds, and every
#   other name the run-time library defines, the memory functions aside,
#   comes from the library its build qualified the floating-point helpers of,
#   and the link wraps no helper: a helper of another library, or one of
#   pico-sdk's or the firmware's own, computes with code that no vector ran
#   through.
#
#   ruby firmware_check.rb OBJDUMP NM FIRMWARE MAP LIBRARY
#
# OBJDUMP and NM are llvm-objdump and llvm-nm, MAP the linker's map of the
# firmware and LIBRARY the qualified run-time library as the link named it.  Findings go to standard error, one
# per line, with exit 1.
module FirmwareCheck
  # The linker's range-extension thunk names its target.
  THUNK = /\A__Thumbv6M\w*LongThunk_(.+)\z/
  FLASH_ROUTINE = /(\A|_)flash_|\Arom_(func|funcs|data|table)_lookup\z/
  HELPER = /\A(__wrap_)?__aeabi_/
  MEMORY = /\A(__aeabi_)?mem/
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

  # The helpers the map places from another input than the library.  A
  # line of the map states an address, a load address, a size, an alignment
  # and either an input section, "FILE:(SECTION)", or a symbol of the one
  # above it.
  def self.helper_origins(nm, elf, map, library)
    own = run(nm, "--defined-only", "--extern-only", library).lines.filter_map { |line| line.split[2] }.to_h { [_1, true] }
    held = all_names(nm, elf).uniq.select { own[_1] || _1.match?(HELPER) }.grep_v(MEMORY)
    origins = {}
    input = nil
    File.foreach(map, chomp: true) do |line|
      text = line[/\A *\h+ +\h+ +\h+ +\d+ +(\S.*)\z/, 1] or next
      if text.end_with?(")") then input = text[/\A(.+):\(.+\)\z/, 1]
      elsif held.include?(text) then origins[text] = input
      end
    end
    held.reject { origins[_1]&.start_with?("#{library}(") }
        .map { "helper_origin: #{_1} comes from #{origins[_1] || 'no input of the map'}" }
  end

  def self.check(objdump, nm, elf, map, library)
    findings = all_names(nm, elf).grep(FLASH_ROUTINE).uniq.map do |name|
      "no_flash_routine: the firmware links #{name}"
    end
    functions = functions(objdump, elf)
    by_address = symbols(nm, elf).select { |name, _, type| type.match?(/[TtWw]/) && functions.key?(name) }
                                 .to_h { |name, address, _| [address, name] }
    findings + boot_calls(functions) + boot_vectors(functions, vectors(objdump, elf, by_address)) +
      helper_origins(nm, elf, map, library)
  end

  def self.run(*argv)
    out = IO.popen(argv, &:read)
    abort "firmware_check.rb: #{argv.first} failed" unless $?.success?
    out
  end

  def self.main(argv)
    abort "usage: ruby firmware_check.rb OBJDUMP NM FIRMWARE MAP LIBRARY" unless argv.size == 5
    findings = check(*argv)
    findings.each { |finding| warn "#{argv[2]}: #{finding}" }
    exit(findings.empty? ? 0 : 1)
  end
end

FirmwareCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
