# frozen_string_literal: true

# SPDX-License-Identifier: BSD-2-Clause
#
# The whole-program stack bound of an M-profile firmware.  It reads what the
# toolchain wrote for the linked ELF: each function's frame from
# .stack_sizes (clang's -fstack-size-section), the call edges from
# llvm-objdump's disassembly, the exception handlers from the vector table,
# the functions whose addresses the image holds from the relocation records
# the linker kept (--emit-relocs), and the calls marked musttail and the
# constant tables calls load their pointers from out of the optimized IR of
# the sources that use them.  It takes the deepest path from the reset
# handler and from each handler, lets every handler preempt the others
# once, and refuses:
#
#   recursion            a cycle through a call that keeps its frame;
#   unproven_tail_cycle  a cycle of jumps the IR does not show as musttail
#                        calls (an ordinary call in tail position is a jump
#                        in this build and a call in another);
#   undeclared_indirect  a call or jump through a register that no linked
#                        constant table and no line of the target file
#                        gives the targets of;
#   undeclared_target    a function whose address a relocation of the
#                        loaded image puts into a word or a movw and movt
#                        pair, outside such a table and the vector table,
#                        that no line of the target file names;
#   unknown_goto_targets a computed goto in a function whose labels' addresses
#                        the image does not hold;
#   label_without_goto   an address inside a function that has no computed
#                        goto;
#   ambiguous_caller     a target file line naming a register caller whose
#                        name more than one linked function has;
#   missing_stack_record a function of ours with no frame size;
#   unknown_stack_write  a run-time library function, whose frame is read
#                        from its code, or on Armv6-M any function, writing
#                        the stack pointer otherwise than by a constant or a
#                        release;
#   undecoded_code       an instruction the disassembler could not decode;
#   branch_into_function a branch to the middle of another function;
#   unnamed_code         a section that holds instructions, or a function,
#                        that is none of the sections the port names as code;
#   unread_code          a section named as code that the image does not mark
#                        as instructions, so the disassembly skips it;
#   writable_code        a section named as code that is writable, so data;
#   data_in_code         an object in a section named as code, whose bytes
#                        would be read as instructions;
#   stack_below_bound    a stack configured smaller than its bound;
#   running_from_flash   with --once and --running, a function in the section of
#                        the code that runs once, which a function named as
#                        running or a handler other than the reset's reaches:
#                        by the graph above, so through a pointer too; but not
#                        by way of one whose name starts with a --spared prefix.
#
# The port says which sections of its link hold code (--code), in RRAM, flash
# or RAM alike, and the image must agree: the disassembly reads those sections
# and no other, so what they hold is code and what lies elsewhere is not.
#
# Where a branch does not reach, the linker sends it through a jump of its own
# (a thunk), whose target is read from its code: one more function of the
# graph, so the call behind it is counted like any other.
#
# An address is taken only where the linker resolved a relocation that
# materializes it, so a constant that happens to equal a function's address
# takes nothing.  An ELF with no relocation records for its loaded image, a
# dynamic relocation table, a relocation of the loaded image of a kind the
# bound does not classify, and a relocation that names code by a symbol
# that is no function are refused, but for a word that holds the address of
# a label.
#
# A computed goto stays in its function, so it adds no frame.  The compiler
# writes it as a move to the program counter, and a jump that leaves the
# function as bx, so the two are told apart.  Inline assembly that moves
# another address to the program counter is not seen as leaving.
#
# The targets of a call through a register come from the program where they
# can: when the IR shows each such call of a function loading its pointer
# from a constant table, and the linked function addresses those tables, its
# targets are the functions the linked tables hold.
#
# A function may be handed its table in a parameter instead.  The parameter
# holds the tables that the calls of the function pass there, and it counts
# only where the bound knows every call: the function is internal to its
# module and has one name, no line of the target file names it, and each
# branch to it in the disassembly lies in a function whose IR calls it by name
# and shows what each of its other calls reaches.  A caller that passes
# anything else, an altered address too, leaves the function's calls
# undeclared_indirect.  A table that a function uses for more than the pointer
# of a call or a value to pass on is no dispatch table, so the addresses it
# holds are undeclared_target.
#
# The target file names the targets of every other caller, and every function
# whose address the image holds outside the vector table and those tables; a
# table that another function addresses too is not one of them.
#
# Every input is untrusted: the ELF is read with every offset and count
# checked, and every input is bounded in size.
#
# Usage: stack_bound.rb --objdump PATH --mcpu CPU --nm PATH --vectors SYM
#   --code SECTION,... [--boundaries SYMBOL,...] --stack LIMIT,TOP
#   [--switch HANDLER,LIMIT,TOP] [--targets FILE]... [--archive FILE]...
#   [--once SECTION --running FUNCTION,... [--spared PREFIX,...]]
#   [--report FILE] ELF [IR...]

require "open3"
require "optparse"
require_relative "stack_elf"

module StackBound
  # The largest frame a core stacks on exception entry: 8 basic words and the
  # 4-byte alignment pad on Armv6-M; on Armv8-M without a change of security
  # state also 18 floating-point words and 16 more when FPCCR.TS is set.  An
  # Armv7-M core's has no more than the 18, and is given the larger.
  ARMV6M_FRAME_BYTES = 8 * 4 + 4
  ARMV8M_FRAME_BYTES = (8 + 18 + 16) * 4 + 4
  ARMV6M_CORES = %w[cortex-m0 cortex-m0plus].freeze

  def self.armv6m?(mcpu) = ARMV6M_CORES.include?(mcpu)
  def self.exception_frame_bytes(mcpu) = armv6m?(mcpu) ? ARMV6M_FRAME_BYTES : ARMV8M_FRAME_BYTES

  MAX_DISASSEMBLY_LINES = 4_000_000

  Stack = Data.define(:limit, :top) do
    def bytes = top - limit
  end
  Finding = Data.define(:rule, :detail) do
    def to_s = "stack bound: #{rule}: #{detail}"
  end

  # One instruction of the disassembly that the bound looks at.
  Instruction = Data.define(:address, :mnemonic, :operands)

  CONDITION = /(?:eq|ne|cs|hs|cc|lo|mi|pl|vs|vc|hi|ls|ge|lt|gt|le|al)?/
  CALL = /\Abl#{CONDITION}\z/
  BRANCH = /\A(?:b#{CONDITION}(?:\.[nw])?|cbn?z)\z/
  REGISTER_CALL = /\Ablx#{CONDITION}\z/
  REGISTER_JUMP = /\Abx#{CONDITION}\z/
  TARGET = /0x(\h+)/
  # The linker's thunk for a branch out of range.  Armv6-M's pushes two
  # registers, writes its last word, a function's address, over one, and pops
  # it into the program counter.  Armv7-M's and Armv8-M's puts the address
  # into a register by movw and movt and jumps there, or is one branch where
  # that reaches.
  THUNK = /\A__(?:Thumb|ARM)\w*Thunk_/
  WORD_THUNK = /\A__Thumbv6MABSLongThunk_/

  # The instructions of llvm-objdump's text: address, mnemonic, operands.
  def self.instructions(text)
    lines = text.each_line.first(MAX_DISASSEMBLY_LINES + 1)
    raise Error, "disassembly exceeds #{MAX_DISASSEMBLY_LINES} lines" if lines.size > MAX_DISASSEMBLY_LINES

    lines.filter_map do |line|
      next unless line.chomp =~ /\A\s*(\h+):\s+(<unknown>|[a-z][a-z0-9.]*)(?:\s+(.*))?\z/

      Instruction.new(address: Regexp.last_match(1).to_i(16), mnemonic: Regexp.last_match(2),
                      operands: (Regexp.last_match(3) || "").strip)
    end
  end

  # The relocation kinds that put a symbol's address into the image.
  ADDRESS_KINDS = Set[
    2,  # R_ARM_ABS32: a data word
    3,  # R_ARM_REL32: a word relative to its place, which code adds back
    38, # R_ARM_TARGET1: a data word, as a static link resolves it
    47, # R_ARM_THM_MOVW_ABS_NC: the low half, by movw
    48  # R_ARM_THM_MOVT_ABS: the high half, by movt
  ].freeze
  # The relocation kinds of calls and branches: the disassembly reads them
  # as edges, and none hands an address on.
  BRANCH_KINDS = Set[
    10, # R_ARM_THM_CALL: bl
    30, # R_ARM_THM_JUMP24: b.w
    51  # R_ARM_THM_JUMP19: a conditional b.w
  ].freeze

  # The relocation kind of a word that holds an address.
  ADDRESS_WORD = 2 # R_ARM_ABS32

  # The code whose address the image holds: the places that hold a function's
  # address, by the function's start, and the starts of the functions that
  # hold the labels.  A call through a register can reach only the first, a
  # computed goto only labels of its own function.
  Taken = Data.define(:functions, :labels)

  # What the relocations of an address kind name.  A relocation of a kind
  # that is neither an address nor a branch is refused.
  # So is one that names a place in the code by a symbol of anything else, but
  # for the boundaries, symbols of the port that lie where code starts: where it
  # is copied to, or the end of what lies below.
  def self.address_taken(elf, by_start, locate, boundaries)
    taken = Taken.new(functions: Hash.new { |h, k| h[k] = [] },
                      labels: Set.new)
    elf.relocations.each do |relocation|
      next if BRANCH_KINDS.include?(relocation.kind)

      unless ADDRESS_KINDS.include?(relocation.kind)
        raise Error, "relocation kind #{relocation.kind} at " \
                     "#{place(relocation)} is not one the stack bound " \
                     "classifies"
      end
      if relocation.symbol.type == Elf::FUNC
        start = function_named(relocation, by_start)
        taken.functions[start] << relocation.place
      elsif elf.code?(relocation.symbol)
        taken.labels << label_owner(elf, relocation, locate)
      elsif elf.in_code?(relocation.symbol.value) && !boundaries.include?(relocation.symbol.name)
        raise Error, "relocation at #{place(relocation)} names a place in the code by #{relocation.symbol.name}, " \
                     "which the port names as no boundary"
      end
    end
    taken
  end

  # The start of the function whose symbol an address relocation names,
  # wherever the symbol lies.
  def self.function_named(relocation, by_start)
    start = relocation.symbol.value & ~1
    return start if by_start.key?(start)

    raise Error, "relocation at #{place(relocation)} names " \
                 "#{relocation.symbol.name}, which is no function's start"
  end

  # The start of the function that holds the label whose address a word is.
  # The compiler names a label by its section's symbol and an offset, which
  # the linked word has added up.  Any other relocation that names code by a
  # symbol that is no function is refused: which code it reaches is not
  # known.
  def self.label_owner(elf, relocation, locate)
    if elf.section_symbol?(relocation.symbol) && relocation.kind == ADDRESS_WORD
      address = elf.resolved_word(relocation) & ~1
      owner = locate.call(address)
      return owner.start if owner && owner.start != address
    end
    name = elf.section_symbol?(relocation.symbol) ? "a section symbol" : relocation.symbol.name
    raise Error, "relocation at #{place(relocation)} names code by " \
                 "#{name}, which is no function, and is no word that " \
                 "holds a label's address"
  end

  def self.place(relocation) = "0x#{relocation.place.to_s(16)}"

  # What a call of the IR loads its pointer from or passes, where the bound
  # can follow it: a global by name, or a parameter of the caller by number.
  Global = Data.define(:name)
  Parameter = Data.define(:at)

  # A call of the IR: whether it is marked musttail; the function it names, or
  # the table it loads its pointer from, both nil for a call whose target the
  # IR does not show, inline assembly included; and what it passes, by
  # position, nil for what the bound does not follow.
  IrCall = Data.define(:musttail, :callee, :table, :passed) do
    def followed? = !(callee.nil? && table.nil?)
  end

  # A function of the IR: its calls, whether only its module can name it, and
  # the parameters and globals it uses as tables alone: for the pointer of a
  # call, or as a value to pass on.
  IrFunction = Data.define(:calls, :internal, :tables_alone) do
    # Two functions of one name, of two modules: what holds of both.
    def +(other)
      with(calls: calls + other.calls, internal: internal && other.internal,
           tables_alone: tables_alone & other.tables_alone)
    end

    # Whether a call names function, and no call may reach what the IR does
    # not show.
    def names?(function)
      calls.all?(&:followed?) && calls.any? { |call| call.callee == function }
    end
  end

  IR_FUNCTION = /\Adefine (internal )?[^@]*@"?([^"(\s]+)"?\(/
  IR_CALL = /\A\s+(?:%(?:"[^"]*"|\S+) = )?(?:(\w+) )?(?:call|invoke|callbr)\b(.*)/
  IR_CALLEE = /([@%])"?([\w.$-]+)"?\(/
  IR_VALUE = /\A\s+(%[\w.]+) = (.*)/
  IR_LOAD = /\Aload ptr, ptr (%[\w.]+)(?:,|\z)/
  IR_ELEMENT = /\Agetelementptr (?:\w+ )*(?:\[[^\]]*\]|\w+), ptr ([@%][\w.$]+), /
  IR_NAME = /[@%][\w.$-]+/
  IR_LIST_PART = /"[^"]*"|[(\[{<]|[)\]}>]|,|[^"()\[\]{}<>,]+/

  # The functions of IR text, by name.
  def self.ir_functions(text)
    bodies = text.each_line(chomp: true)
                 .slice_when { |_, line| line.start_with?("define ") }
    bodies.each_with_object({}) do |(first, *rest), all|
      next unless (match = first.match(IR_FUNCTION))

      body = rest.take_while { |line| line != "}" }.grep_v(/\A\s+#dbg_/)
      function = IrBody.new(ir_arguments(match.post_match), body)
                       .function(internal: !match[1].nil?)
      all[match[2]] = all[match[2]] ? all[match[2]] + function : function
    end
  end

  # The names in a list of parameters or arguments, given from behind its
  # opening parenthesis, nil for one that is no name.
  def self.ir_arguments(text)
    depth = 0
    parts = [+""]
    text.scan(IR_LIST_PART) do |part|
      case part
      when "(", "[", "{", "<" then depth += 1
      when ")", "]", "}", ">"
        break if depth.zero?

        depth -= 1
      when "," then parts << +"" if depth.zero?
      else parts.last << part if depth.zero?
      end
    end
    parts.map { |part| part[/#{IR_NAME}\s*\z/o]&.strip }
  end

  # The body of one function of the IR: its lines, and by name the value
  # each defines and the lines that use it.
  class IrBody
    def initialize(parameters, lines)
      @parameters = parameters
      @values = lines.filter_map { |line| line.match(IR_VALUE)&.captures }.to_h
      @uses = Hash.new { |h, k| h[k] = [] }
      lines.each do |line|
        used = line.sub(/\A\s+%[\w.]+ = /, "").scan(IR_NAME)
        used.uniq.each { |name| @uses[name] << [line, used.count(name)] }
      end
      @calls = lines.filter_map { |line| [line, call(line)] if line.match?(IR_CALL) }.to_h
    end

    def function(internal:)
      calls = @calls.values
      names = @parameters.compact + @uses.keys.grep(/\A@/)
      IrFunction.new(calls:, internal:,
                     tables_alone: names.select { |name| table_alone?(name) }
                                        .to_set { |name| followed(name) })
    end

    private

    # What a name is to the bound.  An array the pointer's address is an
    # element of is a table.
    def followed(name)
      return Global.new(name: name.delete_prefix("@")) if name&.start_with?("@")

      at = name && @parameters.index(name)
      at && Parameter.new(at:)
    end

    def call(line)
      musttail, rest = line.match(IR_CALL).captures
      musttail = musttail == "musttail"
      match = rest.match(IR_CALLEE) unless rest.match?(/\basm\b/)
      return IrCall.new(musttail:, callee: nil, table: nil, passed: []) if match.nil?

      passed = StackBound.ir_arguments(match.post_match).map { |name| followed(name) }
      return IrCall.new(musttail:, callee: match[2], table: nil, passed:) if match[1] == "@"

      IrCall.new(musttail:, callee: nil, table: table_of_pointer("%#{match[2]}"), passed:)
    end

    # The table that a called pointer is loaded from.
    def table_of_pointer(pointer)
      followed(element_table(@values[pointer]&.[](IR_LOAD, 1)))
    end

    # The name of the array whose element a value is the address of.
    def element_table(value) = @values[value]&.[](IR_ELEMENT, 1)

    # Whether every use of a name passes it to a call, or leads to the pointer
    # of a call.
    def table_alone?(name)
      @uses[name].all? do |line, count|
        if @calls.key?(line)
          next @calls[line].passed.count(followed(name)) == count
        end

        element = line[IR_VALUE, 1]
        count == 1 && element_table(element) == name && entry_only_called?(element)
      end
    end

    # Whether every use of an element's address loads a pointer that is only
    # called.
    def entry_only_called?(element)
      @uses[element].all? do |line, _|
        pointer, value = line.match(IR_VALUE)&.captures
        value&.[](IR_LOAD, 1) == element &&
          @uses[pointer].all? { |call, count| count == 1 && @calls.key?(call) && call.include?("#{pointer}(") }
      end
    end
  end

  # The target file: "CALLER: TARGET ..." lines, # comments.  A caller or
  # target this firmware does not link is skipped.  A caller without a target
  # reaches no function: its table is empty in every firmware.
  def self.targets(text)
    text.each_line.with_index(1).each_with_object({}) do |(line, number), map|
      body = line.sub(/#.*/, "").strip
      next if body.empty?
      raise Error, "target file line #{number}: expected CALLER: TARGET ..." unless body =~ /\A([\w.$]+):((?:\s+[\w.$]+)*)\z/

      map[Regexp.last_match(1)] = Regexp.last_match(2).split
    end
  end

  # The control flow of one function: calls and jumps by target start, the
  # ways it goes through a register (:call, :jump out of the function, and
  # :goto inside it), and, for a function whose frame is read from its code,
  # that frame.  A table branch over the table behind it (tbb, tbh from pc) is
  # a switch, whose targets the compiler placed in the function; on Armv6-M,
  # which has neither, the switch adds twice an entry of the table to pc.
  Flow = Data.define(:calls, :jumps, :shares, :register, :derived_frame, :findings)

  # Armv6-M has no branch longer than 2 KB but bl, so a bl to a place inside
  # its own function, not its start, is a jump there.  Its compiled code moves
  # sp by constants alone, so any other write of sp is refused.
  #
  # A function of ours enters another only at its start.  The run-time
  # library's assembly shares code by branching into the middle of other
  # functions, by bl too; for such a function, a branch to another counts as sharing
  # its code, and the functions that share code are one region (see
  # regions), whatever part of it runs.
  def self.flow(function, instructions, locate, derive:, armv6m:)
    calls = []
    jumps = []
    shares = []
    register = []
    frame = 0
    findings = []
    instructions.each_with_index do |insn, at|
      case insn.mnemonic
      when "<unknown>"
        findings << Finding.new(rule: :undecoded_code, detail: "#{function.name} at 0x#{insn.address.to_s(16)}")
      when CALL, BRANCH
        to = target(insn)
        own = to >= function.start && to < function.finish
        next if own && (insn.mnemonic.match?(BRANCH) || (armv6m && to != function.start))

        callee = locate.call(to)
        if callee.nil? || (callee.start != to && !derive)
          findings << Finding.new(rule: :branch_into_function, detail: "#{function.name} at 0x#{insn.address.to_s(16)} enters 0x#{to.to_s(16)}")
        elsif derive && (insn.mnemonic.match?(BRANCH) || callee.start != to)
          shares << callee.start
        elsif insn.mnemonic.match?(CALL)
          calls << callee.start
        else
          jumps << callee.start
        end
      when REGISTER_CALL
        register << :call
      when REGISTER_JUMP
        register << :jump unless insn.operands == "lr" || (derive && within?(instructions, at))
      when /\Amov/
        register << :goto if insn.operands.match?(/\Apc,(?! lr\z)/)
      when /\A(?:ldr|add)/
        register << :jump if insn.operands.start_with?("pc,") && !insn.operands.match?(/\Apc, \[sp\], #(?:0x)?[48]\z/) &&
                             !(armv6m && switch?(instructions, at))
      when /\Atb[bh]/
        register << :jump unless insn.operands.start_with?("[pc,")
      end
      frame += stack_decrement(function, insn, findings) if derive
      findings << stack_write(function, insn) if armv6m && !derive && insn.mnemonic.match?(/\A(?:mov|add|msr)/) && writes_sp?(insn)
    end
    Flow.new(calls: calls.uniq, jumps: jumps.uniq, shares: shares.uniq, register: register.uniq, derived_frame: frame, findings:)
  end

  # Whether the addition to pc at an index is a switch's: the register added
  # was last given twice itself, an entry of the table.
  def self.switch?(instructions, index)
    register = instructions[index].operands[/\Apc, (r\d+)\z/, 1]
    from = instructions.first(index).reverse.find { |insn| insn.operands.start_with?("#{register},") }
    !register.nil? && from&.mnemonic == "lsls" && from.operands.match?(/\A#{register}, #{register}, #0x1\z/)
  end

  # Whether the jump at an index of a run-time library function returns or
  # stays in it: its register was popped, as a core without a pop of lr
  # returns; or it came, through moves and added or subtracted constants, from
  # the address of a place there (adr), as the unrolled division is entered.
  def self.within?(instructions, index)
    register = instructions[index].operands
    instructions.first(index).reverse_each do |insn|
      return true if insn.mnemonic == "pop" && insn.operands.match?(/\b#{register}\b/)

      return false if insn.mnemonic.match?(CALL) || insn.mnemonic.match?(REGISTER_CALL) || insn.mnemonic.start_with?("ldm")

      to, from, = insn.operands.split(", ")
      next if to != register || insn.mnemonic.match?(/\A(?:cmp|cmn|tst|str)/)
      return true if insn.mnemonic == "adr"

      case insn.mnemonic
      when "mov", "movs" then register = from
      when "adds", "subs" then return false unless insn.operands.match?(/\A(\w+), (?:\1, )?#0x\h+\z/)
      else return false
      end
    end
    false
  end

  def self.target(insn)
    match = insn.operands.match(TARGET) || raise(Error, "#{insn.mnemonic} at 0x#{insn.address.to_s(16)} has no target")
    match[1].to_i(16)
  end

  # What one instruction of a run-time library function takes from the
  # stack: a push, a fixed subtraction or a pre-decrementing store.  A
  # release (pop, fixed addition, post-incrementing load) takes nothing;
  # any other write of sp is refused.
  def self.stack_decrement(function, insn, findings)
    ops = insn.operands
    taken = case insn.mnemonic
            when /\Apush(?:\.w)?\z/ then 4 * registers(ops)
            when /\Astmdb(?:\.w)?\z/ then 4 * registers(ops) if ops.start_with?("sp!")
            when /\Avpush\z/ then registers(ops) * (ops.include?("{d") ? 8 : 4)
            when /\Asub(?:w|\.w)?\z/ then ops[/\Asp, (?:sp, )?#0x(\h+)\z/, 1]&.to_i(16)
            when /\Astr/ then ops[/, \[sp, #-(0x\h+|\d+)\]!\z/, 1]&.then { Integer(_1) }
            end
    return taken if taken

    findings << stack_write(function, insn) if writes_sp?(insn) || insn.mnemonic.match?(/\Av?push/)
    0
  end

  def self.stack_write(function, insn)
    Finding.new(rule: :unknown_stack_write,
                detail: "#{function.name} at 0x#{insn.address.to_s(16)}: #{insn.mnemonic} #{insn.operands}")
  end

  def self.writes_sp?(insn)
    ops = insn.operands
    return false if insn.mnemonic.match?(/\A(?:pop|vpop)(?:\.w)?\z/)
    return false if insn.mnemonic.match?(/\Aadd(?:w|\.w)?\z/) && ops.match?(/\Asp, (?:sp, )?#0x\h+\z/)
    return false if insn.mnemonic.start_with?("ldm") && ops.start_with?("sp!")
    return false if insn.mnemonic.start_with?("ldr") && ops.match?(/\A(?!sp,)\w+, \[sp\], #(?:0x)?\h+\z/)

    ops.match?(/\Asp[,!]|\[sp, #-?(?:0x)?\h+\]!|\bsp\}/) ||
      (insn.mnemonic.start_with?("msr") && ops.match?(/\A(?:msp|psp)\b/))
  end

  def self.registers(list)
    body = list[/\{([^}]*)\}/, 1] || raise(Error, "register list expected in #{list}")
    body.split(",").sum do |item|
      first, last = item.strip.split("-")
      last.nil? ? 1 : last[/\d+/].to_i - first[/\d+/].to_i + 1
    end
  end
end

module StackBound
  # What the calls through a register of each linked function may reach, and
  # which of its jumps the IR shows as musttail calls.
  class IndirectCalls
    # flows is the control flow of each function by its start, ir the
    # functions of the IR by name, and declared the target file's lines by
    # caller name.
    def initialize(elf:, functions:, flows:, ir:, declared:)
      @elf = elf
      @functions = functions
      @names = functions.group_by(&:name)
      @by_start = functions.to_h { |f| [f.start, f] }
      @ir = ir
      @declared = declared
      @targets = declared.values.flatten.to_set
      @callers = Hash.new { |h, k| h[k] = [] }
      flows.each do |start, flow|
        [*flow.calls, *flow.jumps, *flow.shares].uniq.each { |to| @callers[to] << @by_start.fetch(start) }
      end
      @addresses = elf.relocations.reject { |r| BRANCH_KINDS.include?(r.kind) }
      @addressings = @addresses.group_by(&:symbol)
      @tables = {}
      @handed = handed_tables
    end

    # The starts of the functions a call through a register in function may
    # reach, or nil when nothing says.
    def targets(function)
      tables(function)&.flat_map { |table| functions_in(table) } ||
        declared(function)
    end

    def ambiguous?(function)
      @declared.key?(function.name) && !unique?(function)
    end

    # The constant tables a function's calls load their pointers from, when
    # every call it makes through a pointer does, or nil.  The IR names
    # functions and not where they were linked, so the function must be the
    # one linked of its name: another module's may pass on or read what the IR
    # does not show.
    def tables(function)
      @tables.fetch(function.start) do |start|
        held = calls(function.name).reject(&:callee).map(&:table).uniq.flat_map do |table|
          case table
          in Global if unique?(function) then table_addressed(function, table.name)
          in Parameter then tables_handed(function, table)
          else nil
          end
        end
        @tables[start] = (held.uniq if held.any? && held.all?)
      end
    end

    # The tables of tables() that nothing else addresses and that are used as
    # tables alone: a function that reads one for another use could hand an
    # entry to any call.
    def dispatch_tables
      users = Hash.new { |h, k| h[k] = [] }
      @functions.each { |f| tables(f)&.each { |table| users[table] << f } }
      users.filter_map do |table, callers|
        table if addressed_by?(table, callers) && tables_alone?(table, callers)
      end
    end

    # Whether the IR shows every call of from that may reach to as a
    # musttail call, and shows one.  A call the IR shows neither callee nor
    # table of, inline assembly included, may reach anything.
    def musttail?(from, to)
      return false unless unique?(from) && unique?(to)

      reaching = calls(from.name).select do |call|
        next call.callee == to.name if call.callee

        (call.table.nil? && !call.musttail) ||
          (targets(from) || []).include?(to.start)
      end
      reaching.any? && reaching.all?(&:musttail)
    end

    private

    def unique?(function) = @names.fetch(function.name).size == 1

    def calls(name) = @ir[name]&.calls || []

    # What the calls of the IR pass, by the function's name and the
    # parameter: the linked constant tables, and nil for anything else.  A
    # call through an element of a table reaches the table's functions, so the
    # map grows until a round adds nothing.
    def handed_tables
      handed = Hash.new { |h, k| h[k] = Set.new }
      loop do
        size = handed.values.sum(&:size)
        @ir.each do |name, function|
          function.calls.each { |call| hand(name, call, handed) }
        end
        return handed if handed.values.sum(&:size) == size
      end
    end

    # Adds what one call of the function name passes to handed.
    def hand(name, call, handed)
      reached(name, call, handed).each do |to|
        call.passed.each_with_index do |value, at|
          handed[[to, Parameter.new(at:)]].merge(values(name, value, handed))
        end
      end
    end

    # The names of the functions that a call of the function name may reach,
    # and nil where it may reach any.
    def reached(name, call, handed)
      return [call.callee] if call.callee

      values(name, call.table, handed).flat_map do |table|
        next [nil] if table.nil?

        functions_in(table).map { |start| @by_start.fetch(start).name }
      end.uniq
    end

    # What a value of the function name may be: constant tables, nil for
    # anything else.
    def values(name, value, handed)
      case value
      in Global then [table_of(value.name)]
      in Parameter then handed.fetch([name, value], [])
      in nil then [nil]
      end
    end

    # The tables that a parameter of a linked function holds, or nil where it
    # may hold anything else.
    def tables_handed(function, parameter)
      held = @handed.fetch([function.name, parameter], [])
      held.to_a if held.any? && held.all? && every_call_known?(function)
    end

    # Whether the IR shows every call of a linked function.  A pointer to it
    # held outside the dispatch tables needs a line of the target file
    # (undeclared_target).
    def every_call_known?(function)
      unique?(function) && @ir.fetch(function.name).internal &&
        @elf.names_of_function(function.start) == 1 &&
        !@targets.include?(function.name) &&
        @callers.fetch(function.start, []).all? do |from|
          unique?(from) && @ir[from.name]&.names?(function.name)
        end
    end

    # Whether each place that holds an address inside a table lies in one of
    # the functions callers.
    def addressed_by?(table, callers)
      (@places ||= {})[table] ||= places_of(table)
      @places[table].all? { |at| callers.any? { |f| at.between?(f.start, f.finish - 1) } }
    end

    # The places that hold an address inside a table: a word by what it holds,
    # since it may name its section, and code by the symbol it names, whichever
    # name of the table that is.
    def places_of(table)
      inside = table.value...(table.value + table.size)
      held = @addresses.select do |r|
        next inside.cover?(@elf.resolved_word(r)) if r.kind == ADDRESS_WORD

        names_section = @elf.section_symbol?(r.symbol)
        r.symbol == table || (!names_section && inside.cover?(r.symbol.value))
      end
      held.map(&:place)
    end

    # Whether the functions callers that address a table, and every function
    # that is handed it, use it as a table alone.  What a call passes where the
    # IR does not show the callee is handed to nil, which has no such use.
    def tables_alone?(table, callers)
      uses = callers.select { |f| table_addressed(f, table.name) }
                    .map { |f| [f.name, Global.new(name: table.name)] }
      uses += @handed.filter_map { |key, tables| key if tables.include?(table) }
      uses.all? { |name, value| @ir[name]&.tables_alone&.include?(value) }
    end

    # The constant table of a name when function addresses it, or nil.
    def table_addressed(function, name)
      symbol = table_of(name)
      inside = function.start...function.finish
      symbol if symbol && @addressings.fetch(symbol, []).any? { |r| inside.cover?(r.place) }
    end

    # The constant table of a name when it holds functions alone, or nil.
    def table_of(name)
      symbol = @elf.constant_table(name)
      symbol if symbol && functions_in(symbol).all? { |start| @by_start.key?(start) }
    end

    def functions_in(table) = @elf.words(table).map { |word| word & ~1 }.uniq

    def declared(function)
      @declared[function.name]&.flat_map { |name| @names.fetch(name, []).map(&:start) }
    end
  end

  # The graph over one firmware and the bounds it gives.
  class Program
    # labels is the starts of the functions whose labels the image holds.
    def initialize(functions:, frames:, flows:, indirect:, labels:)
      @functions = functions
      @by_start = functions.to_h { |f| [f.start, f] }
      @frames = frames
      @flows = flows
      @indirect = indirect
      @labels = labels
      @names = functions.group_by(&:name)
      @depth = {}
      @findings = flows.values.flat_map(&:findings)
      check_indirect
      check_gotos
      check_cycles
    end

    attr_reader :findings

    def frame(start) = @frames.fetch(start)

    # The deepest stack a path from the function at start takes.
    def depth(start)
      component = @component.fetch(start)
      @depth[component] ||= @members[component].map { |member| own_depth(member, component) }.max
    end

    def fetch_function(name)
      found = @names.fetch(name) { raise Error, "function #{name} is not linked" }
      raise Error, "function #{name} is defined more than once" unless found.size == 1

      found.first
    end

    def flow(start) = @flows.fetch(start)

    # The functions that code entered at the functions starts can reach, each
    # with the one it was first reached from, nil for a start.  A function whose
    # name starts with one of spared is not entered.
    def reached(starts, spared = [])
      from = starts.to_h { |start| [start, nil] }
      queue = starts.dup
      until queue.empty?
        at = queue.shift
        edges(at).each do |to, _|
          next if from.key?(to) || name(to).start_with?(*spared)

          from[to] = at
          queue << to
        end
      end
      from
    end

    # The names on the way to a function that reached gave, from its start.
    def way(from, to)
      way = [to]
      way.unshift(from[way.first]) while from[way.first]
      way.map { |start| name(start) }
    end

    private

    def name(start) = @by_start.fetch(start).name

    # A callee starts below this function's frame; a jump's target starts
    # where this function started, its frame released.  A jump within the
    # component starts where the component started.
    def own_depth(start, component)
      flow = @flows.fetch(start)
      callees = (flow.calls + indirect(start, :call)).map { |to| frame(start) + depth(to) }
      jumps = (flow.jumps + indirect(start, :jump)).reject { |to| @component.fetch(to) == component }.map { |to| depth(to) }
      ([frame(start)] + callees + jumps).max
    end

    # The targets of a function's calls (kind :call) or jumps (:jump) through
    # a register.  The target restart names no function: it re-enters the
    # reset handler on a fresh main stack, which the main stack's bound
    # already holds.
    def indirect(start, kind)
      return [] unless @flows.fetch(start).register.include?(kind)

      @indirect.targets(@by_start.fetch(start)) || []
    end

    def edges(start)
      flow = @flows.fetch(start)
      (flow.calls + indirect(start, :call)).map { |to| [to, :call] } +
        (flow.jumps + indirect(start, :jump)).map { |to| [to, :jump] }
    end

    def check_indirect
      @flows.each do |start, flow|
        next unless flow.register.intersect?(%i[call jump])

        if @indirect.ambiguous?(@by_start.fetch(start))
          @findings << Finding.new(rule: :ambiguous_caller,
                                   detail: "#{name(start)} calls through a register and names more than one function")
        elsif @indirect.targets(@by_start.fetch(start)).nil?
          @findings << Finding.new(rule: :undeclared_indirect,
                                   detail: "#{name(start)} calls or jumps through a register, and neither a constant table nor the target file gives its targets")
        end
      end
    end

    # A computed goto reaches the labels of its own function, so the
    # functions that have one are the functions whose labels the image holds.
    def check_gotos
      jumping = @flows.select { |_, flow| flow.register.include?(:goto) }.keys.to_set
      (jumping - @labels).each do |start|
        @findings << Finding.new(rule: :unknown_goto_targets,
                                 detail: "#{name(start)} jumps to an address in a register, and the image holds the address of no label of it")
      end
      (@labels - jumping).each do |start|
        @findings << Finding.new(rule: :label_without_goto,
                                 detail: "the image holds an address inside #{name(start)}, which has no computed goto")
      end
    end

    # Tarjan's components, iteratively; a component of more than one
    # function, or one that reaches itself, is a cycle.
    def check_cycles
      components
      @members.each_with_index do |members, component|
        inside = members.flat_map { |from| edges(from).select { |to, _| @component[to] == component }.map { |to, kind| [from, to, kind] } }
        next if inside.empty?

        cycle = members.map { |m| name(m) }.sort.join(", ")
        if inside.any? { |_, _, kind| kind == :call }
          @findings << Finding.new(rule: :recursion, detail: "a call keeps its frame in the cycle of #{cycle}")
        elsif !inside.all? { |from, to, _| musttail?(from, to) }
          @findings << Finding.new(rule: :unproven_tail_cycle, detail: "the IR shows no musttail call for every jump of the cycle of #{cycle}")
        end
      end
    end

    def musttail?(from, to) = @indirect.musttail?(@by_start.fetch(from), @by_start.fetch(to))

    def components
      index = {}
      low = {}
      stack = []
      on_stack = {}
      @component = {}
      @members = []
      @functions.each do |root|
        next if index.key?(root.start)

        work = [[root.start, edges(root.start).map(&:first), 0]]
        index[root.start] = low[root.start] = index.size
        stack << root.start
        on_stack[root.start] = true
        until work.empty?
          node, successors, at = work.last
          if at < successors.size
            work.last[2] += 1
            to = successors[at]
            if !index.key?(to)
              index[to] = low[to] = index.size
              stack << to
              on_stack[to] = true
              work << [to, edges(to).map(&:first), 0]
            elsif on_stack[to]
              low[node] = [low[node], index[to]].min
            end
            next
          end
          work.pop
          low[work.last[0]] = [low[work.last[0]], low[node]].min unless work.empty?
          next unless low[node] == index[node]

          members = []
          loop do
            member = stack.pop
            on_stack.delete(member)
            @component[member] = @members.size
            members << member
            break if member == node
          end
          @members << members
        end
      end
    end
  end

  # The words of the vector table: the stack pointer, the reset handler and
  # the other handlers.
  def self.vector_words(elf, vectors)
    words = elf.words(elf.fetch_symbol(vectors))
    raise Error, "vector table #{vectors} has fewer than two entries" if words.size < 2
    raise Error, "vector table #{vectors} has no reset handler" if words[1].zero?

    words
  end

  # The bound of one firmware: the main stack holds the reset handler's
  # path and every handler preempting the others once, each on its own
  # exception frame; a handler that switches stacks leaves only its frame
  # on the stack it interrupted, and its whole path on the stack it switches
  # to.
  def self.bounds(elf:, program:, vectors:, main:, switch:, exception_frame:)
    words = vector_words(elf, vectors)
    handlers = words.drop(1).reject(&:zero?).map do |word|
      start = word & ~1
      program.flow(start) && start
    rescue KeyError
      raise Error, "vector table entry 0x#{word.to_s(16)} is not a function's start"
    end
    reset = handlers.first
    switch_start = switch && program.fetch_function(switch[:handler]).start
    switched = switch && "#{switch[:handler]}'s"
    stacks = { "main" => { stack: main, roots: [] } }
    stacks[switched] = { stack: switch[:stack], roots: [] } if switch
    stacks["main"][:roots] << [reset, program.depth(reset)]
    (handlers.drop(1).uniq - [reset]).each do |start|
      if start == switch_start
        stacks["main"][:roots] << [start, exception_frame + program.frame(start)]
        stacks[switched][:roots] << [start, program.depth(start)]
      else
        stacks["main"][:roots] << [start, exception_frame + program.depth(start)]
      end
    end
    raise Error, "the stack switch #{switch[:handler]} is not a handler of #{vectors}" if switch && stacks[switched][:roots].empty?

    [words.first, stacks]
  end

  # A finding for each function whose address the image holds at a place
  # outside the vector table and the dispatch tables, and that no
  # line of the target file names as a target.  The target restart names the
  # reset handler.
  def self.undeclared_targets(elf, functions, taken, indirect, declared, vectors)
    tables = [elf.fetch_symbol(vectors), *indirect.dispatch_tables]
             .map { |t| t.value...(t.value + t.size) }
    names = functions.to_h { |f| [f.start, f.name] }
    named = declared.values.flatten.to_set
    reset = vector_words(elf, vectors)[1] & ~1
    named << names[reset] if named.include?("restart")
    taken.filter_map do |start, places|
      next if named.include?(names.fetch(start))

      place = places.find { |at| tables.none? { |table| table.cover?(at) } }
      next if place.nil?

      Finding.new(rule: :undeclared_target,
                  detail: "the address of #{names.fetch(start)} is taken at " \
                          "0x#{place.to_s(16)} but no line of the target file names it")
    end
  end

  # The maps of names to lists that read makes of each file, as one.
  def self.merged(paths)
    paths.map { |path| yield read(path) }.reduce({}) do |all, one|
      all.merge(one) { |_, a, b| a + b }
    end
  end

  # One firmware as the options, the linked ELF and the IR show it: the ELF, its
  # functions, and the program over them.  findings has what the reading refused;
  # the program is nil when the image and the port disagree about what is code.
  Firmware = Data.define(:elf, :functions, :program, :findings)

  def self.firmware(options, elf_path, ir_paths)
    elf = Elf.new(read(elf_path), code: options.fetch(:code))
    findings = elf.misplaced_code.map { |rule, detail| Finding.new(rule:, detail:) }
    return Firmware.new(elf:, functions: [], program: nil, findings:) unless findings.empty?

    functions = elf.functions
    by_start = functions.to_h { |f| [f.start, f] }
    locate = locator(functions)
    archived = archive_functions(options)
    text = run(options[:objdump], "-d", "--no-show-raw-insn", "--mcpu=#{options.fetch(:mcpu)}", elf_path)
    all = instructions(text)
    by_function = instructions_by_function(all, functions)
    frames = elf.frames
    library, ours = functions.reject { |f| frames.key?(f.start) }.partition { |f| archived.include?(f.name) || f.name.match?(THUNK) }
    findings.concat(ours.map { |f| Finding.new(rule: :missing_stack_record, detail: "#{f.name} has no frame size in .stack_sizes") })
    ours.each { |f| frames[f.start] = 0 }
    derived = library.to_set(&:start)
    armv6m = armv6m?(options.fetch(:mcpu))
    flows = functions.to_h { |f| [f.start, flow(f, by_function.fetch(f.start, []), locate, derive: derived.include?(f.start), armv6m:)] }
    flows = regions(thunked(elf, flows, functions, by_function), derived, frames)
    ir = merged(ir_paths) { |text| ir_functions(text) }
    declared = merged(options[:targets]) { |text| targets(text) }
    indirect = IndirectCalls.new(elf:, functions:, flows:, ir:, declared:)
    taken = address_taken(elf, by_start, locate, options[:boundaries])
    program = Program.new(functions:, frames:, flows:, indirect:, labels: taken.labels)
    findings += undeclared_targets(elf, functions, taken.functions, indirect,
                                   declared, options.fetch(:vectors))
    Firmware.new(elf:, functions:, program:, findings: findings + program.findings)
  end

  def self.check(options, elf_path, ir_paths)
    firmware = firmware(options, elf_path, ir_paths)
    return [firmware.findings, nil] unless firmware.findings.empty?

    firmware => { elf:, program: }
    findings = options[:once] ? running_from_flash(firmware, options) : []
    stack = ->(pair) { Stack.new(limit: elf.fetch_symbol(pair[0]).value, top: elf.fetch_symbol(pair[1]).value) }
    main = stack.call(options.fetch(:stack))
    switch = options[:switch] && { handler: options[:switch][0], stack: stack.call(options[:switch][1, 2]) }
    initial, stacks = bounds(elf:, program:, vectors: options.fetch(:vectors), main:, switch:,
                                         exception_frame: exception_frame_bytes(options.fetch(:mcpu)))
    raise Error, "the vector table's stack pointer 0x#{initial.to_s(16)} is not the main stack's top" unless initial == main.top

    report = report(stacks, firmware.functions.to_h { |f| [f.start, f] })
    stacks.each do |name, entry|
      bound = entry[:roots].sum { |_, bytes| bytes }
      next if bound <= entry[:stack].bytes

      findings << Finding.new(rule: :stack_below_bound, detail: "the #{name} stack holds #{entry[:stack].bytes} bytes, below its bound of #{bound}")
    end
    [findings, report]
  end

  # The functions that run while a program runs: what the functions named as
  # running and every handler but the reset's reach, each with the one it was
  # reached from, but for the functions spared.  A name that is not linked is an
  # error, unless absent allows it.
  def self.running(firmware, options, absent: false)
    linked = firmware.functions.group_by(&:name)
    names = options.fetch(:running)
    names = names.select { |name| linked.key?(name) } if absent
    entered = names.map { |name| firmware.program.fetch_function(name).start }
    handlers = vector_words(firmware.elf, options.fetch(:vectors)).drop(2).reject(&:zero?).map { |word| word & ~1 }
    stray = handlers.find { |start| firmware.functions.none? { |function| function.start == start } }
    raise Error, "vector table entry 0x#{stray.to_s(16)} is not a function's start" if stray

    firmware.program.reached((entered + handlers).uniq, options.fetch(:spared, []))
  end

  # A finding for each function that runs while a program runs and lies in the
  # section of the code that runs once.
  def self.running_from_flash(firmware, options)
    running = running(firmware, options, absent: true)
    firmware.functions.filter_map do |function|
      next unless running.key?(function.start) && firmware.elf.section_at(function.start) == options[:once]

      Finding.new(rule: :running_from_flash,
                  detail: "#{function.name} lies in #{options[:once]}, and runs while a program does: " \
                          "#{firmware.program.way(running, function.start).join(' > ')}")
    end
  end

  # The flows with each thunk's jump to its function: a jump, since it has let
  # go of its frame.
  def self.thunked(elf, flows, functions, by_function)
    starts = functions.to_set(&:start)
    flows.merge(functions.select { |f| f.name.match?(THUNK) }.to_h do |thunk|
      flow = flows.fetch(thunk.start)
      code = by_function.fetch(thunk.start, [])
      next [thunk.start, flow] if code.size == 1 && code.first.mnemonic == "b.w"

      to = (thunk.name.match?(WORD_THUNK) ? elf.word_at(thunk.finish - 4) : built_target(thunk, code)) & ~1
      raise Error, "#{thunk.name} goes to 0x#{to.to_s(16)}, which is no function's start" unless starts.include?(to)

      [thunk.start, flow.with(jumps: flow.jumps + [to], register: [])]
    end)
  end

  # The address that a thunk's movw and movt put into the register it jumps to.
  def self.built_target(thunk, code)
    names = code.map(&:mnemonic)
    halves = code.first(2).map { |insn| insn.operands.match(/\A(\w+), #0x(\h{1,4})\z/)&.captures }
    registers = [*halves.map { |half| half&.first }, code.last&.operands]
    raise Error, "#{thunk.name} is no jump that the stack bound reads" unless names == %w[movw movt bx] && registers.uniq.size == 1

    low, high = halves.map { |_, half| half.to_i(16) }
    (high << 16) | low
  end

  def self.report(stacks, by_start)
    stacks.map do |name, entry|
      bound = entry[:roots].sum { |_, bytes| bytes }
      roots = entry[:roots].map { |start, bytes| "  #{by_start.fetch(start).name} #{bytes}" }
      ["#{name} stack: bound #{bound} bytes, configured #{entry[:stack].bytes}", *roots]
    end.flatten.join("\n") << "\n"
  end

  # The run-time library's functions that share code, by branches between
  # them, joined into regions: each member takes the region's frame (every
  # stack decrement of its code, each pushed once, so a bound of any path
  # through it) and the region's calls.  A branch from the library to the
  # start of a function of ours is a jump.  Writes each frame into frames.
  def self.regions(flows, derived, frames)
    region = derived.to_h { |start| [start, start] }
    find = ->(start) { region[start] == start ? start : (region[start] = find.call(region[start])) }
    flows.each do |start, flow|
      flow.shares.select { |to| derived.include?(to) }.each { |to| region[find.call(to)] = find.call(start) }
    end
    members = derived.group_by { |start| find.call(start) }
    flows.to_h do |start, flow|
      next [start, flow] unless derived.include?(start)

      group = members.fetch(find.call(start)).map { |m| flows.fetch(m) }
      frames[start] = group.sum(&:derived_frame)
      jumps = group.flat_map { |g| g.jumps + g.shares.reject { |to| derived.include?(to) } }.uniq
      [start, flow.with(calls: group.flat_map(&:calls).uniq, jumps:, shares: [],
                        register: group.flat_map(&:register).uniq)]
    end
  end

  # The function whose range holds an address, or nil.
  def self.locator(functions)
    sorted = functions.sort_by(&:start)
    lambda do |address|
      at = sorted.bsearch_index { |f| f.start > address }
      owner = sorted[(at || sorted.size) - 1]
      owner if owner && address >= owner.start && address < owner.finish
    end
  end

  def self.instructions_by_function(all, functions)
    sorted = functions.sort_by(&:start)
    starts = sorted.map(&:start)
    all.each_with_object(Hash.new { |h, k| h[k] = [] }) do |insn, map|
      at = starts.bsearch_index { |s| s > insn.address }
      owner = sorted[(at || sorted.size) - 1]
      map[owner.start] << insn if owner && insn.address >= owner.start && insn.address < owner.finish
    end
  end

  def self.archive_functions(options)
    options[:archives].flat_map do |archive|
      run(options.fetch(:nm), "--defined-only", "--format=just-symbols", archive).split
    end.to_set
  end

  def self.read(path)
    raise Error, "#{path} exceeds #{MAX_INPUT_BYTES} bytes" if File.size(path) > MAX_INPUT_BYTES

    File.binread(path)
  rescue SystemCallError => e
    raise Error, "cannot read #{path}: #{e.message}"
  end

  def self.run(*argv)
    out, err, status = Open3.capture3(*argv, binmode: true)
    raise Error, "#{argv.first} failed: #{err.lines.first(3).join.strip}" unless status.success?
    raise Error, "#{argv.first} wrote more than #{MAX_INPUT_BYTES} bytes" if out.bytesize > MAX_INPUT_BYTES

    out
  end

  # Reads the options that say what a firmware is, and those the caller adds
  # to the parser; returns them, the ELF and the IR files.
  def self.arguments(argv)
    options = { targets: [], archives: [], boundaries: [] }
    parser = OptionParser.new do |o|
      o.on("--objdump PATH") { |v| options[:objdump] = v }
      o.on("--nm PATH") { |v| options[:nm] = v }
      o.on("--mcpu CPU") { |v| options[:mcpu] = v }
      o.on("--code SECTIONS", Array) { |v| options[:code] = v }
      o.on("--boundaries SYMBOLS", Array) { |v| options[:boundaries] = v }
      o.on("--vectors SYMBOL") { |v| options[:vectors] = v }
      o.on("--running FUNCTIONS", Array) { |v| options[:running] = v }
      o.on("--spared PREFIXES", Array) { |v| options[:spared] = v }
      o.on("--targets FILE") { |v| options[:targets] << v }
      o.on("--archive FILE") { |v| options[:archives] << v }
      yield o, options
    end
    elf, *ir = parser.parse(argv)
    raise Error, "usage: #{File.basename($PROGRAM_NAME)} OPTIONS ELF [IR...]" if elf.nil?

    [options, elf, ir]
  end

  def self.main(argv)
    pair = ->(text, count) { text.split(",").tap { |p| raise OptionParser::InvalidArgument, text unless p.size == count } }
    options, elf, ir = arguments(argv) do |o, given|
      o.on("--stack LIMIT,TOP") { |v| given[:stack] = pair.call(v, 2) }
      o.on("--switch HANDLER,LIMIT,TOP") { |v| given[:switch] = pair.call(v, 3) }
      o.on("--once SECTION") { |v| given[:once] = v }
      o.on("--report FILE") { |v| given[:report] = v }
    end
    findings, report = check(options, elf, ir)
    unless findings.empty?
      warn findings.uniq.map { |f| "#{elf}: #{f}" }
      return 1
    end
    print report unless options[:report]
    File.write(options[:report], report) if options[:report]
    0
  rescue Error, OptionParser::ParseError, KeyError => e
    warn "#{elf || 'stack_bound.rb'}: stack bound: #{e.message}"
    2
  end
end

exit StackBound.main(ARGV) if $PROGRAM_NAME == __FILE__
