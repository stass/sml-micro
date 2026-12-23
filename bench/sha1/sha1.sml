(* sha1: the SHA-1 message digest, ported from SunSpider's crypto-sha1.js.

   A JavaScript implementation of the Secure Hash Algorithm, SHA-1, as defined
   in FIPS PUB 180-1
   Version 2.1a Copyright Paul Johnston 2000 - 2002.
   Other contributors: Greg Holt, Andrew Kepert, Ydnar, Lostinet
   Distributed under the BSD License
   See http://pajhome.org.uk/crypt/md5 for details.

   Copyright (c) 1998 - 2009, Paul Johnston & Contributors
   All rights reserved.

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are met:

   Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer. Redistributions in binary
   form must reproduce the above copyright notice, this list of conditions and
   the following disclaimer in the documentation and/or other materials provided
   with the distribution.

   Neither the name of the author nor the names of its contributors may be used
   to endorse or promote products derived from this software without specific
   prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
   AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
   IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
   ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
   LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
   CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
   SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
   INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
   CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
   ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
   POSSIBILITY OF SUCH DAMAGE.

   main () runs the benchmark [iterations] times and returns 623170148, the
   check value, or the first result that differs from it. One iteration
   digests a text of 10,064 bytes and gives the first word of the digest, read
   as a signed number. *)

val iterations = 1

fun rotateLeft (x, n) =
  U32.orb (U32.shiftLeft (x, n), U32.shiftRight (x, 0w32 - n))

type digest = {a : word, b : word, c : word, d : word, e : word}

val start : digest =
  {a = 0wx67452301, b = 0wxefcdab89, c = 0wx98badcfe, d = 0wx10325476,
   e = 0wxc3d2e1f0}

(* Extends a block's 16 words, the first of the schedule, to its 80. *)
fun extend schedule =
  let
    fun loop t =
      if t = 80 then ()
      else
        let
          fun back n = Array.sub (schedule, t - n)
          val mixed =
            U32.xorb (U32.xorb (back 3, back 8), U32.xorb (back 14, back 16))
        in
          Array.update (schedule, t, rotateLeft (mixed, 0w1));
          loop (t + 1)
        end
  in loop 16 end

(* The digest after a block, from the block's schedule. *)
fun block (schedule, {a = a0, b = b0, c = c0, d = d0, e = e0} : digest)
    : digest =
  let
    fun step (t, a, b, c, d, e) =
      if t = 80 then
        {a = a0 + a, b = b0 + b, c = c0 + c, d = d0 + d, e = e0 + e}
      else
        let
          val mixed =
            case t div 20 of
              0 => U32.orb (U32.andb (b, c), U32.andb (U32.notb b, d))
                   + 0wx5a827999
            | 1 => U32.xorb (U32.xorb (b, c), d) + 0wx6ed9eba1
            | 2 => U32.orb (U32.orb (U32.andb (b, c), U32.andb (b, d)),
                     U32.andb (c, d))
                   + 0wx8f1bbcdc
            | _ => U32.xorb (U32.xorb (b, c), d) + 0wxca62c1d6
          val next =
            rotateLeft (a, 0w5) + mixed + e + Array.sub (schedule, t)
        in step (t + 1, next, a, rotateLeft (b, 0w30), c, d) end
  in step (0, a0, b0, c0, d0, e0) end

(* The digest of message: its bytes, then a bit 1, zeros up to 8 bytes before
   a block's end, and the message's length in bits. *)
fun sha1 message =
  let
    val length = Bytes.length message
    val blocks = (length + 8) div 64 + 1
    val schedule = Array.array (80, 0w0)
    fun byte i =
      if i < length then U32.fromInt (U8.toInt (Bytes.sub (message, i)))
      else if i = length then 0wx80
      else 0w0
    fun word i =
      U32.orb (
        U32.orb (U32.shiftLeft (byte i, 0w24),
          U32.shiftLeft (byte (i + 1), 0w16)),
        U32.orb (U32.shiftLeft (byte (i + 2), 0w8), byte (i + 3)))
    fun gather (first, t) =
      if t = 16 then ()
      else
        (Array.update (schedule, t, word (first + 4 * t));
         gather (first, t + 1))
    fun loop (n, digest) =
      if n = blocks then digest
      else
        (gather (64 * n, 0);
         (* The high word stays 0: messages are below 2^28 bytes. *)
         if n = blocks - 1 then
           Array.update (schedule, 15, U32.fromInt (8 * length))
         else ();
         extend schedule;
         loop (n + 1, block (schedule, digest)))
  in loop (0, start) end

(* The prologue of Shakespeare's Romeo and Juliet. *)
val prologue =
  "Two households, both alike in dignity,\n\
  \In fair Verona, where we lay our scene,\n\
  \From ancient grudge break to new mutiny,\n\
  \Where civil blood makes civil hands unclean.\n\
  \From forth the fatal loins of these two foes\n\
  \A pair of star-cross'd lovers take their life;\n\
  \Whole misadventured piteous overthrows\n\
  \Do with their death bury their parents' strife.\n\
  \The fearful passage of their death-mark'd love,\n\
  \And the continuance of their parents' rage,\n\
  \Which, but their children's end, nought could remove,\n\
  \Is now the two hours' traffic of our stage;\n\
  \The which if you with patient ears attend,\n\
  \What here shall miss, our toil shall strive to mend."

fun benchmark () =
  let
    fun twice (0, text) = text
      | twice (n, text) = twice (n - 1, Bytes.concatHeap [text, text])
  in Int.fromBits (#a (sha1 (twice (4, String.toBytes prologue)))) end

val check = 623170148

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
