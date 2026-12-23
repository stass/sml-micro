# frozen_string_literal: true

# Reference values for the Basis float functions and for the shortest
# decimal form of a float, computed in exact rational and high-precision
# decimal arithmetic that shares nothing with the code they check.
#
#   ruby generate.rb math      writes the function vectors
#   ruby generate.rb shortest  writes the shortest-digit vectors
#   ruby generate.rb wide      writes more of them, for the build
#
# Every input is chosen here (special values, boundaries of argument
# reduction, overflow and the subnormals, and values drawn from a fixed
# seed), so the output is the same on every run and host.  A line is
# written only when it is certain: the value is known exactly, or held in
# an interval (an approximation at two precisions with a margin, or bounds
# from directed rounding), and every value of the interval gives the same
# line; otherwise the precision grows, and past the largest the generator
# stops with an error naming the input.
#
# A math line is `FUNCTION TYPE ARG... RESULT LOW HIGH`, all bit patterns
# in hexadecimal.  RESULT is the exact value rounded to nearest, ties to
# even.  LOW and HIGH are the accepted results of least and greatest
# magnitude; a result is accepted when it has their sign bit and its
# magnitude bits lie between theirs.  Where the function must give one
# float bit for bit, LOW, HIGH and RESULT are that float: a special value
# (a NaN is the canonical quiet NaN), a table angle rounded correctly, or
# a representable power of two integral arguments.  Otherwise they bound
# the floats of the exact value's sign less than K units in the last place
# from it, K = 2 for atan2 and 1 for the rest, where a unit is the spacing
# of floats in the exact value's binade: the subnormal spacing below the
# normal range, the largest binade's beyond the largest finite float, and
# an infinity counts as the power of two after the largest finite float
# and is accepted for every value at or beyond it.
#
# A shortest line is `TYPE BITS DIGITS EXPONENT` for a positive finite
# float: the fewest significant decimal digits whose value reads back into
# the float's own format as that float, under rounding to nearest with
# binary ties to even; among those the one nearest the float, a decimal tie
# going to the even last digit.  The value is 0.DIGITS times ten to the
# EXPONENT, as SML's toDecimal states it.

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

    # The exponent e of the binade [2**e, 2**(e + 1)) whose spacing measures
    # the error at a positive value: the subnormals' below the normal range,
    # the largest binade's beyond the largest finite float.
    def binade(value)
      e = value.numerator.bit_length - value.denominator.bit_length
      e -= 1 if value < Rational(2)**e
      e.clamp(min_exponent, bias)
    end

    def ulp(value) = Rational(2)**(binade(value) - fraction_bits)

    # The positive pattern of the largest float not above a value, the
    # infinity pattern standing for the power of two after the largest
    # finite float.
    def floor_bits(value)
      return 0 unless value.positive?
      return infinity_bits if value >= magnitude_value(infinity_bits)

      # The quotient is the significand counted in units, its leading bit
      # included for a normal value; that bit adds one to the exponent
      # field, so the field is written one lower.  A subnormal has no
      # leading bit and field zero, which is e + bias - 1 at its binade.
      e = binade(value)
      significand = (value / Rational(2)**(e - fraction_bits)).floor
      ((e + bias - 1) << fraction_bits) + significand
    end

    # The positive patterns of the least and greatest floats less than BOUND
    # units in the last place from a positive value; an infinity is also
    # accepted for every value at or beyond the power of two it stands for.
    def permitted(value, bound)
      reach = bound * ulp(value)
      least = value < reach ? 0 : [floor_bits(value - reach) + 1, infinity_bits].min
      top = value + reach
      greatest = floor_bits(top)
      greatest -= 1 if magnitude_value(greatest) == top
      greatest = infinity_bits if value >= magnitude_value(infinity_bits)
      [least, greatest]
    end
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

  # What a function gives for one input.  Exact: a value the function
  # returns bit for bit where the format holds it and within its bound
  # elsewhere.  Known: a value known exactly that the function need only
  # meet within its bound.  Constant: a table angle, which the function
  # returns rounded correctly, bit for bit.  Approx: an approximation to a
  # requested number of decimal digits.  Enclosed: bounds that hold the
  # value, to a requested number of bits.
  Exact = Data.define(:value)
  Known = Data.define(:value)
  Constant = Data.define(:compute)
  Approx = Data.define(:compute)
  Enclosed = Data.define(:compute)

  # Bounds of a positive dyadic rational raised to a positive integer
  # power, by repeated squaring with each product rounded down for the
  # lower bound and up for the upper to a given number of bits.  A bound
  # is kept as a pair (m, e) meaning m * 2**e, so no product grows past the
  # requested bits however large the power.
  module Enclosure
    module_function

    # Every value beyond 2**LIMIT, or below 2**-LIMIT, gives the same line
    # in both formats as 2**LIMIT, or 2**-LIMIT, so a bound is clamped there.
    LIMIT = 1200

    def power(base, count, bits)
      scale = base.denominator.bit_length - 1
      raise Error, "power of #{base}: not a dyadic rational" unless base.denominator == 1 << scale

      low_base = high_base = [base.numerator, -scale]
      low = high = [1, 0]
      while count.positive?
        if count.odd?
          low = multiply(low, low_base, bits, up: false)
          high = multiply(high, high_base, bits, up: true)
        end
        count >>= 1
        next unless count.positive?

        low_base = multiply(low_base, low_base, bits, up: false)
        high_base = multiply(high_base, high_base, bits, up: true)
      end
      [clamped(low), clamped(high)]
    end

    def multiply(a, b, bits, up:)
      m = a[0] * b[0]
      shift = [m.bit_length - bits, 0].max
      q = m >> shift
      q += 1 if up && q << shift != m
      [q, a[1] + b[1] + shift]
    end

    def clamped(bound)
      m, e = bound
      top = e + m.bit_length - 1
      return Rational(2)**LIMIT if top > LIMIT
      return Rational(2)**-LIMIT if top < -LIMIT

      Rational(m) * Rational(2)**e
    end
  end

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

    # The rows of SML's table for atan2 give a signed zero or an angle, a
    # multiple of pi/4 with the sign of y; the rest is the arctangent.
    def atan2(y, x)
      return Exact.new(NAN) if nan?(y) || nan?(x)

      ny = negative?(y)
      angle = ->(quarters) { Constant.new(->(prec) { pi(prec) * (ny ? -quarters : quarters) / 4 }) }
      if zero?(y)
        return Exact.new(signed_zero(ny)) unless negative?(x)

        return angle.(4)
      end
      return angle.(2) if zero?(x)
      if inf?(y)
        return angle.(2) unless inf?(x)

        return angle.(x == POS_INF ? 1 : 3)
      end
      return Exact.new(signed_zero(ny)) if x == POS_INF
      return angle.(4) if x == NEG_INF

      ratio = y.abs / x.abs
      Approx.new(lambda do |prec|
        a = atan(decimal(ratio, prec + 20), prec + 10)
        a = pi(prec + 10) - a if negative?(x)
        ny ? -a : a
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
      return integral_pow(x, y.numerator) if integer?(y)

      sign = negative?(x) && odd_integer?(y) ? -1 : 1
      Approx.new(lambda do |prec|
        l = BigMath.log(decimal(x.abs, prec + 340), prec + 20)
        sign * BigMath.exp(l.mult(decimal(y, prec + 340), prec + 20), prec)
      end)
    end

    # Past this exponent an integral base other than 1 or -1 has a power
    # neither format holds, so the power is bounded instead of computed.
    EXACT_POWER_LIMIT = 1100

    # A power of two integral arguments is exact where the format holds it;
    # of a fractional base it need only meet the bound.
    def integral_pow(x, n)
      if n.abs <= EXACT_POWER_LIMIT || x.abs == 1
        value = x**n
        return integer?(x) ? Exact.new(value) : Known.new(value)
      end

      sign = negative?(x) && n.odd? ? -1 : 1
      Enclosed.new(lambda do |bits|
        low, high = Enclosure.power(x.abs, n.abs, bits)
        low, high = [1 / high, 1 / low] if n.negative?
        [sign * low, sign * high]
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

  # Turns a function's result into a vector line's RESULT, LOW and HIGH.
  module Rounding
    module_function

    # Decimal digits of the coarse and the fine approximation, in the order
    # tried; the value is taken to lie within GUARD_DIGITS fewer digits of
    # the fine one than the coarse one carries.
    PRECISIONS = [[60, 90], [200, 260], [700, 800], [1500, 1700]].freeze
    GUARD_DIGITS = 10
    ENCLOSURE_BITS = [128, 512, 2048].freeze

    def line(format, bound, outcome, label)
      case outcome
      in Exact(value) then exact(format, bound, value)
      in Known(value) then bounded(format, bound, value, value)
      in Constant(compute) then settle(label, intervals(compute)) { |lo, hi| constant(format, lo, hi) }
      in Approx(compute) then settle(label, intervals(compute)) { |lo, hi| bounded(format, bound, lo, hi) }
      in Enclosed(compute)
        settle(label, ENCLOSURE_BITS.lazy.map(&compute)) { |lo, hi| bounded(format, bound, lo, hi) }
      end
    end

    def exact(format, bound, value)
      bits = format.encode(value)
      return [bits, bits, bits] unless value.is_a?(Rational) && format.decode(bits) != value

      bounded(format, bound, value, value)
    end

    # The first interval whose every value gives the same line decides it.
    def settle(label, intervals)
      intervals.each do |lo, hi|
        decided = lo && yield(lo, hi)
        return decided if decided
      end
      raise Error, "#{label}: not decided at the largest precision"
    end

    # Each pair of precisions as an interval around the fine approximation
    # that holds the value, or [nil, nil] when the coarse one falls outside.
    def intervals(compute)
      PRECISIONS.lazy.map do |low, high|
        fine = compute.(high).to_r
        margin = fine.abs * Rational(1, 10**(low - GUARD_DIGITS))
        (compute.(low).to_r - fine).abs <= margin ? [fine - margin, fine + margin] : [nil, nil]
      end
    end

    # A table angle's line: its correctly rounded float, bit for bit, or nil
    # when the interval's ends round apart.
    def constant(format, lo, hi)
      bits = format.round(lo)
      bits == format.round(hi) && lo.positive? == hi.positive? ? [bits, bits, bits] : nil
    end

    # The correctly rounded float and the floats less than BOUND units in
    # the last place from the value, of its sign, or nil when the interval
    # holding it crosses zero, a binade edge or a change of any of them.
    # Within one binade the unit is fixed, so rounding and both limits
    # move monotonically with the value: equal at the ends, equal between.
    def bounded(format, bound, lo, hi)
      return nil if lo.zero? || hi.zero? || lo.positive? != hi.positive?

      return nil unless format.binade(lo.abs) == format.binade(hi.abs)

      sign = lo.negative? ? format.sign_bit : 0
      lines = [lo, hi].map do |v|
        [format.round(v)] + format.permitted(v.abs, bound).map { sign | _1 }
      end
      lines[0] == lines[1] ? lines[0] : nil
    end
  end

  # The inputs of each function, as bit patterns of the format.
  module Inputs
    module_function

    SEED = 20_261_218

    def specials(format)
      [Rational(0), NEG_ZERO, POS_INF, NEG_INF, NAN].map { format.encode(_1) } + payload_nans(format)
    end

    # A signaling NaN and a negative quiet NaN, each with a payload, which a
    # function must not pass on.
    def payload_nans(format) = [format.infinity_bits | 1, format.sign_bit | format.encode(NAN) | 5]

    # Pairs just past the thresholds of the shortcut a common C library
    # takes for a huge exponent, where it assumes the power over- or
    # underflows.  The real thresholds compare the upper 32 bits of base
    # and exponent, the f32 ones the whole pattern.  In real every pair
    # does over- or underflow; in f32 the base below one does not (3f7ffff5
    # to 4d000001 is 0041ed1a), the base above one does.
    HUGE_EXPONENT_PAIRS = {
      "real" => [[0x3feffffeffffffff, 0x41e0000100000000], [0x3feffffeffffffff, 0xc1e0000100000000],
                 [0x3ff0000100000000, 0x41e0000100000000], [0x3ff0000100000000, 0xc1e0000100000000],
                 [0x3fefffffffffffff, 0x43f0000100000000], [0x3fefffffffffffff, 0xc3f0000100000000],
                 [0x3ff0000000000001, 0x43f0000100000000], [0x3ff0000000000001, 0xc3f0000100000000]],
      "f32" => [[0x3f7ffff5, 0x4d000001], [0x3f7ffff5, 0xcd000001], [0x3f800008, 0x4d000001],
                [0x3f800008, 0xcd000001]]
    }.freeze

    # Real pairs whose base lies within 2^-20 of one, on either side, with
    # an exponent above 2^31 and a finite power: they reach the series of
    # log2 near one, whose head times the base's distance from one must be
    # exact, since the exponent multiplies that product's error.
    NEAR_ONE_PAIRS = {
      "real" => [[0x3ff000002c73d56d, 0x41ea681ded904360], [0x3ff000002c73d56d, 0xc1ea681ded904360],
                 [0x3fefffffa71854a5, 0x41ea681ded904360], [0x3fefffffa71854a5, 0xc1ea681ded904360]],
      "f32" => []
    }.freeze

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
      one = format.round(Rational(1))
      two = format.round(Rational(2))
      payload_pairs = payload_nans(format).flat_map { [[_1, one], [one, _1], [two, _1], [_1, 0]] }
      pairs + payload_pairs + HUGE_EXPONENT_PAIRS.fetch(format.name) +
        NEAR_ONE_PAIRS.fetch(format.name) + Array.new(40) do
        x = format.round(Rational(2.0**(-20 + rng.rand * 40)))
        y = format.round(Rational(-50 + rng.rand * 100))
        [x, y]
      end
    end

    def atan2(format, rng)
      edge = [Rational(0), NEG_ZERO, POS_INF, NEG_INF, Rational(1), Rational(-1), NAN].map { format.encode(_1) } +
             payload_nans(format)
      tiny = format.round(Rational(2.0**-(format.fraction_bits + 20)))
      huge = format.round(Rational(2.0**(largest_magnitude(format) - 20)))
      grid = edge.product(edge)
      one = format.round(Rational(1))
      # The arctangent of 2**-27 in real, 2**-13 in f32, lies a sixth or a
      # twelfth of its unit below that power of two, where the unit of the
      # exact value is half that of the float it rounds to.
      edge_ratio = format.round(Rational(1, 2**(format.fraction_bits == 52 ? 27 : 13)))
      extremes = [[tiny, huge], [huge, tiny], [1, one], [tiny, format.round(Rational(-1))], [edge_ratio, one]]
      grid + extremes + Array.new(40) { [log_uniform(format, rng, 1, -30, 30)[0], log_uniform(format, rng, 1, -30, 30)[0]] }
    end
  end

  MATH_HEADER = [
    "# Reference values of sin, cos, atan2, exp, ln and pow for real and f32,",
    "# generated in exact and high-precision arithmetic; regenerate, never edit.",
    "# FUNCTION TYPE ARG... RESULT LOW HIGH: bit patterns in hexadecimal; RESULT",
    "# is the exact value rounded to nearest, ties to even; a result is accepted",
    "# when it has the sign bit of LOW and HIGH and its magnitude bits lie between",
    "# theirs.  LOW = HIGH = RESULT where the result is exact, else LOW and HIGH",
    "# bound the floats of the exact value's sign less than K units in the last",
    "# place of the exact value's binade from it (K = 2 for atan2, 1 otherwise)."
  ].freeze

  SHORTEST_HEADER = [
    "# The shortest decimal form of real and f32 values, generated in exact",
    "# arithmetic; regenerate, never edit.  TYPE BITS DIGITS EXPONENT: the fewest",
    "# significant digits that read back into the format as the float under",
    "# rounding to nearest, binary ties to even, nearest the float among those, a",
    "# decimal tie to the even last digit; the value is 0.DIGITS times ten to the",
    "# EXPONENT."
  ].freeze

  # Each function's bound, in units in the last place of the exact value.
  BOUNDS = { sin: 1, cos: 1, exp: 1, ln: 1, pow: 1, atan2: 2 }.freeze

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
    patterns = Rounding.line(format, BOUNDS.fetch(name), outcome, label)
    "#{label} #{patterns.map { format.hex(_1) }.join(' ')}"
  end

  # The fewest digits that read back to the float, nearest it among those.
  def shortest(format, bits)
    x = format.magnitude_value(bits)
    low = (format.magnitude_value(bits - 1) + x) / 2
    high = (x + format.magnitude_value(bits + 1)) / 2
    inside = bits.even? ? ->(c) { low <= c && c <= high } : ->(c) { low < c && c < high }
    e10 = (x.numerator.bit_length - x.denominator.bit_length) * 3 / 10
    e10 += 1 while x >= Rational(10)**e10
    e10 -= 1 while x < Rational(10)**(e10 - 1)
    # The numbers of n digits inside that lie next to the float.  Where n
    # digits have one, n + 1 have the same with a zero after it.
    candidates = lambda do |n|
      unit = Rational(10)**(e10 - n)
      down = (x / unit).floor
      [down, down + 1].select { inside.(_1 * unit) }
    end
    n = (1..20).bsearch { !candidates.(_1).empty? }
    unit = Rational(10)**(e10 - n)
    k = candidates.(n).min_by { [(_1 * unit - x).abs, _1.odd? ? 1 : 0] }
    text = k.to_s
    [text.sub(/0+\z/, ""), e10 - n + text.length]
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

  # Every power of two and of ten of the format, the floats beside each, and
  # random floats.
  def wide_inputs(format, rng)
    top = format.max_finite_bits
    twos = Array.new(format.fraction_bits) { 1 << _1 } + (1...format.field_max).map { _1 << format.fraction_bits }
    tens = (-330..310).map { format.round(Rational(10)**_1) }
    random = Array.new(2000) { 1 + rng.rand(top) }
    ((twos + tens).flat_map { [_1 - 1, _1, _1 + 1] } + random).select { _1.between?(1, top) }.uniq
  end

  def shortest_lines(inputs)
    rng = Random.new(Inputs::SEED)
    [REAL, F32].flat_map do |format|
      public_send(inputs, format, rng).map do |bits|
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
            in ["shortest"] then SHORTEST_HEADER + shortest_lines(:shortest_inputs)
            in ["wide"] then SHORTEST_HEADER + shortest_lines(:wide_inputs)
            else raise Error, "usage: ruby generate.rb math|shortest|wide"
            end
    puts lines
  rescue Error => e
    warn "generate.rb: #{e.message}"
    exit 1
  end
end

FloatReference.main(ARGV) if $PROGRAM_NAME == __FILE__
