(* RSA encryption and decryption, ported from Octane's crypto.js, which adapts
   Tom Wu's library of big integers, with the random numbers of its base.js.

   Copyright (c) 2003-2005  Tom Wu
   All Rights Reserved.

   Permission is hereby granted, free of charge, to any person obtaining
   a copy of this software and associated documentation files (the
   "Software"), to deal in the Software without restriction, including
   without limitation the rights to use, copy, modify, merge, publish,
   distribute, sublicense, and/or sell copies of the Software, and to
   permit persons to whom the Software is furnished to do so, subject to
   the following conditions:

   The above copyright notice and this permission notice shall be
   included in all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED "AS-IS" AND WITHOUT WARRANTY OF ANY KIND,
   EXPRESS, IMPLIED OR OTHERWISE, INCLUDING WITHOUT LIMITATION, ANY
   WARRANTY OF MERCHANTABILITY OR FITNESS FOR A PARTICULAR PURPOSE.

   IN NO EVENT SHALL TOM WU BE LIABLE FOR ANY SPECIAL, INCIDENTAL,
   INDIRECT OR CONSEQUENTIAL DAMAGES OF ANY KIND, OR ANY DAMAGES WHATSOEVER
   RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER OR NOT ADVISED OF
   THE POSSIBILITY OF DAMAGE, AND ON ANY THEORY OF LIABILITY, ARISING OUT
   OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

   In addition, the following condition applies:

   All redistributions must retain an intact copy of this copyright notice
   and disclaimer.

   The notice of the random numbers, from base.js:

   Copyright 2013 the V8 project authors. All rights reserved.
   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are
   met:

       * Redistributions of source code must retain the above copyright
         notice, this list of conditions and the following disclaimer.
       * Redistributions in binary form must reproduce the above
         copyright notice, this list of conditions and the following
         disclaimer in the documentation and/or other materials provided
         with the distribution.
       * Neither the name of Google Inc. nor the names of its
         contributors may be used to endorse or promote products derived
         from this software without specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
   "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
   LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
   A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
   OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
   SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
   LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
   DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
   THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
   (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

   main () encrypts and decrypts a text [iterations] times and returns 44448, a
   checksum of the encrypted text, when every run gave it and the text back,
   or the first result that differs from it. *)

val iterations = 1

(* A number is digits of 28 bits, the lowest first, so that the sums of
   partial products below fit in a word. *)
val digitBits = 28
val digitMask : u32 = 0wxfffffff

val keyBits = 384

(* The digits that every number has room for: a product of two numbers of the
   key's size and what the reductions put on top. *)
val capacity = 2 * ((keyBits + digitBits - 1) div digitBits) + 4

(* A natural number: its digits, of which the first [used] count.  The
   operations write their result to a number given for it, as the original's
   do. *)
datatype big = Big of {digits : u32 array, used : int ref}

fun newBig () = Big {digits = Array.array (capacity, 0w0), used = ref 0}

fun left (x, n) = U32.shiftLeft (x, U32.fromInt n)
fun right (x, n) = U32.shiftRight (x, U32.fromInt n)

(* The word whose low n bits are set. *)
fun mask n = left (0w1, n) - 0w1

(* Applies f to the integers from first up to but not including last. *)
fun for (first, last, f) =
  if first < last then (f first; for (first + 1, last, f)) else ()

(* Drops the high digits that are 0. *)
fun clamp (Big {digits, used}) =
  let
    fun loop n =
      if n > 0 andalso Array.sub (digits, n - 1) = 0w0 then loop (n - 1)
      else used := n
  in loop (!used) end

fun copyTo (Big x, Big r) =
  (for (0, !(#used x), fn i =>
     Array.update (#digits r, i, Array.sub (#digits x, i)));
   #used r := !(#used x))

(* The number whose digits of k bits, the highest first, are source's. *)
fun fromDigits (k, source) =
  let
    val r as Big {digits, used} = newBig ()
    fun loop (i, shift) =
      if i < 0 then ()
      else
        let
          val x = Vector.sub (source, i)
          val top = !used - 1
        in
          if shift = 0 then
            (Array.update (digits, !used, x);
             used := !used + 1)
          else
            (Array.update (digits, top,
               U32.orb (Array.sub (digits, top),
                        U32.andb (left (x, shift), digitMask)));
             if shift + k > digitBits then
               (Array.update (digits, !used, right (x, digitBits - shift));
                used := !used + 1)
             else ());
          loop (i - 1, if shift + k >= digitBits then shift + k - digitBits
                       else shift + k)
        end
  in
    loop (Vector.length source - 1, 0);
    clamp r;
    r
  end

(* The digits of k bits of a number, the highest first and not zero. *)
fun toDigits (k, Big {digits, used}) =
  let
    fun digit i =
      let
        val bit = i * k
        val place = bit div digitBits
        val shift = bit mod digitBits
        val low = right (Array.sub (digits, place), shift)
        val high =
          if shift + k > digitBits andalso place + 1 < !used then
            left (Array.sub (digits, place + 1), digitBits - shift)
          else 0w0
      in U32.andb (U32.orb (low, high), mask k) end
    fun skip n = if n > 0 andalso digit (n - 1) = 0w0 then skip (n - 1) else n
    val count = skip ((!used * digitBits + k - 1) div k)
  in Vector.tabulate (count, fn i => digit (count - 1 - i)) end

(* The sign of x - y. *)
fun compare (Big x, Big y) =
  let
    fun loop i =
      if i < 0 then 0
      else
        let
          val a = Array.sub (#digits x, i)
          val b = Array.sub (#digits y, i)
        in if a = b then loop (i - 1) else if a > b then 1 else ~1 end
  in
    if !(#used x) <> !(#used y) then !(#used x) - !(#used y)
    else loop (!(#used x) - 1)
  end

(* The number of bits of a word that is not 0. *)
fun wordBits x =
  let
    fun halve (x, 0, count) = count
      | halve (x, half, count) =
          let val high = right (x, half) in
            if high <> 0w0 then halve (high, half div 2, count + half)
            else halve (x, half div 2, count)
          end
  in halve (x, 16, 1) end

fun bitLength (Big {digits, used}) =
  if !used = 0 then 0
  else digitBits * (!used - 1) + wordBits (Array.sub (digits, !used - 1))

(* r = x with n zero digits put below it, and without its n lowest. *)
fun shiftDigitsLeftTo (Big x, n, Big r) =
  let
    fun move i =
      if i < 0 then ()
      else
        (Array.update (#digits r, i + n, Array.sub (#digits x, i));
         move (i - 1))
  in
    move (!(#used x) - 1);
    for (0, n, fn i => Array.update (#digits r, i, 0w0));
    #used r := !(#used x) + n
  end

fun shiftDigitsRightTo (Big x, n, Big r) =
  (for (n, !(#used x), fn i =>
     Array.update (#digits r, i - n, Array.sub (#digits x, i)));
   #used r := Int.max (!(#used x) - n, 0))

(* r = x * 2^n and r = x / 2^n for n below the bits of a digit. *)
fun shiftLeftTo (Big x, n, r as Big {digits, used}) =
  let
    val rest = digitBits - n
    fun loop (i, carry) =
      if i < 0 then Array.update (digits, 0, carry)
      else
        let val d = Array.sub (#digits x, i) in
          Array.update (digits, i + 1, U32.orb (right (d, rest), carry));
          loop (i - 1, left (U32.andb (d, mask rest), n))
        end
  in
    loop (!(#used x) - 1, 0w0);
    used := !(#used x) + 1;
    clamp r
  end

fun shiftRightTo (Big x, n, r as Big {digits, used}) =
  let val rest = digitBits - n in
    for (0, !(#used x), fn i =>
      let val d = Array.sub (#digits x, i) in
        if i > 0 then
          Array.update (digits, i - 1,
            U32.orb (Array.sub (digits, i - 1),
                     left (U32.andb (d, mask n), rest)))
        else ();
        Array.update (digits, i, right (d, n))
      end);
    used := !(#used x);
    clamp r
  end

(* Writes the low bits of sum as digit i of r and gives the carry, a signed
   number. *)
fun putDigit (digits, i, sum : u32) =
  (Array.update (digits, i, U32.andb (sum, digitMask));
   U32.shiftRightArithmetic (sum, 0w28))

(* r = x - y, where x is not less than y. *)
fun subTo (Big x, Big y, r as Big {digits, used}) =
  let
    val (usedX, usedY) = (!(#used x), !(#used y))
    val common = Int.min (usedX, usedY)
    fun both (i, carry) =
      if i = common then carry
      else both (i + 1, putDigit (digits, i, carry + Array.sub (#digits x, i)
                                             - Array.sub (#digits y, i)))
    fun restOfX (i, carry) =
      if i = usedX then ()
      else restOfX (i + 1, putDigit (digits, i,
                                     carry + Array.sub (#digits x, i)))
    fun restOfY (i, carry) =
      if i = usedY then ()
      else restOfY (i + 1, putDigit (digits, i,
                                     carry - Array.sub (#digits y, i)))
    val carry = both (0, 0w0)
  in
    if usedY < usedX then restOfX (common, carry) else restOfY (common, carry);
    used := Int.max (usedX, usedY);
    clamp r
  end

(* r = x + y *)
fun addTo (Big x, Big y, r as Big {digits, used}) =
  let
    val longer = Int.max (!(#used x), !(#used y))
    fun digit ({digits, used}, i) =
      if i < !used then Array.sub (digits, i) else 0w0
    fun loop (i, carry) =
      if i = longer then carry
      else loop (i + 1, putDigit (digits, i, carry + digit (x, i)
                                             + digit (y, i)))
  in
    Array.update (digits, longer, loop (0, 0w0));
    used := longer + 1;
    clamp r
  end

(* Adds the n digits of x from i on, times factor, to the digits of w from j
   on, and gives the carry.  Each product of two digits is put together from
   products of their halves. *)
fun multiplyAdd (Big {digits = x, ...}, i, factor, Big {digits = w, ...}, j,
                 carry, n) =
  let
    val low = U32.andb (factor, 0wx3fff)
    val high = U32.shiftRight (factor, 0w14)
    val stop = i + n
    fun loop (i, j, carry) =
      if i = stop then carry
      else
        let
          val d = Array.sub (x, i)
          val l = U32.andb (d, 0wx3fff)
          val h = U32.shiftRight (d, 0w14)
          val m = high * l + h * low
          val sum = low * l + U32.shiftLeft (U32.andb (m, 0wx3fff), 0w14)
                    + Array.sub (w, j) + carry
        in
          Array.update (w, j, U32.andb (sum, digitMask));
          loop (i + 1, j + 1,
                U32.shiftRight (sum, 0w28) + U32.shiftRight (m, 0w14)
                + high * h)
        end
  in loop (i, j, carry) end

fun addToDigit (digits : u32 array, i, x) =
  Array.update (digits, i, Array.sub (digits, i) + x)

(* r = x * y, where r is another number than both. *)
fun multiplyTo (x as Big {used = usedX, ...}, Big y,
                r as Big {digits, used}) =
  let val n = !usedX in
    used := n + !(#used y);
    for (0, n, fn i => Array.update (digits, i, 0w0));
    for (0, !(#used y), fn i =>
      Array.update (digits, i + n,
        multiplyAdd (x, 0, Array.sub (#digits y, i), r, i, 0w0, n)));
    clamp r
  end

(* r = x * x, where r is another number than x: each product of two different
   digits is taken once and doubled. *)
fun squareTo (x as Big {digits = dx, used = usedX}, r as Big {digits, used}) =
  let val n = !usedX in
    used := 2 * n;
    for (0, 2 * n, fn i => Array.update (digits, i, 0w0));
    for (0, n - 1, fn i =>
      let
        val d = Array.sub (dx, i)
        val carry = multiplyAdd (x, i, d, r, 2 * i, 0w0, 1)
      in
        addToDigit (digits, i + n,
                    multiplyAdd (x, i + 1, 0w2 * d, r, 2 * i + 1, carry,
                                 n - i - 1));
        if Array.sub (digits, i + n) > digitMask then
          (Array.update (digits, i + n,
                         Array.sub (digits, i + n) - digitMask - 0w1);
           Array.update (digits, i + n + 1, 0w1))
        else ()
      end);
    if n > 0 then
      addToDigit (digits, 2 * n - 1,
                  multiplyAdd (x, n - 1, Array.sub (dx, n - 1), r, 2 * n - 2,
                               0w0, 1))
    else ();
    clamp r
  end

fun toReal x = Real.fromInt (U32.toInt x)

(* r = x mod m, where m is not 0; r may be x.  Long division, on numbers
   shifted so that the highest bit of m's highest digit is set: each digit of
   the quotient is estimated in floating point from the two highest digits
   of each number, and corrected. *)
fun remainderTo (x as Big {used = usedX, ...}, m as Big {digits = dm,
                 used = usedM}, r as Big {digits, used}) =
  if !usedX < !usedM then copyTo (x, r)
  else
    let
      val n = !usedM
      val y as Big {digits = dy, used = usedY} = newBig ()
      val t = newBig ()
      val shift = digitBits - wordBits (Array.sub (dm, n - 1))
      val () =
        if shift > 0 then
          (shiftLeftTo (m, shift, y); shiftLeftTo (x, shift, r))
        else (copyTo (m, y); copyTo (x, r))
      val y0 = Array.sub (dy, n - 1)
      val y1 = if n > 1 then U32.shiftRight (Array.sub (dy, n - 2), 0w4)
               else 0w0
      (* The two highest digits of y up to 52 bits, 2^52 / y and 2^24 / y. *)
      val top = toReal y0 * 16777216.0 + toReal y1
      val d1 = 4503599627370496.0 / top
      val d2 = 16777216.0 / top
      val count = !used
      (* One digit of the quotient, which stays in r above the remainder. *)
      fun divide j =
        let
          val i = n + j
          fun rDigit i = Array.sub (digits, i)
          val estimate =
            if rDigit i = y0 then digitMask
            else
              U32.fromInt (Real.floor (toReal (rDigit i) * d1
                                       + (toReal (rDigit (i - 1)) + 16.0) * d2))
          fun correct quotient =
            if rDigit i < quotient then
              (subTo (r, t, r); correct (quotient - 0w1))
            else ()
        in
          addToDigit (digits, i, multiplyAdd (y, 0, estimate, r, j, 0w0, n));
          if rDigit i < estimate then
            (shiftDigitsLeftTo (y, j, t); correct estimate)
          else ()
        end
      fun each j = if j < 0 then () else (divide j; each (j - 1))
    in
      shiftDigitsLeftTo (y, count - n, t);
      if compare (r, t) >= 0 then
        (Array.update (digits, count, 0w1);
         used := count + 1;
         subTo (r, t, r))
      else ();
      (* From here on y is 2^(28 n) - y, so that adding its multiples takes
         those of y off and leaves the quotient's digit above. *)
      let val one as Big {digits, used} = newBig () in
        Array.update (digits, 0, 0w1);
        used := 1;
        shiftDigitsLeftTo (one, n, t)
      end;
      subTo (t, y, y);
      for (!usedY, n, fn i => Array.update (dy, i, 0w0));
      usedY := n;
      each (count - n - 1);
      used := n;
      clamp r;
      if shift > 0 then shiftRightTo (r, shift, r) else ()
    end

fun remainder (x, m) =
  let val r = newBig () in remainderTo (x, m, r); r end

(* Montgomery's multiplication modulo an odd m: a number x stands for
   x / 2^(28 n) mod m, where n is the number of m's digits.  [low] and
   [high], of 15 and 13 bits, are -1 / m modulo 2^28. *)
datatype montgomery = Montgomery of {m : big, low : u32, high : u32}

fun newMontgomery (m as Big {digits, ...}) =
  let
    val x = Array.sub (digits, 0)
    (* y is 1 / x modulo 2^2, and each step doubles the number of bits. *)
    fun better y = y * (0w2 - x * y)
    val y = better (better (better (better (U32.andb (x, 0w3)))))
    val inverse = U32.andb (0w0 - y, digitMask)
  in
    Montgomery {m = m, low = U32.andb (inverse, 0wx7fff),
                high = U32.shiftRight (inverse, 0w15)}
  end

fun convert (Montgomery {m as Big {used, ...}, ...}, x) =
  let val r = newBig () in
    shiftDigitsLeftTo (x, !used, r);
    remainderTo (r, m, r);
    r
  end

fun reduce (Montgomery {m as Big {used = usedM, ...}, low, high},
            x as Big {digits, used}) =
  let
    val n = !usedM
    fun carryOn i =
      if Array.sub (digits, i) > digitMask then
        (Array.update (digits, i, Array.sub (digits, i) - digitMask - 0w1);
         addToDigit (digits, i + 1, 0w1);
         carryOn (i + 1))
      else ()
  in
    for (!used, 2 * n + 1, fn i => Array.update (digits, i, 0w0));
    used := Int.max (!used, 2 * n + 1);
    for (0, n, fn i =>
      let
        (* The digit times -1 / m, modulo 2^28. *)
        val d = Array.sub (digits, i)
        val l = U32.andb (d, 0wx7fff)
        val h = U32.andb (l * high + U32.shiftRight (d, 0w15) * low,
                          0wx1fff)
        val factor = U32.andb (l * low + U32.shiftLeft (h, 0w15), digitMask)
      in
        addToDigit (digits, i + n, multiplyAdd (m, 0, factor, x, i, 0w0, n));
        carryOn (i + n)
      end);
    clamp x;
    shiftDigitsRightTo (x, n, x);
    if compare (x, m) >= 0 then subTo (x, m, x) else ()
  end

fun revert (z, x) =
  let val r = newBig () in copyTo (x, r); reduce (z, r); r end

fun mulModTo (z, x, y, r) = (multiplyTo (x, y, r); reduce (z, r))
fun squareModTo (z, x, r) = (squareTo (x, r); reduce (z, r))

(* x^e mod m for a word e that is not 0, bit by bit. *)
fun powerWord (x, e, m) =
  let
    val z = newMontgomery m
    val g = convert (z, x)
    val r = newBig ()
    fun loop (i, r, other) =
      if i < 0 then r
      else
        (squareModTo (z, r, other);
         if U32.andb (e, left (0w1, i)) <> 0w0 then
           (mulModTo (z, other, g, r); loop (i - 1, r, other))
         else loop (i - 1, other, r))
  in
    copyTo (g, r);
    revert (z, loop (wordBits e - 2, r, newBig ()))
  end

(* x^e mod m for a large e, by windows of up to k bits that start and end
   with a 1. *)
fun power (x, e as Big {digits, used}, m) =
  let
    val z = newMontgomery m
    val bits = bitLength e
    val k = if bits < 18 then 1 else if bits < 48 then 3
            else if bits < 144 then 4 else if bits < 768 then 5 else 6
    (* The odd powers of x. *)
    val g = convert (z, x)
    val powers = Array.array (U32.toInt (left (0w1, k)), g)
    val square = newBig ()
    fun fill n =
      if n >= Array.length powers then ()
      else
        let val r = newBig () in
          mulModTo (z, square, Array.sub (powers, n - 2), r);
          Array.update (powers, n, r);
          fill (n + 2)
        end
    (* The k bits of e from bit i of digit j down. *)
    fun window (i, j) =
      let val d = Array.sub (digits, j) in
        if i >= k - 1 then U32.andb (right (d, i - k + 1), mask k)
        else
          U32.orb (left (U32.andb (d, mask (i + 1)), k - 1 - i),
                   if j > 0 then
                     right (Array.sub (digits, j - 1), digitBits + i - k + 1)
                   else 0w0)
      end
    fun trim (w, n) =
      if U32.andb (w, 0w1) = 0w0 then trim (right (w, 1), n - 1) else (w, n)
    (* Squares r n times by turns into other; the first of the answer holds
       the result. *)
    fun squares (0, r, other) = (r, other)
      | squares (n, r, other) =
          (squareModTo (z, r, other); squares (n - 1, other, r))
    fun next (i, j, r, other, started) =
      if j < 0 then r
      else
        let
          val (w, n) = trim (window (i, j), k)
          val factor = Array.sub (powers, U32.toInt w)
          val (i, j) = if i >= n then (i - n, j) else (i - n + digitBits, j - 1)
        in
          if started then
            let val (r, other) = squares (n, r, other) in
              mulModTo (z, r, factor, other);
              skipZeros (i, j, other, r)
            end
          else (copyTo (factor, r); skipZeros (i, j, r, other))
        end
    and skipZeros (i, j, r, other) =
      if j >= 0 andalso U32.andb (Array.sub (digits, j), left (0w1, i)) = 0w0
      then
        (squareModTo (z, r, other);
         if i = 0 then skipZeros (digitBits - 1, j - 1, other, r)
         else skipZeros (i - 1, j, other, r))
      else next (i, j, r, other, true)
  in
    if k > 1 then (squareModTo (z, g, square); fill 3) else ();
    revert (z, next (wordBits (Array.sub (digits, !used - 1)) - 1, !used - 1,
                     newBig (), newBig (), false))
  end

(* Arcfour, a generator of random bytes. *)
type arcfour = {state : u32 array, i : u32 ref, j : u32 ref}

fun lowByte x = U32.andb (x, 0wxff)

fun swap (state, i, j) =
  let
    val x = Array.sub (state, U32.toInt i)
    val y = Array.sub (state, U32.toInt j)
  in
    Array.update (state, U32.toInt i, y);
    Array.update (state, U32.toInt j, x);
    lowByte (x + y)
  end

fun newArcfour key : arcfour =
  let
    val state = Array.tabulate (256, U32.fromInt)
    fun loop (i, j) =
      if i = 256 then ()
      else
        let val j = lowByte (j + Array.sub (state, i) + Array.sub (key, i)) in
          ignore (swap (state, U32.fromInt i, j));
          loop (i + 1, j)
        end
  in
    loop (0, 0w0);
    {state = state, i = ref 0w0, j = ref 0w0}
  end

fun randomByte ({state, i, j} : arcfour) =
  (i := lowByte (!i + 0w1);
   j := lowByte (!j + Array.sub (state, U32.toInt (!i)));
   Array.sub (state, U32.toInt (swap (state, !i, !j))))

(* The suite's random numbers, of 28 bits: Robert Jenkins' 32 bit integer
   hash function of the number before. *)
fun random seed =
  let
    val x = !seed
    val x = x + 0wx7ed55d16 + left (x, 12)
    val x = U32.xorb (U32.xorb (x, 0wxc761c23c), right (x, 19))
    val x = x + 0wx165667b1 + left (x, 5)
    val x = U32.xorb (x + 0wxd3a2646c, left (x, 9))
    val x = x + 0wxfd7046c5 + left (x, 3)
    val x = U32.xorb (U32.xorb (x, 0wxb55a4f09), right (x, 16))
  in
    seed := x;
    U32.andb (x, 0wxfffffff)
  end

(* The generator, its key made of random bytes, into which the original mixes
   the time, a constant in the benchmark, twice. *)
fun newGenerator () =
  let
    val seed = ref (0w49734321 : u32)
    val pool = Array.array (256, 0w0 : u32)
    fun mixTime start =
      for (0, 4, fn i =>
        Array.update (pool, start + i,
          U32.xorb (Array.sub (pool, start + i),
                    lowByte (right (0w1940525231, 8 * i)))))
  in
    for (0, 128, fn i =>
      let val x = right (random seed, 12) in
        Array.update (pool, 2 * i, right (x, 8));
        Array.update (pool, 2 * i + 1, lowByte x)
      end);
    mixTime 0;
    mixTime 4;
    newArcfour pool
  end

(* An RSA key, as numbers. *)
datatype key =
    Key of {n : big, e : u32, p : big, q : big, dp : big, dq : big,
            coefficient : big}

(* A number written as words of 32 bits, the highest first. *)
fun fromWords words =
  fromDigits (4, Vector.tabulate (8 * Vector.length words, fn i =>
    U32.andb (right (Vector.sub (words, i div 8), 28 - 4 * (i mod 8)), 0wxf)))

(* The key: the modulus n, its factors p and q, the private exponents modulo
   p - 1 and q - 1, and 1 / q modulo p.  The public exponent is 65537. *)
val nWords = vector
  [0wxb8ce5762, 0wx9dace67f, 0wx39e5a255, 0wx00033eed, 0wx86d3aa13,
   0wx4d444911, 0wx8cfa5149, 0wxe94600e6, 0wx3f2291a4, 0wx1a10f557,
   0wxbf1d1778, 0wx61d1d607]
val pWords = vector
  [0wxf03b0bef, 0wxea02b4c8, 0wxf55f4371, 0wx5e1b4ef0, 0wxea8d9d6d,
   0wxd03648b3]
val qWords = vector
  [0wxc4efe980, 0wxfdc5dcfd, 0wxb7505654, 0wxae02b348, 0wx55022e8b,
   0wxabe55f5d]
val dpWords = vector
  [0wx17cfc27f, 0wx2552df58, 0wx8bf9c555, 0wx975e5d94, 0wxc3ab05cf,
   0wxbcb3a4c1]
val dqWords = vector
  [0wx712defe4, 0wx51f404ad, 0wx4b4cc050, 0wxaa30a318, 0wx4ec2923d,
   0wx72ecbf81]
val coefficientWords = vector
  [0wx2dd7a2da, 0wx937e2222, 0wx04a7a642, 0wx639a9204, 0wx66cede7f,
   0wxd207478d]

fun newKey () =
  Key {n = fromWords nWords, e = 0wx10001, p = fromWords pWords,
       q = fromWords qWords, dp = fromWords dpWords, dq = fromWords dqWords,
       coefficient = fromWords coefficientWords}

val text = vector
  [#"T", #"h", #"e", #" ", #"q", #"u", #"i", #"c", #"k", #" ", #"b", #"r",
   #"o", #"w", #"n", #" ", #"f", #"o", #"x", #" ", #"j", #"u", #"m", #"p",
   #"e", #"d", #" ", #"o", #"v", #"e", #"r", #" ", #"i", #"t", #"."]

(* The text as a number of the key's size in bytes, padded in front with
   random bytes that are not 0 (PKCS 1, type 2). *)
fun pad (text, n) =
  let
    val generator = newGenerator ()
    val length = Vector.length text
    val bytes = Array.array (n, 0w0 : u32)
    fun randomNonzero () =
      let val byte = randomByte generator
      in if byte = 0w0 then randomNonzero () else byte end
    fun fill i =
      if i < 2 then ()
      else (Array.update (bytes, i, randomNonzero ()); fill (i - 1))
  in
    for (0, length, fn i =>
      Array.update (bytes, n - length + i,
                    U32.fromInt (Char.ord (Vector.sub (text, i)))));
    fill (n - length - 2);
    Array.update (bytes, 1, 0w2);
    fromDigits (8, Array.vector bytes)
  end

(* Whether x is text with such a padding. *)
fun isPadded (x, text, n) =
  let
    val bytes = toDigits (8, x)
    val length = Vector.length bytes
    fun textStart i =
      if i >= length then i
      else if Vector.sub (bytes, i) = 0w0 then i + 1
      else textStart (i + 1)
    val start = textStart 1
    fun same i =
      i = length
      orelse Vector.sub (bytes, i)
             = U32.fromInt (Char.ord (Vector.sub (text, i - start)))
             andalso same (i + 1)
  in
    length = n - 1 andalso Vector.sub (bytes, 0) = 0w2
    andalso length - start = Vector.length text andalso same start
  end

fun keyBytes (Key {n, ...}) = (bitLength n + 7) div 8

(* The encrypted text in hexadecimal digits. *)
fun encrypt text =
  let val key as Key {n, e, ...} = newKey ()
  in toDigits (4, powerWord (pad (text, keyBytes key), e, n)) end

(* Decrypts by the two factors of the key and puts the results together (the
   Chinese remainder theorem).  The answer is whether that gives text. *)
fun decrypt (encrypted, text) =
  let
    val key as Key {p, q, dp, dq, coefficient, ...} = newKey ()
    val x = fromDigits (4, encrypted)
    val xp = power (remainder (x, p), dp, p)
    val xq = power (remainder (x, q), dq, q)
    fun result f = let val r = newBig () in f r; r end
    fun atLeast (a, b) =
      if compare (a, b) >= 0 then a
      else atLeast (result (fn r => addTo (a, p, r)), b)
    val difference = result (fn r => subTo (atLeast (xp, xq), xq, r))
    val h = remainder (result (fn r => multiplyTo (difference, coefficient, r)),
                       p)
    val product = result (fn r => multiplyTo (h, q, r))
  in isPadded (result (fn r => addTo (product, xq, r)), text, keyBytes key) end

(* A checksum of the encrypted text, or ~1 when it does not decrypt to the
   text. *)
fun benchmark () =
  let val encrypted = encrypt text in
    if decrypt (encrypted, text) then
      Vector.foldl (fn (d, sum) => (sum * 31 + U32.toInt d) mod 65521) 0
        encrypted
    else ~1
  end

val check = 44448

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
