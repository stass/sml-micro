# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The link check of an RP2040 firmware, run on its linked ELF.  Three rules:
#
# no_flash_routine  The firmware links no flash routine: no symbol of
#   pico-sdk's or the boot ROM's flash code (a name holding "flash_") and
#   none of pico-sdk's generic boot ROM lookups, through which one could be
#   fetched.  The stage 2's setup stays the only flash command, so a loaded
#   image's bytes never change while the firmware runs.
#
# stack_bound  The main stack holds the deepest path the code can take:
#   the deepest call path from reset, plus, for every handler the vector
#   table names, an exception frame (eight words and one of alignment) and
#   the handler's own deepest path, as if every handler could nest above
#   the others.  A function's frame is what its pushes and immediate
#   subtractions from sp take, summed over its body.  FILE lists the
#   functions that make indirect calls ("callers: NAME...") and those that
#   such a call may reach ("targets: NAME..."); each caller counts as
#   calling every target, and in a firmware that links one, every name must
#   be linked.  An indirect call in any other function, a
#   recursion, or a write to sp other than those makes the bound unknown
#   and is refused, naming the function.
#
# boot_calls  Phases 1 and 2 of startup run from flash before the copy to
#   SRAM, so the reset and HardFault vectors name code in .boot, and code
#   in .boot calls only code in .boot, the boot ROM, and the entry of phase
#   3, which runs after the copy.  A call through one of the linker's thunks
#   counts as a call of its target.
#
#   ruby firmware_check.rb [--report] [--indirect FILE] OBJDUMP NM FIRMWARE
#
# OBJDUMP and NM are llvm-objdump and llvm-nm.  With --report, every linked
# function's frame and deepest path are printed.  Findings go to standard
# error, one per line, with exit 1.
module FirmwareCheck
  # The exception frame on Armv6-M: r0-r3, r12, lr, pc, xPSR, and one word
  # when the stack pointer is realigned.
  EXCEPTION_FRAME_BYTES = 9 * 4
  # The linker's range-extension thunk names its target.
  THUNK = /\A__Thumbv6M\w*LongThunk_(.+)\z/
  FLASH_ROUTINE = /(\A|_)flash_|\Arom_(func|funcs|data|table)_lookup\z/
  STACK_TOP = "smlm_rp2040_stack_top"
  SRAM_BASE = 0x2000_0000
  VECTORS = ".vectors"
  BOOT = ".boot"
  PHASE_THREE = "phase_three"

  # The calls into the boot ROM, by the function that makes them, with the
  # stack the ROM's code may take: the reboot into BOOTSEL and its table
  # lookup, a few calls deep, which never return.
  ROM_CALLS = { "enter_bootsel" => 256 }.freeze
  BOOT_ROM = "(the boot ROM)"

  # A function of the disassembly: its frame, callees, indirect calls and
  # branches by register, those whose targets are not known,
  # whether it computes a branch target from its own address (a jump within
  # its body, as the run-time library's division does), what makes its
  # stack use unknown, and the section that holds it.
  Function = Struct.new(:name, :frame, :callees, :calls, :jumps, :computes_jump, :unknown, :section) do
    def findings
      jumps_out = computes_jump ? [] : jumps.map { |reg| "an indirect branch (bx #{reg})" }
      calls_out = calls.map { |reg| "an indirect call (blx #{reg})" }
      (unknown + calls_out + jumps_out).map { |what| "#{name}: #{what}" }
    end

    # Takes targets as what its indirect calls and branches reach.
    def reach(targets)
      callees.concat(targets)
      calls.clear
      jumps.clear
    end
  end

  # The callers and the targets that an indirect-calls file lists.
  def self.indirect_calls(path)
    lists = { "callers" => [], "targets" => [] }
    File.foreach(path, chomp: true) do |line|
      next if line.empty? || line.start_with?("#")

      list, names = line.split(": ", 2)
      abort "firmware_check.rb: #{path}: neither callers nor targets: #{line}" unless lists.key?(list) && names
      lists[list].concat(names.split)
    end
    lists.values
  end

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

  # Each function of the disassembly, keyed by name.
  def self.functions(objdump, elf)
    functions = {}
    ROM_CALLS.each_value { |bytes| functions[BOOT_ROM] = Function.new(BOOT_ROM, bytes, [], [], [], false, [], nil) }
    current = nil
    section = nil
    run(objdump, "-d", "--no-show-raw-insn", elf).each_line do |line|
      if (m = line.match(/\ADisassembly of section (\S+):/))
        section = m[1]
      elsif (m = line.match(/\A\h+ <(.+)>:\s*\z/))
        current = functions[m[1]] = Function.new(m[1], 0, [], [], [], false, [], section)
      elsif current && (m = line.chomp.match(/\A\s*\h+:\s+(\S+)\s*(.*)\z/))
        instruction(current, m[1], m[2].strip)
      end
    end
    functions
  end

  # Adds one instruction's effect to function.
  def self.instruction(function, op, args)
    case op
    when "push"
      function.frame += 4 * args.count(",").succ
    when "sub"
      if (m = args.match(/\Asp, (?:sp, )?#(0x\h+|\d+)\z/))
        function.frame += Integer(m[1])
      end
    when "bl"
      target = args[/<([^>+]+)>/, 1]
      function.callees << target if target
    when "b", "b.w"
      target = args[/<([^>+]+)>/, 1]
      function.callees << target if target && target != function.name
    when "blx"
      if ROM_CALLS.key?(function.name)
        function.callees << BOOT_ROM
      else
        function.calls << args
      end
    when "adr"
      function.computes_jump = true
    when "bx"
      function.jumps << args unless args == "lr"
    when "msr"
      function.unknown << "a write to the stack pointer (#{op} #{args})" if args.match?(/\A[mp]sp/)
    when "mov", "add"
      function.unknown << "a write to sp (#{op} #{args})" if args.match?(/\Asp, (?!sp, #|#)/)
    end
  end

  # The deepest path from name in bytes, or the findings that leave it
  # unknown.
  def self.depth(functions, name, path = [], memo = {})
    return memo[name] if memo.key?(name)

    target = name[THUNK, 1]
    function = functions[name]
    return [0, ["#{path.join(' -> ')} -> #{name}: no such function"]] unless function
    if path.include?(name)
      return [0, ["recursion: #{(path + [name]).join(' -> ')}"]]
    end

    callees = function.callees + (target ? [target] : [])
    findings = function.findings
    deepest = callees.uniq.map { |callee| depth(functions, callee, path + [name], memo) }
    findings.concat(deepest.flat_map(&:last))
    memo[name] = [function.frame + (deepest.map(&:first).max || 0), findings]
  end

  # The calls out of .boot that are neither to .boot, the boot ROM nor the
  # entry of phase 3.
  def self.boot_calls(functions)
    functions.values.select { |f| f.section == BOOT }.flat_map do |function|
      function.callees.uniq.filter_map do |callee|
        target = callee[THUNK, 1] || callee
        next if [BOOT_ROM, PHASE_THREE].include?(target) || functions[target]&.section == BOOT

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

  def self.check(objdump, nm, elf, report, indirect)
    findings = all_names(nm, elf).grep(FLASH_ROUTINE).uniq.map do |name|
      "no_flash_routine: the firmware links #{name}"
    end
    symbols = symbols(nm, elf)
    functions = functions(objdump, elf)
    callers, targets = indirect
    if callers.any? { |name| functions.key?(name) }
      missing = (callers + targets).reject { |name| functions.key?(name) }
      findings.concat(missing.map { |name| "stack_bound: indirect calls: #{name} is listed and not linked" })
      callers.each { |name| functions[name]&.reach(targets & functions.keys) }
    end
    findings.concat(boot_calls(functions))
    by_address = symbols.select { |name, _, type| type.match?(/[TtWw]/) && functions.key?(name) }
                        .to_h { |name, address, _| [address, name] }
    entries = vectors(objdump, elf, by_address)
    findings.concat(boot_vectors(functions, entries))
    reset = entries.first
    handlers = entries.drop(1).uniq
    memo = {}
    thread, thread_findings = depth(functions, reset, [], memo)
    handler_depths = handlers.map { |handler| depth(functions, handler, [], memo) }
    bound = thread + handler_depths.sum { |bytes, _| EXCEPTION_FRAME_BYTES + bytes }
    stack = symbols.find { |name, _, _| name == STACK_TOP }&.at(1).to_i - SRAM_BASE
    findings.concat((thread_findings + handler_depths.flat_map(&:last)).uniq.map { |f| "stack_bound: #{f}" })
    if bound > stack
      findings << "stack_bound: the deepest path takes #{bound} bytes; the stack has #{stack}"
    end
    if report
      functions.values.sort_by(&:name).each do |f|
        puts format("%6d frame %6d deepest  %s", f.frame, memo.fetch(f.name, [0]).first, f.name)
      end
      puts "stack bound #{bound} of #{stack} bytes: reset #{reset} #{thread}, " \
           "handlers #{handlers.zip(handler_depths.map(&:first)).map { |h, d| "#{h} #{d}" }.join(', ')}"
    end
    findings
  end

  def self.run(*argv)
    out = IO.popen(argv, &:read)
    abort "firmware_check.rb: #{argv.first} failed" unless $?.success?
    out
  end

  def self.main(argv)
    report = !argv.delete("--report").nil?
    at = argv.index("--indirect")
    indirect = at ? indirect_calls(argv.slice!(at, 2).last) : [[], []]
    abort "usage: ruby firmware_check.rb [--report] [--indirect FILE] OBJDUMP NM FIRMWARE" unless argv.size == 3
    objdump, nm, elf = argv
    findings = check(objdump, nm, elf, report, indirect)
    findings.each { |finding| warn "#{elf}: #{finding}" }
    exit(findings.empty? ? 0 : 1)
  end
end

FirmwareCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
