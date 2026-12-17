# frozen_string_literal: true

# Design 9 "Floating point", test row "Float vectors": the vectors of
# float_vectors.txt, read here, and the case that runs them through spec/isa,
# laid out here and never written to a file: IsaSamples.database gives the
# case float_vectors this text. Each function of the case loads the
# distinct operand patterns of its vectors into slots from slot 0, then
# computes each vector into slots of its own, as many as A spans: an f32
# result in one slot, a real result in two, a real comparison's 0 or 1 in
# the first of two slots whose second keeps the high word of A. A binary
# step's A is first a copy of its first operand; a step of one operand (a
# square root, a conversion) reads B alone. Each operand takes the slots of
# its role's span, so a conversion reads B at its source's width. A vector
# that faults (a conversion to an integer whose result is "overflow") is
# the last step of a function of its own, whose process ends in the fault
# with A's slots as they started, zero. The case
# also states the result of each arithmetic vector as a float_result fact,
# by which spec/isa runs the step (isa.dl says why); a comparison or a
# conversion is computed by the rules and gets none. The functions are
# filled in file order while their fuel stays within FUEL, and grouped
# PROGRAM_FUNCTIONS to a program: process i runs function i mod 16 of
# program i / 16. test_isa.rb
# checks that spec/isa's run of the case ends with the expected slots.
module FloatVectors
  module_function

  FILE = File.join(__dir__, "float_vectors.txt")

  # mnemonic, A's pattern (nil for a step of one operand), B's, the result;
  # the slots A and B span; whether the result is a 0 or 1 (compares) and
  # whether spec/isa takes it from a float_result fact (stated). A vector
  # that faults has no result.
  Vector = Data.define(:mnemonic, :a, :b, :result, :a_words, :b_words, :compares, :stated) do
    def unary? = a.nil?
    def faults? = result.nil?
  end

  # An operand a function loads: its pattern and the slots it takes (1 for
  # an f32 or an i32, 2 for a real or a 64-bit integer).
  Operand = Data.define(:pattern, :words)

  # The most fuel one function's run may take. Any bound works; a small one
  # keeps each run, and the report of a failing one, a few dozen steps.
  FUEL = 60

  # The most functions one program holds, so that each program stays an
  # image the runtime's fuzz target takes whole as a seed
  # (runtime/test/fuzz_admission.h: its function table and code bounds).
  PROGRAM_FUNCTIONS = 16

  # The vectors, each with its spans and kind from model, the checked model
  # of spec/isa's rules: an operand's span is the larger of the words its
  # role reads and writes (9 "Operand forms").
  def vectors(model)
    role = model.rows(:operand).to_h { [_1.name, [_1.reads, _1.writes].max] }
    rows = model.rows(:opcode).to_h { [_1.mnemonic, _1] }
    compares = model.rows(:float_operation).select { _1.compares == 1 }.map(&:name)
    ops = model.rows(:float_op).to_h { [_1.mnemonic, compares.include?(_1.operation)] }
    File.readlines(FILE, chomp: true).reject { _1.strip.empty? || _1.start_with?("#") }.map do |line|
      name, a, b, result = line.split
      row = rows.fetch(name)
      Vector.new(name, a == "-" ? nil : Integer(a, 16), Integer(b, 16),
                 result == "overflow" ? nil : Integer(result, 16),
                 role.fetch(row.a), role.fetch(row.b), ops[name] == true, ops[name] == false)
    end
  end

  # One function: its operands in slot order, and its vectors.
  Function = Data.define(:operands, :vectors) do
    # The fuel of its run, priced by cost (the opcode table's price of each
    # mnemonic): LI and LIH per operand word, then per vector a MOV per word
    # of A unless it reads B alone, and the step itself; then HALT.
    def fuel(cost)
      loads = operands.sum { (cost.fetch("LI") + cost.fetch("LIH")) * _1.words }
      steps = vectors.sum { |v| cost.fetch(v.mnemonic) + (v.unary? ? 0 : cost.fetch("MOV") * v.a_words) }
      loads + steps + cost.fetch("HALT")
    end

    def slot_of(operand) = operands.take_while { _1 != operand }.sum(&:words)
    def faults? = vectors.last.faults?
    def first_result = operands.sum(&:words)
  end

  # The functions of the case, laid out by model (the opcode table's number
  # and cost of each mnemonic).
  def functions(model)
    cost = model.rows(:opcode).to_h { [_1.mnemonic, _1.cost] }
    vectors(model).each_with_object([]) do |v, fs|
      grown = add(fs.last, v) if fs.last && !fs.last.faults? && !v.faults?
      if grown && grown.fuel(cost) <= FUEL
        fs[-1] = grown
      else
        fs << add(Function.new([], []), v)
      end
    end
  end

  def add(f, v)
    operands = f.operands.dup
    loads = [v.a && Operand.new(v.a, v.a_words), Operand.new(v.b, v.b_words)].compact
    loads.each { operands << _1 unless operands.include?(_1) }
    Function.new(operands, f.vectors + [v])
  end

  # The slots of function f when it halts.
  def slots(f)
    loaded = f.operands.flat_map { words(_1.pattern, _1.words) }
    loaded + f.vectors.flat_map do |v|
      next words(0, v.a_words) if v.faults?
      next words(v.result, v.a_words) unless v.compares && v.a_words == 2

      [v.result, words(v.a, 2)[1]]
    end
  end

  def words(pattern, n) = Array.new(n) { (pattern >> (32 * _1)) & 0xFFFF_FFFF }

  # The text of the case float_vectors, laid out by model, the checked
  # model of spec/isa's rules: its opcode table numbers and prices the
  # steps, and its constant wide_prefix makes the prefix of an operand
  # above 15.
  def case_text(model)
    number = model.rows(:opcode).to_h { [_1.mnemonic, _1.number] }
    prefix = model.rows(:constant).find { _1.name == :wide_prefix }.value
    head = <<~DL
      # Design 9 "Floating point", the float vectors (spec/isa/float_vectors.txt),
      # laid out by spec/isa/float_vectors.rb, whose header says how.
    DL
    programs = functions(model).each_slice(PROGRAM_FUNCTIONS).each_with_index.map do |fs, k|
      fns = fs.each_with_index.map { |f, i| function_text(f, i, number, prefix) }
      "program(id: :float_vectors_p#{k}, role: :test) {\n#{fns.join}}\n"
    end
    procs = functions(model).each_index.map do
      format("process(id: :float_vectors_%d, prog: :float_vectors_p%d, entry: %d, scratch: 0).\n",
             _1, _1 / PROGRAM_FUNCTIONS, _1 % PROGRAM_FUNCTIONS)
    end
    results = vectors(model).select(&:stated).map do |v|
      format("float_result(mnemonic: %s, x: 0x%X, y: 0x%X, value: 0x%X).\n",
             v.mnemonic.inspect, v.a || v.b, v.b, v.result)
    end
    "#{head}#{programs.join}#{procs.join}#{results.uniq.join}"
  end

  def function_text(f, id, number, prefix)
    unit = ->(mnemonic, a, b, k = nil) { instr(number.fetch(mnemonic), prefix, a, b, k, mnemonic) }
    units = []
    f.operands.each do |operand|
      at = f.slot_of(operand)
      words(operand.pattern, operand.words).each_with_index do |w, i|
        units.concat(unit.("LI", at + i, 0, w & 0xFFFF))
        units.concat(unit.("LIH", at + i, 0, w >> 16))
      end
    end
    at = f.first_result
    f.vectors.each do |v|
      b = f.slot_of(Operand.new(v.b, v.b_words))
      unless v.unary?
        a = f.slot_of(Operand.new(v.a, v.a_words))
        v.a_words.times { units.concat(unit.("MOV", at + _1, a + _1)) }
      end
      units.concat(unit.(v.mnemonic, at, b))
      at += v.a_words
    end
    units.concat(unit.("HALT", 0, 0))
    lines = units.each_with_index.map do |(value, note), i|
      code = format("    code(at: %-3s value: 0x%04X).", "#{i},", value)
      note ? "#{code}  # #{note}\n" : "#{code}\n"
    end
    "  function(id: #{id}, last_slot: #{at - 1}) {\n#{lines.join}  }\n"
  end

  # The units of one instruction in design 9's layout (opcode byte, then A's
  # and B's low four bits), each [value, note]: the prefix first when an
  # operand is above 15 (its byte, then A's and B's high four bits), and k
  # after it when the instruction has a trailing unit (k not nil; B unused).
  def instr(op, prefix, a, b, k, name)
    note = k ? format("%s r%d,0x%X", name, a, k) : "#{name} r#{a},r#{b}"
    out = []
    out << [(prefix << 8) | ((a >> 4) << 4) | (k ? 0 : b >> 4), nil] if a > 15 || (!k && b > 15)
    out << [(op << 8) | ((a & 0xF) << 4) | (k ? 0 : b & 0xF), note]
    out << [k, nil] if k
    out
  end
end
