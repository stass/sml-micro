# frozen_string_literal: true

# SPDX-License-Identifier: BSD-2-Clause
#
# The bound of the engine thread's stack in a linked Zephyr firmware:
#
#   ruby thread_stack.rb --objdump PATH --nm PATH --mcpu CPU --code SECTIONS
#       --archive LIBRARY... --targets FILE... --report FILE ELF [IR...]
#
# The graph and its rules are those of the M-profile firmwares' whole-program
# bound (arm-m/stack_bound.rb), over the functions that the engine thread's
# entry reaches and no others.  The runtime's compiler recorded the frames of
# its functions; those of what Zephyr's compiler built are read from their
# code, the sum of all it takes from the stack, whichever path runs.  A call through
# a register needs a table that the IR shows or a line of a target file, and a
# function of the runtime's compiler whose address the image takes needs a line
# that names it as a target.  So a name gone stale is refused, unless another
# line still names the function: the first line's caller then loses it unseen.  The
# kernel's own functions whose addresses are taken are not held to that: the
# lines for its callers rest on reading them.
# Beside the deepest path the thread's stack holds the frame of the kernel's
# function that calls the entry, and one exception frame: handlers run on a
# stack of their own, and a switch keeps the registers it saves elsewhere.
# On a core without a stack limit register the kernel guards the lowest bytes of
# the stack, which the thread cannot use; the glue gives their count as a symbol.
# The board's reset is not followed: the thread makes it before an engine exists, from
# near the top of its stack, and nothing runs behind it.

require_relative "../arm-m/stack_bound"

module ThreadStack
  S = StackBound
  CALLER = "z_thread_entry"
  ENTRY = "engine_thread"
  RESET = "smlm_zephyr_reset_now"
  STACK = "_k_thread_stack_smlmicro"
  GUARD = "smlm_zephyr_stack_guard"

  module_function

  # The flow of every function, and in frames the frame of each that has no
  # record.
  def flows(options, elf, functions, frames, by_function)
    locate = S.locator(functions)
    library = S.archive_functions(options)
    armv6m = S.armv6m?(options.fetch(:mcpu))
    flow = ->(f, derive) { S.flow(f, by_function.fetch(f.start, []), locate, derive:, armv6m:) }
    recorded, others = functions.partition { frames.key?(_1.start) }
    shared, compiled = others.partition { library.include?(_1.name) }
    flows = (recorded + compiled).to_h { [_1.start, flow.call(_1, false)] }
    compiled.each do |f|
      derived = flow.call(f, true)
      frames[f.start] = derived.derived_frame
      flows[f.start] = flows[f.start].with(findings: (flows[f.start].findings + derived.findings).uniq)
    end
    shared.each { flows[_1.start] = flow.call(_1, true) }
    veneers(functions, S.regions(flows, shared.to_set(&:start), frames), elf)
  end

  # The flows with each jump that the linker put in to reach the loop, whose
  # last word is the address it goes to.
  def veneers(functions, flows, elf)
    starts = functions.to_set(&:start)
    flows.merge(functions.select { _1.name.match?(/\A__\w+_veneer\z/) }.to_h do |veneer|
      to = elf.word_at(veneer.finish - 4) & ~1
      raise S::Error, "#{veneer.name} goes to 0x#{to.to_s(16)}, which is no function's start" unless starts.include?(to)

      [veneer.start, flows.fetch(veneer.start).with(jumps: [to], register: [], findings: [])]
    end)
  end

  def targets(flow, function, indirect)
    return [] unless flow.register.intersect?(%i[call jump])

    indirect.targets(function) || []
  end

  # The functions that the one at start reaches, itself among them.
  def reached(start, flows, by_start, indirect)
    seen = Set[start]
    queue = [start]
    until queue.empty?
      at = queue.shift
      flow = flows.fetch(at)
      (flow.calls + flow.jumps + targets(flow, by_start.fetch(at), indirect)).each { queue << _1 if seen.add?(_1) }
    end
    seen
  end

  # The places that hold the address of each recorded function, named by its
  # symbol or by its section's and an offset, which the word has added up.
  def taken(elf, recorded)
    places = Hash.new { |all, start| all[start] = [] }
    elf.relocations.each do |relocation|
      next unless S::ADDRESS_KINDS.include?(relocation.kind)

      symbol = relocation.symbol
      whole = elf.section_symbol?(symbol) && relocation.kind == S::ADDRESS_WORD
      start = (whole ? elf.resolved_word(relocation) : symbol.value) & ~1
      places[start] << relocation.place if (whole || symbol.type == S::Elf::FUNC) && recorded.include?(start)
    end
    places
  end

  # A finding for each function with a record whose address is taken outside the
  # dispatch tables and that no line of a target file names.
  def unnamed(elf, by_start, recorded, indirect, declared)
    tables = indirect.dispatch_tables.map { _1.value...(_1.value + _1.size) }
    named = declared.values.flatten.to_set
    taken(elf, recorded).filter_map do |start, places|
      name = by_start.fetch(start).name
      next if named.include?(name) || places.all? { |at| tables.any? { |table| table.cover?(at) } }

      S::Finding.new(rule: :undeclared_target, detail: "the address of #{name} is taken, but no line of a target file names it")
    end
  end

  # The unlikely part of a function that its compiler placed apart is entered by a
  # jump with the function's frame still held, which a jump here is taken to have
  # released.  One that it split off to inline the rest, named .part, is a function
  # that is called as any other.
  def parts(functions)
    functions.select { _1.name.match?(/\.cold\b/) }
             .map { S::Finding.new(rule: :part_of_a_function, detail: "#{_1.name} runs in the frame of another") }
  end

  # The findings, the bound and the stack's size.
  def check(options, elf_path, ir_paths)
    elf = S::Elf.new(S.read(elf_path), code: options.fetch(:code))
    functions = elf.functions
    by_start = functions.to_h { [_1.start, _1] }
    text = S.run(options.fetch(:objdump), "-d", "--no-show-raw-insn", "--mcpu=#{options.fetch(:mcpu)}", elf_path)
    frames = elf.frames
    recorded = frames.keys.to_set
    flows = flows(options, elf, functions, frames, S.instructions_by_function(S.instructions(text), functions))
    # A firmware without a run format resets nothing, and has no such function.
    functions.select { _1.name == RESET }.each { flows[_1.start] = flows.fetch(_1.start).with(calls: [], jumps: []) }
    declared = S.merged(options[:targets]) { S.targets(_1) }
    indirect = S::IndirectCalls.new(elf:, functions:, flows:, ir: S.merged(ir_paths) { S.ir_functions(_1) }, declared:)
    entry = elf.fetch_symbol(ENTRY).value & ~1
    seen = reached(entry, flows, by_start, indirect)
    within = flows.slice(*seen)
    # A computed goto stays in its function, as the same archive's bare-metal
    # check has shown.
    entered = functions.select { seen.include?(_1.start) }
    program = S::Program.new(functions: entered, frames:, flows: within, indirect:,
                             labels: within.select { |_, flow| flow.register.include?(:goto) }.keys.to_set)
    refused = program.findings + parts(entered) + unnamed(elf, by_start, recorded, indirect, declared)
    return [refused, nil, nil] unless refused.empty?

    bound = frames.fetch(elf.fetch_symbol(CALLER).value & ~1) + program.depth(entry) +
            S.exception_frame_bytes(options.fetch(:mcpu))
    size = elf.fetch_symbol(STACK).size - (elf.symbol(GUARD)&.value || 0)
    findings = []
    findings << S::Finding.new(rule: :stack_below_bound, detail: "the engine thread's stack holds #{size} bytes, below its bound of #{bound}") if bound > size
    [findings, bound, size]
  end

  def main(argv)
    options, elf, ir = S.arguments(argv) { |o, given| o.on("--report FILE") { given[:report] = _1 } }
    findings, bound, size = check(options, elf, ir)
    unless findings.empty?
      warn findings.uniq.join("\n")
      return 1
    end
    File.write(options.fetch(:report), "engine thread's stack: bound #{bound} bytes, configured #{size}\n")
    puts File.read(options.fetch(:report))
    0
  rescue S::Error, KeyError, OptionParser::ParseError => e
    warn "thread_stack: #{e.message}"
    2
  end
end

exit ThreadStack.main(ARGV) if $PROGRAM_NAME == __FILE__
