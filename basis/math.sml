(* Math: SML's MATH at `real`: `sin`, `cos`, `atan2`, `exp`, `ln` and
   `pow`, ported by redesign from FreeBSD's msun, whose notices follow.
   `Real.Math` is this structure, and `F32.Math` the same six at `f32`
   (real.sml), as in SML, where `Real` contains `Math`: so this file
   comes before real.sml and is built on the primitives, through the
   few members of `Real` it needs, each defined first below as `Real`
   defines it.
   Each function gives the special values of SML's MATH, which are C's
   but where they differ: `pow` of 1.0 or ~1.0 to an infinite power, or
   of 1.0 to a NaN, is a NaN.  A NaN result is the canonical quiet NaN,
   which every arithmetic step on a NaN gives: no path returns a NaN
   argument as it came.  Every other result lies within one unit in the
   last place of the exact value (two for `atan2`).

   Shape.  Every constant and table stands in the first block below,
   apart from the code, each written as its bit pattern.  Every function
   after it is allocation-free code over scalars that gives a result for
   every bit pattern, but `reduceLarge`: the reduction of an angle of
   2^20 * pi/2 or more, which `sin` and `cos` call before the same
   quadrant functions the short reduction feeds.

   Left out: the rest of MATH (`sqrt`, `tan`, `asin`, `acos`, `atan`,
   `sinh`, `cosh`, `tanh`, `log10`, `pi`, `e`).

   ====================================================
   Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.

   Developed at SunPro, a Sun Microsystems, Inc. business.
   Permission to use, copy, modify, and distribute this
   software is freely granted, provided that this notice
   is preserved.
   ====================================================

   ====================================================
   Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.

   Developed at SunSoft, a Sun Microsystems, Inc. business.
   Permission to use, copy, modify, and distribute this
   software is freely granted, provided that this notice
   is preserved.
   ====================================================

   ====================================================
   Copyright (C) 2004 by Sun Microsystems, Inc. All rights reserved.

   Permission to use, copy, modify, and distribute this
   software is freely granted, provided that this notice
   is preserved.
   ==================================================== *)

local
  (* The members of `Real` the code uses, defined as `Real` defines
     them. *)
  val fromBits = Primitive.f64FromBits
  val toBits = Primitive.f64ToBits
  val posInf = fromBits 0wx7FF0000000000000
  val negInf = fromBits 0wxFFF0000000000000
  val nan = 0.0 / 0.0
  val == = Primitive.equalF64
  fun isNan x = not (== (x, x))
  fun signBit x = toBits x >= (0wx8000000000000000 : u64)
  val floor = Primitive.f64ToI32Floor
  val trunc = Primitive.f64ToI32Trunc
  val real = Primitive.i32ToF64

  (* The constants and tables. *)

  (* Polynomial coefficients of sin and cos on [-pi/4, pi/4]. *)
  val sinS1 = fromBits 0wxBFC5555555555549
  val sinS2 = fromBits 0wx3F8111111110F8A6
  val sinS3 = fromBits 0wxBF2A01A019C161D5
  val sinS4 = fromBits 0wx3EC71DE357B1FE7D
  val sinS5 = fromBits 0wxBE5AE5E68A2B9CEB
  val sinS6 = fromBits 0wx3DE5D93A5ACFD57C
  val cosC1 = fromBits 0wx3FA555555555554C
  val cosC2 = fromBits 0wxBF56C16C16C15177
  val cosC3 = fromBits 0wx3EFA01A019CB1590
  val cosC4 = fromBits 0wxBE927E4F809C52AD
  val cosC5 = fromBits 0wx3E21EE9EBDB4B1C4
  val cosC6 = fromBits 0wxBDA8FAE9BE8838D4

  (* The short reduction: 2/pi, and pi/2 in three parts of 33 bits,
     each with the tail beyond it; 1.5 * 2^52, which rounds a real
     below 2^51 to an integer. *)
  val invPio2 = fromBits 0wx3FE45F306DC9C883
  val pio2Part1 = fromBits 0wx3FF921FB54400000
  val pio2Tail1 = fromBits 0wx3DD0B4611A626331
  val pio2Part2 = fromBits 0wx3DD0B4611A600000
  val pio2Tail2 = fromBits 0wx3BA3198A2E037073
  val pio2Part3 = fromBits 0wx3BA3198A2E000000
  val pio2Tail3 = fromBits 0wx397B839A252049C1
  val roundingShift = fromBits 0wx4338000000000000

  (* The large reduction: the bits of 2/pi in digits of 24 bits, most
     significant first, enough for every finite real; pi/2 in parts of
     24 bits, each 2^-24 or so below the one before. *)
  val twoOverPiDigits = Vector.fromList
    [0xA2F983, 0x6E4E44, 0x1529FC, 0x2757D1, 0xF534DD, 0xC0DB62,
     0x95993C, 0x439041, 0xFE5163, 0xABDEBB, 0xC561B7, 0x246E3A,
     0x424DD2, 0xE00649, 0x2EEA09, 0xD1921C, 0xFE1DEB, 0x1CB129,
     0xA73EE8, 0x8235F5, 0x2EBB44, 0x84E99C, 0x7026B4, 0x5F7E41,
     0x3991D6, 0x398353, 0x39F49C, 0x845F8B, 0xBDF928, 0x3B1FF8,
     0x97FFDE, 0x05980F, 0xEF2F11, 0x8B5A0A, 0x6D1F6D, 0x367ECF,
     0x27CB09, 0xB74F46, 0x3F669E, 0x5FEA2D, 0x7527BA, 0xC7EBE5,
     0xF17B3D, 0x0739F7, 0x8A5292, 0xEA6BFB, 0x5FB11F, 0x8D5D08,
     0x560330, 0x46FC7B, 0x6BABF0, 0xCFBC20, 0x9AF436, 0x1DA9E3,
     0x91615E, 0xE61B08, 0x659985, 0x5F14A0, 0x68408D, 0xFFD880,
     0x4D7327, 0x310606, 0x1556CA, 0x73A8C9, 0x60E27B, 0xC08C6B]
  val pio2Parts = Vector.fromList
    [fromBits 0wx3FF921FB40000000, fromBits 0wx3E74442D00000000,
     fromBits 0wx3CF8469880000000, fromBits 0wx3B78CC5160000000,
     fromBits 0wx39F01B8380000000, fromBits 0wx387A252040000000,
     fromBits 0wx36E3822280000000, fromBits 0wx3569F31D00000000]
  val twoToMinus24 = fromBits 0wx3E70000000000000

  (* atan: atan of 0.5, 1, 1.5 and infinity, each as a head and a tail;
     the coefficients of its polynomial on [-7/16, 7/16]. *)
  val atanHead0 = fromBits 0wx3FDDAC670561BB4F
  val atanHead1 = fromBits 0wx3FE921FB54442D18
  val atanHead2 = fromBits 0wx3FEF730BD281F69B
  val atanHead3 = fromBits 0wx3FF921FB54442D18
  val atanTail0 = fromBits 0wx3C7A2B7F222F65E2
  val atanTail1 = fromBits 0wx3C81A62633145C07
  val atanTail2 = fromBits 0wx3C7007887AF0CBBD
  val atanTail3 = fromBits 0wx3C91A62633145C07
  val atanT0 = fromBits 0wx3FD555555555550D
  val atanT1 = fromBits 0wxBFC999999998EBC4
  val atanT2 = fromBits 0wx3FC24924920083FF
  val atanT3 = fromBits 0wxBFBC71C6FE231671
  val atanT4 = fromBits 0wx3FB745CDC54C206E
  val atanT5 = fromBits 0wxBFB3B0F2AF749A6D
  val atanT6 = fromBits 0wx3FB10D66A0D03D51
  val atanT7 = fromBits 0wxBFADDE2D52DEFD9A
  val atanT8 = fromBits 0wx3FA97B4B24760DEB
  val atanT9 = fromBits 0wxBFA2B4442C6A6C2F
  val atanT10 = fromBits 0wx3F90AD3AE322DA11

  (* atan2: pi/4, pi/2, pi, and the tail of pi. *)
  val piOver4 = fromBits 0wx3FE921FB54442D18
  val piOver2 = fromBits 0wx3FF921FB54442D18
  val pi = fromBits 0wx400921FB54442D18
  val piTail = fromBits 0wx3CA1A62633145C07

  (* exp: the thresholds past which it overflows and underflows; ln 2
     as a head of 32 bits and a tail; 1/ln 2; the coefficients of its
     rational approximation, which pow shares; 2^-1000. *)
  val expOverflow = fromBits 0wx40862E42FEFA39EF
  val expUnderflow = fromBits 0wxC0874910D52D3051
  val ln2Head = fromBits 0wx3FE62E42FEE00000
  val ln2Tail = fromBits 0wx3DEA39EF35793C76
  val invLn2 = fromBits 0wx3FF71547652B82FE
  val expP1 = fromBits 0wx3FC555555555553E
  val expP2 = fromBits 0wxBF66C16C16BEBD93
  val expP3 = fromBits 0wx3F11566AAF25DE2C
  val expP4 = fromBits 0wxBEBBBD41C5D26BF1
  val expP5 = fromBits 0wx3E66376972BEA4D0
  val twoToMinus1000 = fromBits 0wx0170000000000000

  (* ln: 2^54, which lifts a subnormal; the coefficients of its
     polynomial in s = f/(2+f); 1/3, which pow shares. *)
  val twoTo54 = fromBits 0wx4350000000000000
  val lnLg1 = fromBits 0wx3FE5555555555593
  val lnLg2 = fromBits 0wx3FD999999997FA04
  val lnLg3 = fromBits 0wx3FD2492494229359
  val lnLg4 = fromBits 0wx3FCC71C51D8E78AF
  val lnLg5 = fromBits 0wx3FC7466496CB03DE
  val lnLg6 = fromBits 0wx3FC39A09D078C69F
  val lnLg7 = fromBits 0wx3FC2F112DF3E5244
  val third = fromBits 0wx3FD5555555555555

  (* pow: log2 of 1.5 as a head and a tail; 2^53, which lifts a
     subnormal; the coefficients of its log polynomial; ln 2 as a head
     of 21 bits and a tail; 2/(3 ln 2) as a head of 24 bits and a tail;
     1/ln 2, also as a head of 20 bits and a tail; the margin of the
     overflow test. *)
  val log2Of1p5Head = fromBits 0wx3FE2B80340000000
  val log2Of1p5Tail = fromBits 0wx3E4CFDEB43CFD006
  val twoTo53 = fromBits 0wx4340000000000000
  val powL1 = fromBits 0wx3FE3333333333303
  val powL2 = fromBits 0wx3FDB6DB6DB6FABFF
  val powL3 = fromBits 0wx3FD55555518F264D
  val powL4 = fromBits 0wx3FD17460A91D4101
  val powL5 = fromBits 0wx3FCD864A93C9DB65
  val powL6 = fromBits 0wx3FCA7E284A454EEF
  val lg2 = fromBits 0wx3FE62E42FEFA39EF
  val lg2Head = fromBits 0wx3FE62E4300000000
  val lg2Tail = fromBits 0wxBE205C610CA86C39
  val cp = fromBits 0wx3FEEC709DC3A03FD
  val cpHead = fromBits 0wx3FEEC709E0000000
  val cpTail = fromBits 0wxBE3E2FE0145B01F5
  val invLn2Head = fromBits 0wx3FF7154600000000
  val invLn2Tail = fromBits 0wx3EB652B82FE1777D
  val overflowMargin = fromBits 0wx3C971547652B82FE

  (* The code. *)

  (* The upper 32 bits of the pattern of |x|, the word msun's thresholds
     are written in. *)
  fun highWord x =
    U64.toInt
      (U64.shiftRight (U64.andb (toBits x, 0wx7FFFFFFFFFFFFFFF), 0w32))

  (* x with the lower 32 bits of its pattern cleared. *)
  fun clearLowWord x =
    fromBits (U64.andb (toBits x, 0wxFFFFFFFF00000000))

  (* The real whose pattern has the upper word `high` and a zero lower
     word; `high` is from 0 to 0x7FFFFFFF. *)
  fun fromHighWord high =
    fromBits (U64.shiftLeft (U64.fromInt high, 0w32))

  (* x with its exponent field replaced by that of `high`'s upper word,
     its sign cleared and its fraction kept. *)
  fun withExponent (x, high) =
    fromBits
      (U64.orb (U64.andb (toBits x, 0wxFFFFFFFFFFFFF),
                U64.shiftLeft (U64.fromInt high, 0w32)))

  (* 2^n, for n from ~1022 to 1023. *)
  fun twoTo n = fromBits (U64.shiftLeft (U64.fromInt (n + 1023), 0w52))

  (* z * 2^n rounded once, for z from 0.5 to 2 and n from ~1075 to 1024:
     a result below the normal range is reached by an exact step to
     2^-969 times z, so the one multiplication that rounds is the
     last. *)
  fun scaleByTwo (z, n) =
    if n > 1023 then (z * 2.0) * twoTo (n - 1)
    else if n < ~1022 then (z * twoTo ~969) * twoTo (n + 969)
    else z * twoTo n

  (* sin of x + y on [-pi/4, pi/4], where y is the tail of x when
     `hasTail`, and x is exact otherwise. *)
  fun kernelSin (x, y, hasTail) =
    let
      val z = x * x
      val w = z * z
      val r = sinS2 + z * (sinS3 + z * sinS4) + z * w * (sinS5 + z * sinS6)
      val v = z * x
    in
      if hasTail then x - ((z * (0.5 * y - v * r) - y) - v * sinS1)
      else x + v * (sinS1 + z * r)
    end

  (* cos of x + y on [-pi/4, pi/4], y the tail of x. *)
  fun kernelCos (x, y) =
    let
      val z = x * x
      val w = z * z
      val r = z * (cosC1 + z * (cosC2 + z * cosC3))
              + w * w * (cosC4 + z * (cosC5 + z * cosC6))
      val hz = 0.5 * z
      val w = 1.0 - hz
    in
      w + (((1.0 - w) - hz) + (z * r - x * y))
    end

  (* sin and cos of an angle reduced to n * pi/2 + y0 + y1, |y0 + y1|
     at most about pi/4: the quadrant n mod 4 picks the kernel and the
     sign. *)
  fun sinOfReduced (n, y0, y1) =
    case n mod 4 of
      0 => kernelSin (y0, y1, true)
    | 1 => kernelCos (y0, y1)
    | 2 => ~ (kernelSin (y0, y1, true))
    | _ => ~ (kernelCos (y0, y1))

  fun cosOfReduced (n, y0, y1) =
    case n mod 4 of
      0 => kernelCos (y0, y1)
    | 1 => ~ (kernelSin (y0, y1, true))
    | 2 => ~ (kernelCos (y0, y1))
    | _ => kernelSin (y0, y1, true)

  (* x - n * pi/2 as y0 + y1, for |x| below 2^20 * pi/2, n the integer
     nearest x * 2/pi: one, two or three subtractions of pi/2's parts, as
     many as the cancellation in the first needs. *)
  fun reduceMedium x =
    let
      val nearest = (x * invPio2 + roundingShift) - roundingShift
      val n = trunc nearest
      val exponent = highWord x div 0x100000
      fun lost y = exponent - highWord y div 0x100000
      val r = x - nearest * pio2Part1
      val w = nearest * pio2Tail1
      val y0 = r - w
    in
      if lost y0 <= 16 then (n, y0, (r - y0) - w)
      else
        let
          val t = r
          val w = nearest * pio2Part2
          val r = t - w
          val w = nearest * pio2Tail2 - ((t - r) - w)
          val y0 = r - w
        in
          if lost y0 <= 49 then (n, y0, (r - y0) - w)
          else
            let
              val t = r
              val w = nearest * pio2Part3
              val r = t - w
              val w = nearest * pio2Tail3 - ((t - r) - w)
              val y0 = r - w
            in
              (n, y0, (r - y0) - w)
            end
        end
    end

  (* x - k * pi/2 as y0 + y1 in one subtraction, for k from 1 to 4 and x
     of the sign of k, not near a multiple of pi/2. *)
  fun reduceNear (x, k) =
    let
      val part = real k * pio2Part1
      val tail = real k * pio2Tail1
    in
      if signBit x then
        let val z = x + part val y0 = z + tail in (~k, y0, (z - y0) + tail) end
      else
        let val z = x - part val y0 = z - tail in (k, y0, (z - y0) - tail) end
    end

  (* The short reduction, for a finite x with pi/4 < |x| < 2^20 * pi/2:
     up to 9pi/4 one subtraction of k * pi/2 unless x lies near a
     multiple of pi/2, else the medium reduction. *)
  fun reduceShort x =
    let val ix = highWord x in
      if ix <= 0x400f6a7a then
        if ix mod 0x100000 = 0x921fb then reduceMedium x
        else if ix <= 0x4002d97c then reduceNear (x, 1)
        else reduceNear (x, 2)
      else if ix <= 0x401c463b then
        if ix <= 0x4015fdbc then
          if ix = 0x4012d97c then reduceMedium x else reduceNear (x, 3)
        else if ix = 0x401921fb then reduceMedium x
        else reduceNear (x, 4)
      else reduceMedium x
    end

  (* The reduction of a finite x with |x| at least 2^20 * pi/2, in
     integers first: |x| = m * 2^e with m below 2^53 is multiplied
     exactly by the digits of 2/pi that reach from 2^2 down to 2^-240
     of the product, in columns of base 2^24.  The integer part modulo 8
     gives the quadrant, and the fraction, taken to the nearest integer
     so that it lies in [-1/2, 1/2], times pi/2 by the parts of
     `pio2Parts`, gives y0 + y1.  The worst cancellation of a real
     loses about 61 bits of the fraction, far short of the 240 kept. *)
  fun reduceLarge x =
    let
      val bits = U64.andb (toBits x, 0wx7FFFFFFFFFFFFFFF)
      val m = U64.orb (U64.andb (bits, 0wxFFFFFFFFFFFFF), 0wx10000000000000)
      val e = U64.toInt (U64.shiftRight (bits, 0w52)) - 1075
      val q = e div 24
      val r = e mod 24
      val digitMask : u64 = 0wxFFFFFF
      (* Digit j, from 0 to 3, of m * 2^r in base 2^24. *)
      fun mDigit j =
        let val s = 24 * j - r in
          if s < 0 then U64.andb (U64.shiftLeft (m, U32.fromInt (~ s)), digitMask)
          else if s > 63 then 0w0
          else U64.andb (U64.shiftRight (m, U32.fromInt s), digitMask)
        end
      (* Digit k of 2/pi, whose first digit is k = 0, and zero outside
         the table. *)
      fun chunk k =
        if k < 0 orelse k >= Vector.length twoOverPiDigits then 0w0
        else U64.fromInt (Vector.sub (twoOverPiDigits, k))
      (* The products of weight 2^(24p): each below 2^48, four of them. *)
      fun column p =
        mDigit 0 * chunk (q - 1 - p) + mDigit 1 * chunk (q - p)
        + mDigit 2 * chunk (q + 1 - p) + mDigit 3 * chunk (q + 2 - p)
      (* The digits from position p up to 0 with the carry into p, each
         fraction digit consed so the most significant comes first. *)
      fun carryUp (p, carry, fraction) =
        let
          val v = column p + carry
          val digit = U64.andb (v, digitMask)
        in
          if p = 0 then (U64.toInt (U64.andb (digit, 0w7)), fraction)
          else carryUp (p + 1, U64.shiftRight (v, 0w24), U64.toInt digit :: fraction)
        end
      val (whole, fraction) = carryUp (~10, 0w0, [])
      val upper = case fraction of d :: _ => d >= 0x800000 | [] => false
      val n = if upper then whole + 1 else whole
      val digits =
        if upper then List.map (fn d => 0xFFFFFF - d) fraction else fraction
      fun scaled ([], _) = []
        | scaled (d :: rest, weight) =
            real d * weight :: scaled (rest, weight * twoToMinus24)
      val a = Vector.fromList (scaled (digits, twoToMinus24))
      val count = Vector.length a
      (* The products of weight about 2^(-24s), s from 1 to count. *)
      fun term s =
        let
          fun add (j, sum) =
            if j > 7 orelse j >= s then sum
            else add (j + 1, sum + Vector.sub (pio2Parts, j) * Vector.sub (a, s - 1 - j))
        in
          add (0, 0.0)
        end
      fun headFrom (s, sum) = if s < 1 then sum else headFrom (s - 1, sum + term s)
      val y0 = headFrom (count, 0.0)
      fun tailFrom (s, sum) = if s > count then sum else tailFrom (s + 1, sum + term s)
      val y1 = tailFrom (2, term 1 - y0)
      val (y0, y1) = if upper then (~ y0, ~ y1) else (y0, y1)
    in
      if signBit x then (~ n, ~ y0, ~ y1) else (n, y0, y1)
    end

  fun reduce x =
    if highWord x < 0x413921fb then reduceShort x else reduceLarge x

  fun sin x =
    let val ix = highWord x in
      if ix <= 0x3fe921fb then
        if ix < 0x3e500000 then x else kernelSin (x, 0.0, false)
      else if ix >= 0x7ff00000 then x - x
      else sinOfReduced (reduce x)
    end

  fun cos x =
    let val ix = highWord x in
      if ix <= 0x3fe921fb then
        if ix < 0x3e46a09e then 1.0 else kernelCos (x, 0.0)
      else if ix >= 0x7ff00000 then x - x
      else cosOfReduced (reduce x)
    end

  (* atan's series in t on [-7/16, 7/16], less its first term: t times
     this is t - atan t. *)
  fun atanSeries t =
    let
      val z = t * t
      val w = z * z
    in
      z * (atanT0 + w * (atanT2 + w * (atanT4 + w * (atanT6 + w * (atanT8 + w * atanT10)))))
      + w * (atanT1 + w * (atanT3 + w * (atanT5 + w * (atanT7 + w * atanT9))))
    end

  (* atan x: odd; below 7/16 the series, above it atan of 0.5, 1, 1.5 or
     infinity plus atan of the argument moved by that point's identity. *)
  fun atan x =
    let val ix = highWord x in
      if ix >= 0x44100000 then
        if isNan x then x + x
        else if signBit x then ~ atanHead3 - atanTail3
        else atanHead3 + atanTail3
      else if ix < 0x3fdc0000 then
        if ix < 0x3e400000 then x else x - x * atanSeries x
      else
        let
          val a = abs x
          fun moved (head, tail, t) = head - ((t * atanSeries t - tail) - t)
          val z =
            if ix < 0x3ff30000 then
              if ix < 0x3fe60000 then
                moved (atanHead0, atanTail0, (2.0 * a - 1.0) / (2.0 + a))
              else moved (atanHead1, atanTail1, (a - 1.0) / (a + 1.0))
            else if ix < 0x40038000 then
              moved (atanHead2, atanTail2, (a - 1.5) / (1.0 + 1.5 * a))
            else moved (atanHead3, atanTail3, ~1.0 / a)
        in
          if signBit x then ~ z else z
        end
    end

  (* atan2 (y, x): the table's angles first, then atan |y/x| moved into
     the quadrant of (x, y), whose index is 2 * sign of x + sign of y. *)
  fun atan2 (y, x) =
    if isNan x orelse isNan y then x + y
    else if == (x, 1.0) then atan y
    else
      let
        val ix = highWord x
        val iy = highWord y
        val quadrant =
          (if signBit x then 2 else 0) + (if signBit y then 1 else 0)
      in
        if == (y, 0.0) then
          case quadrant of 0 => y | 1 => y | 2 => pi | _ => ~ pi
        else if == (x, 0.0) then
          if signBit y then ~ piOver2 else piOver2
        else if ix = 0x7ff00000 then
          if iy = 0x7ff00000 then
            case quadrant of
              0 => piOver4
            | 1 => ~ piOver4
            | 2 => 3.0 * piOver4
            | _ => ~ (3.0 * piOver4)
          else
            case quadrant of 0 => 0.0 | 1 => ~ 0.0 | 2 => pi | _ => ~ pi
        else if iy = 0x7ff00000 then
          if signBit y then ~ piOver2 else piOver2
        else
          let
            val k = (iy - ix) div 0x100000
            val (z, quadrant) =
              if k > 60 then (piOver2 + 0.5 * piTail, quadrant mod 2)
              else if signBit x andalso k < ~60 then (0.0, quadrant)
              else (atan (abs (y / x)), quadrant)
          in
            case quadrant of
              0 => z
            | 1 => ~ z
            | 2 => pi - (z - piTail)
            | _ => (z - piTail) - pi
          end
      end

  (* exp of hi - lo + k ln 2, |hi - lo| at most ln 2 / 2: a rational
     approximation of exp (hi - lo), then the scaling by 2^k. *)
  fun expReduced (k, hi, lo) =
    let
      val x = hi - lo
      val t = x * x
      val c = x - t * (expP1 + t * (expP2 + t * (expP3 + t * (expP4 + t * expP5))))
    in
      if k = 0 then 1.0 - ((x * c) / (c - 2.0) - x)
      else
        let val y = 1.0 - ((lo - (x * c) / (2.0 - c)) - hi) in
          if k >= ~1021 then
            if k = 1024 then y * 2.0 * twoTo 1023 else y * twoTo k
          else y * twoTo (k + 1000) * twoToMinus1000
        end
    end

  fun exp x =
    let
      val ix = highWord x
      val negative = signBit x
    in
      if ix >= 0x7ff00000 then
        if isNan x then x + x else if negative then 0.0 else x
      else if x > expOverflow then posInf
      else if x < expUnderflow then 0.0
      else if ix > 0x3fd62e42 then
        if ix < 0x3FF0A2B2 then
          if negative then expReduced (~1, x + ln2Head, ~ ln2Tail)
          else expReduced (1, x - ln2Head, ln2Tail)
        else
          let
            val k = trunc (invLn2 * x + (if negative then ~0.5 else 0.5))
            val t = real k
          in
            expReduced (k, x - t * ln2Head, t * ln2Tail)
          end
      else if ix < 0x3e300000 then 1.0 + x
      else expReduced (0, x, 0.0)
    end

  (* ln of x * 2^k0, x a positive normal real: x = 2^k (1 + f) with
     1 + f in [sqrt 2 / 2, sqrt 2), then k ln 2 + ln (1 + f), ln (1 + f)
     from a series in s = f/(2+f), or a shorter one when f is tiny. *)
  fun lnNormal (x, k0) =
    let
      val hx = highWord x
      val fractionHigh = hx mod 0x100000
      val halved = fractionHigh + 0x95f64 >= 0x100000
      val k = k0 + hx div 0x100000 - 1023 + (if halved then 1 else 0)
      val f = withExponent (x, if halved then 0x3fe00000 else 0x3ff00000) - 1.0
      val dk = real k
    in
      if (2 + fractionHigh) mod 0x100000 < 3 then
        if == (f, 0.0) then
          if k = 0 then 0.0 else dk * ln2Head + dk * ln2Tail
        else
          let val r = f * f * (0.5 - third * f) in
            if k = 0 then f - r else dk * ln2Head - ((r - dk * ln2Tail) - f)
          end
      else
        let
          val s = f / (2.0 + f)
          val z = s * s
          val w = z * z
          val t1 = w * (lnLg2 + w * (lnLg4 + w * lnLg6))
          val t2 = z * (lnLg1 + w * (lnLg3 + w * (lnLg5 + w * lnLg7)))
          val r = t2 + t1
        in
          if fractionHigh >= 0x6147a andalso fractionHigh <= 0x6b851 then
            let val hfsq = 0.5 * f * f in
              if k = 0 then f - (hfsq - s * (hfsq + r))
              else dk * ln2Head - ((hfsq - (s * (hfsq + r) + dk * ln2Tail)) - f)
            end
          else if k = 0 then f - s * (f - r)
          else dk * ln2Head - ((s * (f - r) - dk * ln2Tail) - f)
        end
    end

  fun ln x =
    if == (x, 0.0) then negInf
    else if signBit x then nan
    else if highWord x >= 0x7ff00000 then x + x
    else if highWord x < 0x00100000 then lnNormal (x * twoTo54, ~54)
    else lnNormal (x, 0)

  (* Whether y, a nonzero real that is not a NaN, is an integer: 0 when
     it is not, 1 when it is odd, 2 when it is even.  An infinity and
     every real from 2^53 up are even. *)
  fun integerKind y =
    let
      val bits = U64.andb (toBits y, 0wx7FFFFFFFFFFFFFFF)
      val e = U64.toInt (U64.shiftRight (bits, 0w52)) - 1023
    in
      if e >= 53 then 2
      else if e < 0 then 0
      else
        let
          val shift = U32.fromInt (52 - e)
          val mantissa = U64.orb (U64.andb (bits, 0wxFFFFFFFFFFFFF), 0wx10000000000000)
          val below = U64.andb (mantissa, U64.shiftLeft (0w1, shift) - 0w1)
        in
          if below <> 0w0 then 0
          else if U64.andb (U64.shiftRight (mantissa, shift), 0w1) = 0w1 then 1
          else 2
        end
    end

  (* log2 ax as t1 + t2, t1 with a zero lower word, for |1 - ax| at most
     2^-20, by the series of ln (1 + t).  t = ax - 1 has at most 33
     significant bits, so invLn2Head * t is exact only with a head of
     at most 20: an error there is not carried in t2, and an exponent
     above 2^31 multiplies it. *)
  fun log2NearOne ax =
    let
      val t = ax - 1.0
      val w = (t * t) * (0.5 - t * (third - t * 0.25))
      val u = invLn2Head * t
      val v = t * invLn2Tail - w * invLn2
      val t1 = clearLowWord (u + v)
    in
      (t1, v - (t1 - u))
    end

  (* log2 ax as t1 + t2, t1 with a zero lower word, for a positive
     finite ax: ax = 2^n * a with a in [1, sqrt 3) or [sqrt 3 / 2, 1),
     then log2 a from the series in s = (a - b) / (a + b), b being 1 or
     1.5, carried as heads and tails. *)
  fun log2 ax =
    let
      val (ax, n0) = if highWord ax < 0x00100000 then (ax * twoTo53, ~53) else (ax, 0)
      val hx = highWord ax
      val j = hx mod 0x100000
      val n1 = n0 + hx div 0x100000 - 0x3ff
      val (k, n, exponentHigh) =
        if j <= 0x3988E then (0, n1, 0x3ff00000)
        else if j < 0xBB67A then (1, n1, 0x3ff00000)
        else (0, n1 + 1, 0x3fe00000)
      val high = j + exponentHigh
      val ax = withExponent (ax, exponentHigh)
      val b = if k = 0 then 1.0 else 1.5
      val dpHead = if k = 0 then 0.0 else log2Of1p5Head
      val dpTail = if k = 0 then 0.0 else log2Of1p5Tail
      val u = ax - b
      val v = 1.0 / (ax + b)
      val ss = u * v
      val sHead = clearLowWord ss
      val tHead = fromHighWord (high div 2 + 0x20000000 + 0x00080000 + k * 0x40000)
      val tTail = ax - (tHead - b)
      val sTail = v * ((u - sHead * tHead) - sHead * tTail)
      val s2 = ss * ss
      val r = s2 * s2 * (powL1 + s2 * (powL2 + s2 * (powL3 + s2 * (powL4 + s2 * (powL5 + s2 * powL6)))))
              + sTail * (sHead + ss)
      val s2 = sHead * sHead
      val tHead = clearLowWord (3.0 + s2 + r)
      val tTail = r - ((tHead - 3.0) - s2)
      val u = sHead * tHead
      val v = sTail * tHead + tTail * ss
      val pHead = clearLowWord (u + v)
      val pTail = v - (pHead - u)
      val zHead = cpHead * pHead
      val zTail = cpTail * pHead + pTail * cp + dpTail
      val t = real n
      val t1 = clearLowWord (((zHead + zTail) + dpHead) + t)
    in
      (t1, zTail - (((t1 - t) - dpHead) - zHead))
    end

  (* 2^(pHead + pTail), |pHead + pTail| below 1075, times the sign:
     2^n times 2^r for the integer n nearest the sum, r computed in heads
     and tails. *)
  fun exp2 (pHead, pTail, sign) =
    let
      val z = pHead + pTail
      val (n, pHead) =
        if highWord z > 0x3fe00000 then
          let
            val a = abs z
            val whole = floor a
            val m = if a - real whole >= 0.5 then whole + 1 else whole
            val n = if signBit z then ~ m else m
          in
            (n, pHead - real n)
          end
        else (0, pHead)
      val t = clearLowWord (pTail + pHead)
      val u = t * lg2Head
      val v = (pTail - (t - pHead)) * lg2 + t * lg2Tail
      val z = u + v
      val w = v - (z - u)
      val t = z * z
      val t1 = z - t * (expP1 + t * (expP2 + t * (expP3 + t * (expP4 + t * expP5))))
      val r = (z * t1) / (t1 - 2.0) - (w + z * w)
    in
      sign * scaleByTwo (1.0 - (r - z), n)
    end

  (* pow for finite x not 0 or +-1, y finite and not 0 or +-1 or 2, the
     result's sign `sign`: y * log2 |x| in heads and tails, its overflow
     and underflow, then 2 to that power. *)
  fun powGeneral (x, y, sign) =
    let
      val ix = highWord x
      val iy = highWord y
      val yNegative = signBit y
      val huge = sign * posInf
      val tiny = sign * 0.0
    in
      if iy > 0x43f00000 andalso ix <= 0x3fefffff then
        if yNegative then posInf else 0.0
      else if iy > 0x43f00000 andalso ix >= 0x3ff00000 then
        if yNegative then 0.0 else posInf
      else if iy > 0x41e00000 andalso ix < 0x3fefffff then
        if yNegative then huge else tiny
      else if iy > 0x41e00000 andalso ix > 0x3ff00000 then
        if yNegative then tiny else huge
      else
        let
          val (t1, t2) = if iy > 0x41e00000 then log2NearOne (abs x) else log2 (abs x)
          val y1 = clearLowWord y
          val pTail = (y - y1) * t1 + y * t2
          val pHead = y1 * t1
          val z = pTail + pHead
        in
          if z > 1024.0 then huge
          else if == (z, 1024.0) andalso pTail + overflowMargin > z - pHead then huge
          else if z < ~1075.0 then tiny
          else if == (z, ~1075.0) andalso pTail <= z - pHead then tiny
          else exp2 (pHead, pTail, sign)
        end
    end

  fun pow (x, y) =
    if == (y, 0.0) then 1.0
    else if isNan x orelse isNan y then x + y
    else
      let
        val ax = abs x
        val xNegative = signBit x
        val kind = if xNegative then integerKind y else 0
      in
        if highWord y = 0x7ff00000 then
          if == (ax, 1.0) then nan
          else if (highWord x >= 0x3ff00000) = signBit y then 0.0
          else posInf
        else if == (x, 1.0) then 1.0
        else if == (y, 1.0) then x
        else if == (y, ~1.0) then 1.0 / x
        else if == (y, 2.0) then x * x
        else if highWord x = 0x7ff00000 orelse == (ax, 0.0) orelse == (ax, 1.0) then
          let val z = if signBit y then 1.0 / ax else ax in
            if not xNegative then z
            else if == (ax, 1.0) andalso kind = 0 then nan
            else if kind = 1 then ~ z
            else z
          end
        else if xNegative andalso kind = 0 then nan
        else powGeneral (x, y, if kind = 1 then ~1.0 else 1.0)
    end
in
  structure Math = struct
    val sin = sin
    val cos = cos
    val atan2 = atan2
    val exp = exp
    val ln = ln
    val pow = pow
  end
end
