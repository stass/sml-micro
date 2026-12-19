# frozen_string_literal: true

# Reference values for the Basis float functions and for the shortest
# decimal form of a float, computed in exact rational and high-precision
# decimal arithmetic that shares nothing with the code they check.
#
#   ruby generate.rb math      writes the function vectors
#   ruby generate.rb shortest  writes the shortest-digit vectors
#
# Every input is chosen here (special values, boundaries of argument
# reduction, overflow and the subnormals, and values drawn from a fixed
# seed), so the output is the same on every run and host.  A value is
# written only when its rounding is certain: an approximation is computed
# at two precisions, both must round to the same float, and the value must
# lie clear of that float and of the midpoints beside it; otherwise both
# precisions grow, and past the largest the generator stops with an error
# naming the input.
#
# A math line is `FUNCTION TYPE ARG... RESULT DIRECTION`: the arguments and
# the result as bit patterns in hexadecimal, or `nan` for a NaN result.
# RESULT is the exact value rounded to nearest, ties to even, and DIRECTION
# says where the exact value lies: `=` it is RESULT (special values and
# exact results, an overflow to infinity included), `<` below RESULT, `>`
# above it.  A function promising an error below K units in the last place
# meets it on a `<` or `>` line when its result is RESULT, or up to K floats
# from RESULT toward the exact value, or up to K - 1 floats away from it,
# counting floats as steps; a `=` line is met only by RESULT itself.
#
# A shortest line is `TYPE BITS DIGITS EXPONENT` for a positive finite
# float: the fewest significant decimal digits whose value reads back to
# the float under rounding to nearest, ties to even; among those the one
# nearest the float, a tie going to the even last digit.  The value is
# 0.DIGITS times ten to the EXPONENT, as SML's toDecimal states it.

require "bigdecimal"
require "bigdecimal/math"

module FloatReference
  class Error < StandardError; end

  # An IEEE 754 binary interchange format.  A decoded value is a Rational
  # (positive zero included) or one of NEG_ZERO, POS_INF, NEG_INF, NAN.
  Format = Data.define(:name, :width, :fraction_bits, :bias) do
    def digits = (width + 3) / 4
    def sign_bit = 1 << (width - 1)
    def fraction_mask = (1 << fraction_bits) - 1
    def field_max = (1 << (width - 1 - fraction_bits)) - 1
    def infinity_bits = field_max << fraction_bits
    def max_finite_bits = infinity_bits - 1
    def min_exponent = 1 - bias

    def decode(bits)
      negative = bits.anybits?(sign_bit)
      magnitude = bits & ~sign_bit
      if magnitude > infinity_bits then NAN
      elsif magnitude == infinity_bits then negative ? NEG_INF : POS_INF
      elsif magnitude.zero? then negative ? NEG_ZERO : Rational(0)
      else negative ? -magnitude_value(magnitude) : magnitude_value(magnitude)
      end
    end

    # The value of a positive bit pattern; the pattern above the largest
    # finite one stands for the power of two an unbounded exponent would give.
    def magnitude_value(magnitude)
      field = magnitude >> fraction_bits
      fraction = magnitude & fraction_mask
      return Rational(fraction) * Rational(2)**(min_exponent - fraction_bits) if field.zero?

      Rational(fraction | (1 << fraction_bits)) * Rational(2)**(field - bias - fraction_bits)
    end

    def encode(value)
      case value
      when NAN then infinity_bits | (1 << (fraction_bits - 1))
      when POS_INF then infinity_bits
      when NEG_INF then sign_bit | infinity_bits
      when NEG_ZERO then sign_bit
      else round(value)
      end
    end

    # Rounds a Rational to nearest, ties to even, with gradual underflow
    # and overflow to infinity.
    def round(value)
      return 0 if value.zero?

      sign = value.negative? ? sign_bit : 0
      a = value.abs
      e = a.numerator.bit_length - a.denominator.bit_length
      e -= 1 if a < Rational(2)**e
      e = [e, min_exponent].max
      n = FloatReference.round_half_even(a / Rational(2)**(e - fraction_bits))
      if n == 1 << (fraction_bits + 1)
        n >>= 1
        e += 1
      end
      return sign | infinity_bits if e > bias

      field = n < (1 << fraction_bits) ? 0 : e + bias
      sign | (field << fraction_bits) | (n & fraction_mask)
    end

    def hex(bits) = format("%0#{digits}x", bits)
  end

  NEG_ZERO = :neg_zero
  POS_INF = :pos_inf
  NEG_INF = :neg_inf
  NAN = :nan

  REAL = Format.new(name: "real", width: 64, fraction_bits: 52, bias: 1023)
  F32 = Format.new(name: "f32", width: 32, fraction_bits: 23, bias: 127)

  def self.round_half_even(q)
    f = q.floor
    d = q - f
    return f if d < Rational(1, 2)
    return f + 1 if d > Rational(1, 2)

    f.even? ? f : f + 1
  end

  # What a function gives for one input: a value known exactly, or an
  # approximation computed to a requested number of decimal digits.
  Exact = Data.define(:value)
  Approx = Data.define(:compute)

  # The special values follow SML's MATH signature; every other result is
  # the mathematical function's value.
  module Functions
    module_function

    def nan?(v) = v == NAN
    def inf?(v) = [POS_INF, NEG_INF].include?(v)
    def zero?(v) = v == NEG_ZERO || (v.is_a?(Rational) && v.zero?)
    def negative?(v) = [NEG_ZERO, NEG_INF].include?(v) || (v.is_a?(Rational) && v.negative?)
    def positive?(v) = !nan?(v) && !zero?(v) && !negative?(v)
    def integer?(v) = v.is_a?(Rational) && v.denominator == 1
    def odd_integer?(v) = integer?(v) && v.numerator.odd?
    def signed_zero(negative) = negative ? NEG_ZERO : Rational(0)

    def magnitude(v)
      return Float::INFINITY if inf?(v)

      zero?(v) ? Rational(0) : v.abs
    end

    def decimal(r, prec) = BigDecimal(r, prec)

    def pi(prec) = BigMath.PI(prec)

    def sin(x) = trig(x, :sin)
    def cos(x) = trig(x, :cos)

    def trig(x, which)
      return Exact.new(NAN) if nan?(x) || inf?(x)
      return Exact.new(which == :sin ? x : Rational(1)) if zero?(x)

      Approx.new(->(prec) { reduced_trig(x, which, prec) })
    end

    # Reduces x by the nearest multiple of pi/2, with pi carried to enough
    # digits that the remainder keeps prec significant ones.
    def reduced_trig(x, which, prec)
      wide = prec + 340 + Math.log10([x.abs, 1].max.to_f).ceil
      half_pi = pi(wide) / 2
      xd = decimal(x, wide + 340)
      k = (xd / half_pi).round
      y = xd.sub(half_pi.mult(k, wide), wide)
      quadrant = (k % 4 + (which == :cos ? 1 : 0)) % 4
      value = quadrant.even? ? BigMath.sin(y, prec) : BigMath.cos(y, prec)
      quadrant >= 2 ? -value : value
    end

    def atan(t, prec)
      return BigMath.atan(t, prec) if t <= 1

      pi(prec + 10) / 2 - BigMath.atan(BigDecimal(1).div(t, prec + 10), prec + 10)
    end

    def atan2(y, x)
      return Exact.new(NAN) if nan?(y) || nan?(x)

      ny = negative?(y)
      signed = ->(f) { Approx.new(->(prec) { ny ? -f.(prec) : f.(prec) }) }
      if zero?(y)
        return Exact.new(signed_zero(ny)) unless negative?(x)

        return signed.(->(prec) { pi(prec) })
      end
      if zero?(x)
        return Approx.new(->(prec) { ny ? -pi(prec) / 2 : pi(prec) / 2 })
      end
      if inf?(y)
        return signed.(->(prec) { pi(prec) / 2 }) unless inf?(x)
        return signed.(->(prec) { pi(prec) / 4 }) if x == POS_INF

        return signed.(->(prec) { pi(prec) * 3 / 4 })
      end
      return Exact.new(signed_zero(ny)) if x == POS_INF
      return signed.(->(prec) { pi(prec) }) if x == NEG_INF

      ratio = y.abs / x.abs
      signed.(lambda do |prec|
        a = atan(decimal(ratio, prec + 20), prec + 10)
        negative?(x) ? pi(prec + 10) - a : a
      end)
    end

    def exp(x)
      return Exact.new(x) if nan?(x) || x == POS_INF
      return Exact.new(Rational(0)) if x == NEG_INF
      return Exact.new(Rational(1)) if zero?(x)

      Approx.new(->(prec) { BigMath.exp(decimal(x, prec + 340), prec) })
    end

    def ln(x)
      return Exact.new(NAN) if nan?(x) || negative?(x) && !zero?(x)
      return Exact.new(NEG_INF) if zero?(x)
      return Exact.new(POS_INF) if x == POS_INF
      return Exact.new(Rational(0)) if x == 1

      Approx.new(->(prec) { BigMath.log(decimal(x, prec + 340), prec) })
    end

    # The rows of SML's table for pow, in order; the first that matches
    # decides.
    def pow(x, y)
      return Exact.new(Rational(1)) if zero?(y)
      return Exact.new(NAN) if nan?(x) || nan?(y)
      return pow_infinite_exponent(x, y) if inf?(y)
      return Exact.new(positive?(y) ? POS_INF : Rational(0)) if x == POS_INF
      return pow_negative_infinity(y) if x == NEG_INF
      return pow_zero(x, y) if zero?(x)
      return Exact.new(NAN) if negative?(x) && !integer?(y)
      return Exact.new(x**y.numerator) if integer?(y) && y.abs <= 1100

      sign = negative?(x) && odd_integer?(y) ? -1 : 1
      Approx.new(lambda do |prec|
        l = BigMath.log(decimal(x.abs, prec + 340), prec + 20)
        sign * BigMath.exp(l.mult(decimal(y, prec + 340), prec + 20), prec)
      end)
    end

    def pow_infinite_exponent(x, y)
      m = magnitude(x)
      return Exact.new(NAN) if m == 1

      Exact.new((m > 1) == (y == POS_INF) ? POS_INF : Rational(0))
    end

    def pow_negative_infinity(y)
      odd = odd_integer?(y)
      return Exact.new(odd ? NEG_INF : POS_INF) if positive?(y)

      Exact.new(odd ? NEG_ZERO : Rational(0))
    end

    def pow_zero(x, y)
      odd_negative = odd_integer?(y) && x == NEG_ZERO
      return Exact.new(odd_negative ? NEG_ZERO : Rational(0)) if positive?(y)

      Exact.new(odd_negative ? NEG_INF : POS_INF)
    end
  end

  # Turns a function's result into a vector line's RESULT and DIRECTION.
  module Rounding
    module_function

    PRECISIONS = [[60, 90], [200, 260], [700, 800], [1500, 1700]].freeze

    def result(format, outcome, label)
      case outcome
      in Exact(value) then exact(format, value, label)
      in Approx(compute) then approximate(format, compute, label)
      end
    end

    def exact(format, value, label)
      return ["nan", "="] if value == NAN
      return [format.hex(format.encode(value)), "="] unless value.is_a?(Rational)

      bits = format.round(value)
      [format.hex(bits), direction(format, value, bits, label)]
    end

    def direction(format, value, bits, label)
      if (bits & ~format.sign_bit) == format.infinity_bits
        raise Error, "#{label}: too near overflow to state" unless past_overflow?(format, value)

        return "="
      end
      rounded = format.decode(bits)
      rounded = Rational(0) if rounded == NEG_ZERO
      return "=" if value == rounded

      value < rounded ? "<" : ">"
    end

    # Whether a value overflows by more than two units in the last place of
    # the largest finite float, so that every promised bound gives infinity.
    def past_overflow?(format, value)
      limit = format.magnitude_value(format.infinity_bits)
      value.abs >= limit + Rational(2)**(format.bias - format.fraction_bits + 1)
    end

    def approximate(format, compute, label)
      PRECISIONS.each do |low, high|
        decided = decide(format, compute.(low).to_r, compute.(high).to_r, low)
        return [format.hex(decided[0]), decided[1]] if decided
      end
      raise Error, "#{label}: rounding not decided at #{PRECISIONS.last.last} digits"
    end

    # The float both approximations round to and the side of it the value
    # lies on, or nil when they disagree or lie too near that float or a
    # midpoint beside it for the lower precision to tell.
    def decide(format, coarse, fine, low)
      bits = format.round(fine)
      return nil unless format.round(coarse) == bits

      magnitude = bits & ~format.sign_bit
      if magnitude == format.infinity_bits
        return past_overflow?(format, fine) ? [bits, "="] : nil
      end

      tolerance = fine.abs * Rational(1, 10**(low - 10))
      rounded = format.magnitude_value(magnitude)
      above = fine.abs > rounded
      return nil if (fine.abs - rounded).abs <= tolerance

      neighbor = format.magnitude_value(above ? magnitude + 1 : magnitude - 1)
      return nil if (fine.abs - (rounded + neighbor) / 2).abs <= tolerance

      [bits, above == fine.positive? ? ">" : "<"]
    end
  end

  # The inputs of each function, as bit patterns of the format.
  module Inputs
    module_function

    SEED = 20_261_218

    def specials(format)
      [Rational(0), NEG_ZERO, POS_INF, NEG_INF, NAN].map { format.encode(_1) }
    end

    def values(format, list) = list.map { format.round(Rational(_1)) }

    def log_uniform(format, rng, count, low, high, signed: true)
      Array.new(count) do
        v = 2.0**(low + rng.rand * (high - low))
        v = -v if signed && rng.rand < 0.5
        format.round(Rational(v))
      end
    end

    def largest_magnitude(format) = format.fraction_bits == 52 ? 1023 : 127

    def unary(format, name, rng)
      top = largest_magnitude(format)
      tiny = [1, format.fraction_mask, 1 << format.fraction_bits]
      case name
      when :sin, :cos
        specials(format) + tiny + values(format, [1e-8, 0.5, 1, 2, 3, Math::PI / 4, Math::PI / 2, Math::PI,
                                                  3 * Math::PI / 2, 2 * Math::PI, 100, 1e5, 1_000_000.5, 1e7,
                                                  1e22, 1e30]) +
          [format.max_finite_bits] + log_uniform(format, rng, 40, -30, 30) +
          log_uniform(format, rng, 12, 30, top - 1)
      when :exp
        overflow = format.fraction_bits == 52 ? [709.0, 709.7, 710.0, 1000.0] : [88.0, 88.7, 89.0, 200.0]
        underflow = format.fraction_bits == 52 ? [-708.0, -740.0, -745.0, -746.0, -1000.0] : [-87.0, -100.0, -103.0, -104.0, -200.0]
        specials(format) + tiny + values(format, [1, -1, 0.5, 1e-10, -1e-10, 2, 10, -10] + overflow + underflow) +
          Array.new(40) { format.round(Rational(underflow[2] + rng.rand * (overflow[1] - underflow[2]))) }
      when :ln
        specials(format) + tiny + [format.max_finite_bits] +
          values(format, [1, 2, 0.5, 10, Math::E, -1, 1 + 2.0**-format.fraction_bits, 1 - 2.0**-(format.fraction_bits + 1),
                          0.999, 1.001]) +
          log_uniform(format, rng, 40, -top, top, signed: false)
      end
    end

    def pow(format, rng)
      inf = POS_INF
      specials_pairs = [[NAN, 0], [2, inf], [0.5, inf], [2, NEG_INF], [0.5, NEG_INF], [inf, 2], [inf, -2],
                        [NEG_INF, 3], [NEG_INF, 2], [NEG_INF, -3], [NEG_INF, -2], [2, NAN], [NAN, 1], [1, inf],
                        [-1, NEG_INF], [-2, 0.5], [NEG_ZERO, -3], [0, -3], [NEG_ZERO, -2], [NEG_ZERO, 3],
                        [0, 3], [NEG_ZERO, 2], [1, NAN], [-1, 2], [NEG_ZERO, NEG_INF]]
      top = largest_magnitude(format)
      exact_pairs = [[2, 10], [3, 3], [-2, 3], [10, 10], [10, 22], [10, 23], [2, -(top + format.fraction_bits - 1)],
                     [2, top], [2, top + 2], [0.5, top + format.fraction_bits + 2], [-3, 3], [7, -2]]
      inexact_pairs = [[2, 0.5], [10, -0.5], [1.0000001, 1e7], [0.9999999, 1e7], [3, 1.5], [-3, 5], [1e-3, 1.0 / 3]]
      pairs = (specials_pairs + exact_pairs + inexact_pairs).map do |x, y|
        [x, y].map { _1.is_a?(Symbol) ? format.encode(_1) : format.round(Rational(_1)) }
      end
      pairs + Array.new(40) do
        x = format.round(Rational(2.0**(-20 + rng.rand * 40)))
        y = format.round(Rational(-50 + rng.rand * 100))
        [x, y]
      end
    end

    def atan2(format, rng)
      edge = [Rational(0), NEG_ZERO, POS_INF, NEG_INF, Rational(1), Rational(-1), NAN].map { format.encode(_1) }
      tiny = format.round(Rational(2.0**-(format.fraction_bits + 20)))
      huge = format.round(Rational(2.0**(largest_magnitude(format) - 20)))
      grid = edge.product(edge)
      extremes = [[tiny, huge], [huge, tiny], [1, format.round(Rational(1))], [tiny, format.round(Rational(-1))]]
      grid + extremes + Array.new(40) { [log_uniform(format, rng, 1, -30, 30)[0], log_uniform(format, rng, 1, -30, 30)[0]] }
    end
  end

  MATH_HEADER = [
    "# Reference values of sin, cos, atan2, exp, ln and pow for real and f32,",
    "# generated in exact and high-precision arithmetic; regenerate, never edit.",
    "# FUNCTION TYPE ARG... RESULT DIRECTION: bit patterns in hexadecimal; RESULT",
    "# is the exact value rounded to nearest, ties to even, or nan; DIRECTION is",
    "# = when RESULT is exact (an overflow to infinity included), < when the exact",
    "# value lies below RESULT, > when above it."
  ].freeze

  SHORTEST_HEADER = [
    "# The shortest decimal form of real and f32 values, generated in exact",
    "# arithmetic; regenerate, never edit.  TYPE BITS DIGITS EXPONENT: the fewest",
    "# significant digits that read back to the float under rounding to nearest,",
    "# ties to even, nearest the float among those, a tie to the even last digit;",
    "# the value is 0.DIGITS times ten to the EXPONENT."
  ].freeze

  module_function

  def math_lines
    rng = Random.new(Inputs::SEED)
    [REAL, F32].flat_map do |format|
      %i[sin cos exp ln].flat_map do |name|
        Inputs.unary(format, name, rng).uniq.map { math_line(format, name, [_1]) }
      end + Inputs.atan2(format, rng).uniq.map { math_line(format, :atan2, _1) } +
        Inputs.pow(format, rng).uniq.map { math_line(format, :pow, _1) }
    end
  end

  def math_line(format, name, args)
    label = "#{name} #{format.name} #{args.map { format.hex(_1) }.join(' ')}"
    outcome = Functions.public_send(name, *args.map { format.decode(_1) })
    result, direction = Rounding.result(format, outcome, label)
    "#{label} #{result} #{direction}"
  end

  # The fewest digits that read back to the float, nearest it among those.
  def shortest(format, bits)
    x = format.magnitude_value(bits)
    low = (format.magnitude_value(bits - 1) + x) / 2
    high = (x + format.magnitude_value(bits + 1)) / 2
    inside = bits.even? ? ->(c) { low <= c && c <= high } : ->(c) { low < c && c < high }
    e10 = 0
    e10 += 1 while x >= Rational(10)**e10
    e10 -= 1 while x < Rational(10)**(e10 - 1)
    (1..).each do |n|
      unit = Rational(10)**(e10 - n)
      down = (x / unit).floor
      candidates = [down, down + 1].select { inside.(_1 * unit) }
      next if candidates.empty?

      k = candidates.min_by { [(_1 * unit - x).abs, _1.odd? ? 1 : 0] }
      text = k.to_s
      return [text.sub(/0+\z/, ""), e10 - n + text.length]
    end
  end

  # Ruby's own Float#to_s writes the shortest digits of a double by its own
  # algorithm; the two must agree.
  def ruby_digits(float)
    mantissa, exponent = float.to_s.split("e")
    whole, fraction = mantissa.split(".")
    digits = whole + fraction.to_s
    e10 = whole.length + exponent.to_i
    stripped = digits.sub(/\A0+/, "")
    e10 -= digits.length - stripped.length
    [stripped.sub(/0+\z/, ""), e10]
  end

  def shortest_inputs(format, rng)
    top = format.max_finite_bits
    named = [1, 2, format.fraction_mask, 1 << format.fraction_bits, top, top - 1] +
            Inputs.values(format, [1, 0.1, 0.2, 0.3, 2.0 / 3, 1e7, 1e15, 1e16, 1e21, 1e22, 1e23, 2.0**53, 2.0**63,
                                   123_456_789, 3.4e38, 1.17549435e-38, 9.999999e-6])
    random = Array.new(200) { (rng.rand(format.field_max) << format.fraction_bits) | rng.rand(1 << format.fraction_bits) }
    (named + random).reject { _1.zero? || _1 > top }.uniq
  end

  def shortest_lines
    rng = Random.new(Inputs::SEED)
    [REAL, F32].flat_map do |format|
      shortest_inputs(format, rng).map do |bits|
        digits, e10 = shortest(format, bits)
        if format == REAL
          float = [bits].pack("Q>").unpack1("G")
          raise Error, "shortest #{format.hex(bits)}: Ruby writes #{float}" unless ruby_digits(float) == [digits, e10]
        end
        "#{format.name} #{format.hex(bits)} #{digits} #{e10}"
      end
    end
  end

  def main(argv)
    lines = case argv
            in ["math"] then MATH_HEADER + math_lines
            in ["shortest"] then SHORTEST_HEADER + shortest_lines
            else raise Error, "usage: ruby generate.rb math|shortest"
            end
    puts lines
  rescue Error => e
    warn "generate.rb: #{e.message}"
    exit 1
  end
end

FloatReference.main(ARGV) if $PROGRAM_NAME == __FILE__
