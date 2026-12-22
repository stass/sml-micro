# frozen_string_literal: true

# SPDX-License-Identifier: BSD-2-Clause
#
# The whole-program stack bound of an M-profile firmware.  It reads what the
# toolchain wrote for the linked ELF: each function's frame from
# .stack_sizes (clang's -fstack-size-section), the call edges from
# llvm-objdump's disassembly, the exception handlers from the vector table,
# the functions whose addresses the image holds from the relocation records
# the linker kept (--emit-relocs), and the musttail calls from the optimized
# IR of the sources that use them.  It takes the deepest path from the reset
# handler and from each handler, lets every handler preempt the others
# once, and refuses:
#
#   recursion            a cycle through a call that keeps its frame;
#   unproven_tail_cycle  a cycle of jumps the IR does not show as musttail
#                        calls (an ordinary call in tail position is a jump
#                        in this build and a call in another);
#   undeclared_indirect  a call or jump through a register in a function
#                        the target file gives no targets for;
#   undeclared_target    a function whose address a relocation of the
#                        loaded image puts into a word or a movw and movt
#                        pair that no line of the target file names;
#   ambiguous_caller     a target file line naming a register caller whose
#                        name more than one linked function has;
#   missing_stack_record a function of ours with no frame size;
#   unknown_stack_write  a run-time library function, whose frame is read
#                        from its code, writing the stack pointer otherwise
#                        than by a fixed decrement or a release;
#   undecoded_code       an instruction the disassembler could not decode;
#   branch_into_function a branch to the middle of another function;
#   stack_below_bound    a stack configured smaller than its bound.
#
# An address is taken only where the linker resolved a relocation that
# materializes it, so a constant that happens to equal a function's address
# takes nothing.  An ELF with no relocation records for its loaded image, a
# dynamic relocation table, a relocation of the loaded image of a kind the
# bound does not classify, and a relocation that names code by a symbol
# that is no function are refused.
#
# Every input is untrusted: the ELF is read with every offset and count
# checked, and every input is bounded in size.
#
# Usage: stack_bound.rb --objdump PATH --mcpu CPU --nm PATH --vectors SYM
#   --stack LIMIT,TOP [--switch HANDLER,LIMIT,TOP] [--targets FILE]...
#   [--archive FILE]... [--report FILE] ELF [IR...]

require "open3"
require "optparse"

module StackBound
  class Error < StandardError; end

  # The largest frame an Armv8-M core stacks on exception entry without a
  # change of security state: 8 basic words, 18 floating-point words, 16
  # more when FPCCR.TS is set, and the 4-byte alignment pad.
  EXCEPTION_FRAME_BYTES = (8 + 18 + 16) * 4 + 4

  MAX_INPUT_BYTES = 64 * 1024 * 1024
  MAX_SECTIONS = 4096
  MAX_SYMBOLS = 1_000_000
  MAX_RELOCATIONS = 1_000_000
  MAX_FRAME_BYTES = 1024 * 1024
  MAX_DISASSEMBLY_LINES = 4_000_000

  Function = Data.define(:name, :start, :size) do
    def finish = start + size
  end
  Stack = Data.define(:limit, :top) do
    def bytes = top - limit
  end
  Finding = Data.define(:rule, :detail) do
    def to_s = "stack bound: #{rule}: #{detail}"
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
    FUNC = 2
    SECTION = 3

    def initialize(bytes)
      raise Error, "ELF larger than #{MAX_INPUT_BYTES} bytes" if bytes.bytesize > MAX_INPUT_BYTES

      @bytes = bytes
      check_header
      @sections = read_sections
      @symtab = @sections.index { |s| s.type == SYMTAB }
      @symbols = read_symbols
    end

    # The functions by start.  The run-time library's assembly gives some
    # entry points no size; such a function runs to the next one's start.
    def functions
      starts = @symbols.select { |s| s.type == FUNC }
                       .group_by { |s| s.value & ~1 }
                       .map { |start, all| [start, all.max_by(&:size)] }.sort_by(&:first)
      starts.each_with_index.filter_map do |(start, symbol), i|
        size = symbol.size.positive? ? symbol.size : (starts[i + 1]&.first || start) - start
        Function.new(name: symbol.name, start:, size:) if size.positive?
      end
    end

    def fetch_symbol(name)
      found = @symbols.select { |s| s.name == name }
      raise Error, "symbol #{name} is #{found.empty? ? 'absent' : 'defined more than once'}" unless found.size == 1

      found.first
    end

    # The words of a symbol's initialized contents.
    def words(symbol)
      section = @sections.fetch(symbol.section) { raise Error, "symbol #{symbol.name} has no section" }
      raise Error, "symbol #{symbol.name} has no contents" if section.type == NOBITS
      raise Error, "symbol #{symbol.name} is not a whole number of words" unless (symbol.size % 4).zero?

      at = symbol.value - section.addr
      raise Error, "symbol #{symbol.name} lies outside its section" if at.negative? || at + symbol.size > section.size

      slice(section.offset + at, symbol.size).unpack("V*")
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
    def relocations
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

    # Whether a symbol lies in a section of code.
    def code?(symbol)
      section = @sections[symbol.section] if symbol.section < @sections.size
      !section.nil? && (section.flags & EXECINSTR).positive?
    end

    def section_symbol?(symbol) = symbol.type == SECTION

    private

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

  # One instruction of the disassembly that the bound looks at.
  Instruction = Data.define(:address, :mnemonic, :operands)

  CONDITION = /(?:eq|ne|cs|hs|cc|lo|mi|pl|vs|vc|hi|ls|ge|lt|gt|le|al)?/
  CALL = /\Abl#{CONDITION}\z/
  BRANCH = /\A(?:b#{CONDITION}(?:\.[nw])?|cbn?z)\z/
  REGISTER_CALL = /\Ablx#{CONDITION}\z/
  REGISTER_JUMP = /\Abx#{CONDITION}\z/
  TARGET = /0x(\h+)/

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

  # The starts of the functions whose address the image holds: those the
  # relocations of an address kind name.  Any call through a register can
  # reach only these.  A relocation of a kind in neither set is refused.
  def self.address_taken(elf, by_start)
    elf.relocations.each_with_object(Set.new) do |relocation, taken|
      next if BRANCH_KINDS.include?(relocation.kind)

      unless ADDRESS_KINDS.include?(relocation.kind)
        raise Error, "relocation kind #{relocation.kind} at " \
                     "#{place(relocation)} is not one the stack bound " \
                     "classifies"
      end
      start = function_named(elf, relocation, by_start)
      taken << start if start
    end
  end

  # The start of the function an address relocation names, or nil when it
  # names data.  A function symbol names its function wherever it lies; a
  # relocation that names code by a symbol that is no function (a section
  # symbol plus an addend, a label) is refused: which function it reaches
  # is not known.
  def self.function_named(elf, relocation, by_start)
    symbol = relocation.symbol
    if symbol.type == Elf::FUNC
      start = symbol.value & ~1
      return start if by_start.key?(start)

      raise Error, "relocation at #{place(relocation)} names " \
                   "#{symbol.name}, which is no function's start"
    end
    return nil unless elf.code?(symbol)

    name = elf.section_symbol?(symbol) ? "a section symbol" : symbol.name
    raise Error, "relocation at #{place(relocation)} names code by " \
                 "#{name}, which is no function"
  end

  def self.place(relocation) = "0x#{relocation.place.to_s(16)}"

  # The musttail calls of IR text: caller name to the callee names, and
  # :indirect for a musttail call through a pointer.
  def self.musttail_calls(text)
    caller = nil
    text.each_line.with_object(Hash.new { |h, k| h[k] = [] }) do |line, calls|
      if line =~ /\Adefine\b[^@]*@"?([^"(\s]+)"?\(/
        caller = Regexp.last_match(1)
      elsif caller && line =~ /\bmusttail call\b[^@%]*([@%])"?([^"(\s]+)"?\(/
        calls[caller] << (Regexp.last_match(1) == "@" ? Regexp.last_match(2) : :indirect)
      end
    end
  end

  # The target file: "CALLER: TARGET ..." lines, # comments.  A caller or
  # target this firmware does not link is skipped.
  def self.targets(text)
    text.each_line.with_index(1).each_with_object({}) do |(line, number), map|
      body = line.sub(/#.*/, "").strip
      next if body.empty?
      raise Error, "target file line #{number}: expected CALLER: TARGET ..." unless body =~ /\A([\w.$]+):((?:\s+[\w.$]+)+)\z/

      map[Regexp.last_match(1)] = Regexp.last_match(2).split
    end
  end

  # The control flow of one function: calls and jumps by target start,
  # whether it goes through a register, and, for a function whose frame is
  # read from its code, that frame.
  Flow = Data.define(:calls, :jumps, :shares, :register, :derived_frame, :findings)

  # A function of ours enters another only at its start.  The run-time
  # library's assembly shares code by branching into the middle of other
  # functions; for such a function, a branch to another counts as sharing
  # its code, and the functions that share code are one region (see
  # regions), whatever part of it runs.
  def self.flow(function, instructions, locate, derive:)
    calls = []
    jumps = []
    shares = []
    register = []
    frame = 0
    findings = []
    instructions.each do |insn|
      case insn.mnemonic
      when "<unknown>"
        findings << Finding.new(rule: :undecoded_code, detail: "#{function.name} at 0x#{insn.address.to_s(16)}")
      when CALL, BRANCH
        to = target(insn)
        next if insn.mnemonic.match?(BRANCH) && to >= function.start && to < function.finish

        callee = locate.call(to)
        if callee.nil? || (callee.start != to && !derive)
          findings << Finding.new(rule: :branch_into_function, detail: "#{function.name} at 0x#{insn.address.to_s(16)} enters 0x#{to.to_s(16)}")
        elsif derive && insn.mnemonic.match?(BRANCH)
        shares << callee.start
      elsif insn.mnemonic.match?(CALL) || callee.start != to
          calls << callee.start
        else
          jumps << callee.start
        end
      when REGISTER_CALL
        register << :call
      when REGISTER_JUMP
        register << :jump unless insn.operands == "lr"
      when /\A(?:mov|ldr)/
        register << :jump if insn.operands.start_with?("pc,") && !insn.operands.match?(/\Apc, \[sp\], #(?:0x)?4\z/)
      end
      frame += stack_decrement(function, insn, findings) if derive
    end
    Flow.new(calls: calls.uniq, jumps: jumps.uniq, shares: shares.uniq, register: register.uniq, derived_frame: frame, findings:)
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
            when /\Astr/ then ops[/, \[sp, #-0x(\h+)\]!\z/, 1]&.to_i(16)
            end
    return taken if taken

    if writes_sp?(insn)
      findings << Finding.new(rule: :unknown_stack_write,
                              detail: "#{function.name} at 0x#{insn.address.to_s(16)}: #{insn.mnemonic} #{ops}")
    end
    0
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
  # The graph over one firmware and the bounds it gives.
  class Program
    def initialize(functions:, frames:, flows:, musttail:, targets:)
      @functions = functions
      @by_start = functions.to_h { |f| [f.start, f] }
      @frames = frames
      @flows = flows
      @musttail = musttail
      @targets = targets
      @names = functions.group_by(&:name)
      @depth = {}
      @findings = flows.values.flat_map(&:findings)
      check_indirect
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

    # The declared targets of a function's calls (kind :call) or jumps
    # (:jump) through a register.  The target restart names no function:
    # it re-enters the reset handler on a fresh main stack, which the main
    # stack's bound already holds.
    def indirect(start, kind)
      return [] unless @flows.fetch(start).register.include?(kind)

      @targets.fetch(name(start), []).flat_map { |target| @names.fetch(target, []).map(&:start) }
    end

    def edges(start)
      flow = @flows.fetch(start)
      (flow.calls + indirect(start, :call)).map { |to| [to, :call] } +
        (flow.jumps + indirect(start, :jump)).map { |to| [to, :jump] }
    end

    def check_indirect
      @flows.each do |start, flow|
        next if flow.register.empty?

        if @targets.key?(name(start)) && @names.fetch(name(start)).size > 1
          @findings << Finding.new(rule: :ambiguous_caller,
                                   detail: "#{name(start)} calls through a register and names more than one function")
          next
        end
        next if @targets.key?(name(start))

        @findings << Finding.new(rule: :undeclared_indirect,
                                 detail: "#{name(start)} calls or jumps through a register with no declared targets")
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

    def musttail?(from, to)
      caller = name(from)
      callee = name(to)
      return false unless @names.fetch(caller).size == 1 && @names.fetch(callee).size == 1

      calls = @musttail.fetch(caller, [])
      calls.include?(callee) || (calls.include?(:indirect) && @targets.fetch(caller, []).include?(callee))
    end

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

  # The bound of one firmware: the main stack holds the reset handler's
  # path and every handler preempting the others once, each on its own
  # exception frame; a handler that switches stacks leaves only its frame
  # on the stack it interrupted, and its successors bound the stack it
  # switches to.
  def self.bounds(elf:, program:, vectors:, main:, switch:)
    words = elf.words(elf.fetch_symbol(vectors))
    raise Error, "vector table #{vectors} has fewer than two entries" if words.size < 2
    raise Error, "vector table #{vectors} has no reset handler" if words[1].zero?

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
        stacks["main"][:roots] << [start, EXCEPTION_FRAME_BYTES + program.frame(start)]
        flow = program.flow(start)
        deepest = (flow.calls.map { |to| program.frame(start) + program.depth(to) } + flow.jumps.map { |to| program.depth(to) } + [program.frame(start)]).max
        stacks[switched][:roots] << [start, deepest]
      else
        stacks["main"][:roots] << [start, EXCEPTION_FRAME_BYTES + program.depth(start)]
      end
    end
    raise Error, "the stack switch #{switch[:handler]} is not a handler of #{vectors}" if switch && stacks[switched][:roots].empty?

    [words.first, stacks]
  end

  # A finding for each address-taken function that is no exception
  # handler and that no line of the target file names as a target.
  def self.undeclared_targets(elf, by_start, targets, vectors)
    handlers = elf.words(elf.fetch_symbol(vectors)).drop(1).map { |word| word & ~1 }
    declared = targets.values.flatten.to_set
    (address_taken(elf, by_start) - handlers).filter_map do |start|
      name = by_start.fetch(start).name
      next if declared.include?(name)

      Finding.new(rule: :undeclared_target, detail: "the address of #{name} is taken but no line of the target file names it")
    end
  end

  def self.check(options, elf_path, ir_paths)
    elf = Elf.new(read(elf_path))
    functions = elf.functions
    by_start = functions.to_h { |f| [f.start, f] }
    locate = locator(functions)
    archived = archive_functions(options)
    text = run(options[:objdump], "-d", "--no-show-raw-insn", "--mcpu=#{options.fetch(:mcpu)}", elf_path)
    all = instructions(text)
    by_function = instructions_by_function(all, functions)
    frames = elf.frames
    findings = []
    library, ours = functions.reject { |f| frames.key?(f.start) }.partition { |f| archived.include?(f.name) }
    findings.concat(ours.map { |f| Finding.new(rule: :missing_stack_record, detail: "#{f.name} has no frame size in .stack_sizes") })
    ours.each { |f| frames[f.start] = 0 }
    derived = library.to_set(&:start)
    flows = functions.to_h { |f| [f.start, flow(f, by_function.fetch(f.start, []), locate, derive: derived.include?(f.start))] }
    flows = regions(flows, derived, frames)
    musttail = ir_paths.map { |p| musttail_calls(read(p)) }.reduce({}) { |all, one| all.merge(one) { |_, a, b| a + b } }
    targets = options[:targets].map { |p| targets(read(p)) }.reduce({}) { |all, one| all.merge(one) { |_, a, b| a + b } }
    program = Program.new(functions:, frames:, flows:, musttail:, targets:)
    findings += undeclared_targets(elf, by_start, targets,
                                   options.fetch(:vectors))
    findings += program.findings
    return [findings, nil] unless findings.empty?

    stack = ->(pair) { Stack.new(limit: elf.fetch_symbol(pair[0]).value, top: elf.fetch_symbol(pair[1]).value) }
    main = stack.call(options.fetch(:stack))
    switch = options[:switch] && { handler: options[:switch][0], stack: stack.call(options[:switch][1, 2]) }
    initial, stacks = bounds(elf:, program:, vectors: options.fetch(:vectors), main:, switch:)
    raise Error, "the vector table's stack pointer 0x#{initial.to_s(16)} is not the main stack's top" unless initial == main.top

    report = report(stacks, by_start)
    stacks.each do |name, entry|
      bound = entry[:roots].sum { |_, bytes| bytes }
      next if bound <= entry[:stack].bytes

      findings << Finding.new(rule: :stack_below_bound, detail: "the #{name} stack holds #{entry[:stack].bytes} bytes, below its bound of #{bound}")
    end
    [findings, report]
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

  def self.main(argv)
    options = { targets: [], archives: [] }
    pair = ->(text, count) { text.split(",").tap { |p| raise OptionParser::InvalidArgument, text unless p.size == count } }
    parser = OptionParser.new do |o|
      o.on("--objdump PATH") { |v| options[:objdump] = v }
      o.on("--nm PATH") { |v| options[:nm] = v }
      o.on("--mcpu CPU") { |v| options[:mcpu] = v }
      o.on("--vectors SYMBOL") { |v| options[:vectors] = v }
      o.on("--stack LIMIT,TOP") { |v| options[:stack] = pair.call(v, 2) }
      o.on("--switch HANDLER,LIMIT,TOP") { |v| options[:switch] = pair.call(v, 3) }
      o.on("--targets FILE") { |v| options[:targets] << v }
      o.on("--archive FILE") { |v| options[:archives] << v }
      o.on("--report FILE") { |v| options[:report] = v }
    end
    elf, *ir = parser.parse(argv)
    raise Error, "usage: stack_bound.rb OPTIONS ELF [IR...]" if elf.nil?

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
