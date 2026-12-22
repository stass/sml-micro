# frozen_string_literal: true

# Every operation of the family at both widths on 0, 1, -1, the minimum and
# the maximum, and the result each gives by the language's definitions of the
# operations, written here in Ruby's own integers and independent of
# spec/isa's rules. The cases edges.dl and pair_edges.dl hold one function for
# each entry of FUNCTIONS, laid out as described there; test_isa.rb compares
# each process's last slots with slots() below.
module IntegerVectors
  module_function

  # The five values, by index, at a width: 0, 1, -1, the minimum, the maximum.
  def values(width) = [0, 1, -1, -(1 << (width - 1)), (1 << (width - 1)) - 1]

  # Operand pairs as indexes into values(): C has each value once as A and
  # once as B. The checked operations and the divisions leave out the pairs
  # that fault (the fault cases are their own processes); EQUAL adds a value
  # compared with itself. A shift by an immediate pairs a value with a count.
  C = [[0, 1], [1, 2], [2, 3], [3, 4], [4, 0]].freeze
  EQUAL = (C + [[4, 4]]).freeze
  ADDO = [[0, 1], [1, 2], [2, 4], [3, 4], [4, 0], [0, 3]].freeze
  SUBO = [[0, 1], [1, 2], [2, 3], [3, 0], [4, 0], [0, 4], [3, 2]].freeze
  MULO = [[0, 1], [1, 2], [2, 4], [3, 1], [4, 0], [0, 3], [4, 2]].freeze
  DIVIDE = [[0, 1], [1, 4], [2, 3], [3, 4], [4, 2], [3, 1], [4, 1]].freeze
  def shift_counts(width) = [[0, width - 1], [1, width - 2], [2, 1], [3, 0], [4, width - 1], [3, 1]]
  WIDTHS = [[0, 16], [1, 1], [2, 31], [3, 31], [4, 16]].freeze

  # One function each: process name, width, and its operations with their
  # pairs. Fuel bounds a run at 64, so each function holds what fits.
  FUNCTIONS = [
    [:edges_add, 32, [["ADD", C], ["SUB", C], ["MUL", C], ["AND", C], ["OR", C]]],
    [:edges_compare, 32, [["XOR", EQUAL], ["EQ", EQUAL], ["LT", EQUAL], ["LTU", EQUAL]]],
    [:edges_checked, 32, [["ADDO", ADDO], ["SUBO", SUBO], ["MULO", MULO]]],
    [:edges_quot, 32, [["QUOT", DIVIDE], ["REM", DIVIDE]]],
    [:edges_div, 32, [["DIV", DIVIDE], ["MOD", DIVIDE]]],
    [:edges_divu, 32, [["DIVU", DIVIDE], ["REMU", DIVIDE]]],
    [:edges_shift, 32, [["SHL", shift_counts(32)], ["SHR", shift_counts(32)], ["SAR", shift_counts(32)],
                        ["SEXT", WIDTHS], ["ZEXT", WIDTHS]]],
    [:edges_shiftv, 32, [["SHLV", C], ["SHRV", C], ["SARV", C]]],
    [:pair_add, 64, [["ADD64", C], ["SUB64", C], ["MUL64", C]]],
    [:pair_checked, 64, [["ADDO64", ADDO], ["SUBO64", SUBO]]],
    [:pair_mulo, 64, [["MULO64", MULO]]],
    [:pair_compare, 64, [["EQ64", EQUAL], ["LT64", EQUAL], ["LTU64", EQUAL]]],
    [:pair_quot, 64, [["QUOT64", DIVIDE]]],
    [:pair_rem, 64, [["REM64", DIVIDE]]],
    [:pair_div, 64, [["DIV64", DIVIDE]]],
    [:pair_mod, 64, [["MOD64", DIVIDE]]],
    [:pair_divu, 64, [["DIVU64", DIVIDE]]],
    [:pair_remu, 64, [["REMU64", DIVIDE]]],
    [:pair_shift, 64, [["SHL64", shift_counts(64)], ["SHR64", shift_counts(64)], ["SAR64", shift_counts(64)]]],
    [:pair_shiftv, 64, [["SHLV64", C], ["SHRV64", C], ["SARV64", C]]]
  ].freeze

  # The compare-and-branch rows, which the case compare_branch.dl runs: one
  # function each, run by the process of the same name, which loads the listed
  # values into slots 0 upward. Each pair is a test: the value by the first
  # index in A, and in B the value by the second index or, for a row against a
  # constant, that constant. A branch that is taken skips the one LI after it,
  # which writes 1 to the test's own slot, so the slot is 0 where the row's
  # relation holds and 1 where it fails.
  ALL_PAIRS = (0..4).to_a.product((0..4).to_a).freeze
  # Words that differ from the first in one bit: the lowest, the two about
  # the middle of the word, and the sign.
  ONE_BIT = [0x1234_5678, *[0, 15, 16, 31].map { 0x1234_5678 ^ (1 << _1) }].freeze
  # The words about each constant c, one below it, itself and one above.
  AROUND = [14, 15, 16, 17, 253, 254, 255, 256].freeze
  AROUND_TESTS = [15, 16, 254, 255].flat_map { |c| [c - 1, c, c + 1].map { [AROUND.index(_1), c] } }.freeze
  # Words whose low bits are a constant and one higher bit is not zero.
  HIGH_BIT = [0x100, 0x8000_0000, 0x1_000F, 0x1FF, 0xFFFF_FFFF].freeze
  HIGH_BIT_TESTS = [[0, 0], [1, 0], [2, 15], [3, 255], [4, 255], [4, 15]].freeze
  BRANCHES = [
    [:branch_equal, "JEQ", values(32), ALL_PAIRS],
    [:branch_below, "JLT", values(32), ALL_PAIRS],
    [:branch_equal_constant, "JEQI", values(32), (0..4).to_a.product([0, 1, 15, 16, 255])],
    [:branch_below_constant, "JLTI", values(32), (0..4).to_a.product([0, 1, 15, 16, 255])],
    [:branch_equal_around, "JEQI", AROUND, AROUND_TESTS],
    [:branch_below_around, "JLTI", AROUND, AROUND_TESTS],
    [:branch_equal_one_bit, "JEQ", ONE_BIT, (0..4).flat_map { [[0, _1], [_1, 0]] } + [[4, 4]]],
    [:branch_equal_high_bit, "JEQI", HIGH_BIT, HIGH_BIT_TESTS],
    [:branch_below_high_bit, "JLTI", HIGH_BIT, HIGH_BIT_TESTS]
  ].freeze

  # The checked addition of a constant, which the case add_constant.dl runs:
  # the words that its first function loads, and each sum as the index of a word and a
  # constant. The first sums write a slot of their own; those of IN_PLACE have
  # A and B the same slot, a copy of the word. The least and the greatest
  # constant meet the words whose sum is just inside the signed range.
  ADD_WORDS = [0, 1, -1, -(1 << 31), (1 << 31) - 1, (1 << 31) - 1 - 32_767, -(1 << 31) + 32_768].freeze
  ADD_APART = [[0, 0], [0, 32_767], [0, -32_768], [1, -1], [2, 1], [4, 0], [4, -1], [4, -32_768],
               [3, 0], [3, 1], [3, 32_767], [5, 32_767], [6, -32_768]].freeze
  ADD_IN_PLACE = [[1, -1], [2, 1], [5, 32_767], [6, -32_768]].freeze

  # Operations whose B is an immediate, and those whose B is one slot
  # holding a count (at 64 bits, the low word of the pair named by the
  # second index).
  IMMEDIATE = %w[SHL SHR SAR SEXT ZEXT SHL64 SHR64 SAR64].freeze
  COUNT = %w[SHLV SHRV SARV SHLV64 SHRV64 SARV64].freeze
  COMPARE = %w[EQ LT LTU EQ64 LT64 LTU64].freeze

  def wrap(v, width) = v % (1 << width)
  def signed(u, width) = u >= (1 << (width - 1)) ? u - (1 << width) : u

  # Quotient toward zero: the quotient of the magnitudes, negative when the
  # signs differ.
  def quot(s, t) = ((s.abs / t.abs) * ((s.negative? ^ t.negative?) ? -1 : 1))

  # The result of op on x and y (or x and the count n) at width, by the
  # language's definition: an integer of either sign, before it is taken as
  # width bits. Ruby's / and % round toward negative infinity, as div and mod
  # do.
  def result(op, x, y, width)
    u = wrap(x, width)
    w = wrap(y, width)
    case op.delete_suffix("64")
    when "ADD", "ADDO" then x + y
    when "SUB", "SUBO" then x - y
    when "MUL", "MULO" then x * y
    when "QUOT" then quot(x, y)
    when "REM" then x - y * quot(x, y)
    when "DIV" then x / y
    when "MOD" then x % y
    when "DIVU" then u / w
    when "REMU" then u % w
    when "AND" then u & w
    when "OR" then u | w
    when "XOR" then u ^ w
    when "EQ" then u == w ? 1 : 0
    when "LT" then x < y ? 1 : 0
    when "LTU" then u < w ? 1 : 0
    when "SHL", "SHLV" then y >= width ? 0 : u << y
    when "SHR", "SHRV" then y >= width ? 0 : u >> y
    when "SAR", "SARV" then x >> [y, width - 1].min
    when "SEXT" then signed(u & ((1 << y) - 1), y)
    when "ZEXT" then u & ((1 << y) - 1)
    else raise ArgumentError, op
    end
  end

  # The slots of the process of an entry of BRANCHES when it halts: its
  # values as they were, then for each test 0 if the row's relation holds of
  # the two words and 1 if not.
  def branch_slots(op, vs, tests)
    outcomes = tests.map do |i, j|
      x = signed(wrap(vs[i], 32), 32)
      y = op.end_with?("I") ? j : signed(wrap(vs[j], 32), 32)
      (op.start_with?("JEQ") ? x == y : x < y) ? 0 : 1
    end
    vs.map { wrap(_1, 32) } + outcomes
  end

  # The slots of the process add_constant when it halts.
  def sum_slots = (ADD_WORDS + (ADD_APART + ADD_IN_PLACE).map { |i, k| ADD_WORDS[i] + k }).map { wrap(_1, 32) }

  # The words of a value of width bits, low word first.
  def words(v, width) = (0...(width / 32)).map { (wrap(v, width) >> (32 * _1)) & 0xFFFF_FFFF }

  # The count a COUNT operation reads: the word in its B slot, at 64 bits
  # the low word of the pair.
  def count(v) = wrap(v, 32)

  # The slots of a function's process when it halts: the five values, then
  # each result in order. A comparison at 64 bits writes its first slot and
  # keeps A's high word.
  def slots(width, ops)
    vs = values(width)
    results = ops.flat_map do |op, pairs|
      pairs.flat_map do |i, j|
        x = vs[i]
        y = if IMMEDIATE.include?(op) then j
            elsif COUNT.include?(op) then count(vs[j])
            else vs[j]
            end
        r = words(result(op, x, y, width), width)
        width == 64 && COMPARE.include?(op) ? [r[0], words(x, 64)[1]] : r
      end
    end
    vs.flat_map { words(_1, width) } + results
  end
end
