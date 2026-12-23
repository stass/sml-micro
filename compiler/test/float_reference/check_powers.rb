# frozen_string_literal: true

# The powers of five that basis/real.sml writes a float with, against the
# same in exact arithmetic.  An entry off by one changes the digits of so few
# floats that no set of them would show it.
#
#   ruby check_powers.rb real.sml
#
# Exits 1 naming the tables that differ.

module FloatPowers
  STEP = 26
  # The conversion reads 5^i for i to 325 and 5^-i for i to 290, each to 125
  # bits; the last integer of errors reaches the power 303.
  UPS = 326
  DOWNS = 304
  BITS = 125
  HALF = 1 << 64

  module_function

  def top_bits(value, bits) = bits >= 0 ? value >> bits : value << -bits

  # 5^i cut to its highest bits.
  def up(i) = top_bits(5**i, (5**i).bit_length - BITS)

  # The integer above 5^-i scaled to as many bits.
  def down(i) = (1 << ((5**i).bit_length - 1 + BITS)) / 5**i + 1

  def lost_bits(high, low) = (5**high).bit_length - (5**low).bit_length

  # What the product of two table entries falls short by, for each power: two
  # bits a power, sixteen powers an integer.
  def errors(count)
    (0...count).each_slice(16).map do |powers|
      powers.each_with_index.sum do |i, position|
        error = yield(i)
        raise "5^#{i} is off by #{error}, which two bits do not hold" unless error.between?(0, 3)

        error << (2 * position)
      end
    end
  end

  def up_error(i)
    known = i / STEP * STEP
    up(i) - (5**(i - known) * up(known) >> lost_bits(i, known))
  end

  def down_error(i)
    known = (i + STEP - 1) / STEP * STEP
    return 0 if known == i

    down(i) - ((5**(known - i) * (down(known) - 1) >> lost_bits(known, i)) + 1)
  end

  def parts(values) = values.flat_map { _1.divmod(HALF) }

  def expected
    { "fives" => (0...STEP).map { 5**_1 },
      "ups" => parts((0...UPS).step(STEP).map { up(_1) }),
      "downs" => parts((0...DOWNS + STEP).step(STEP).map { down(_1) }),
      "upErrors" => errors(UPS) { up_error(_1) },
      "downErrors" => errors(DOWNS) { down_error(_1) } }
  end

  def table(source, name)
    text = source[/^  val #{name}\b[^=]*= Vector\.fromList\s*\[([^\]]*)\]/, 1] or raise "no table #{name}"
    text.scan(/0wx(\h+)/).map { |digits,| digits.hex }
  end

  def main(path)
    source = File.read(path)
    wrong = expected.reject { |name, values| table(source, name) == values }.keys
    return if wrong.empty?

    warn "check_powers.rb: #{path}: not the powers of five: #{wrong.join(', ')}"
    exit 1
  end
end

FloatPowers.main(ARGV.fetch(0)) if $PROGRAM_NAME == __FILE__
