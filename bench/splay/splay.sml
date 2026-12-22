(* Splay, ported from Octane's splay.js, with the random numbers of its
   base.js.

   Copyright 2009 the V8 project authors (splay.js).
   Copyright 2013 the V8 project authors (base.js). All rights reserved.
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

   main () runs the benchmark [iterations] times and returns 47373, the check
   value, or the first result that differs from it. One iteration builds a
   splay tree of 100 nodes, replaces 80 of them and takes a checksum of its
   keys. *)

val iterations = 1

val treeSize = 100
val treeModifications = 80
val payloadDepth = 5

(* The suite's random numbers: Robert Jenkins' 32 bit integer hash function
   of the number before, the low 28 bits read as a fraction. *)
fun random seed =
  let
    fun left (x, n) = U32.shiftLeft (x, n)
    fun right (x, n) = U32.shiftRight (x, n)
    val x = !seed
    val x = x + 0wx7ed55d16 + left (x, 0w12)
    val x = U32.xorb (U32.xorb (x, 0wxc761c23c), right (x, 0w19))
    val x = x + 0wx165667b1 + left (x, 0w5)
    val x = U32.xorb (x + 0wxd3a2646c, left (x, 0w9))
    val x = x + 0wxfd7046c5 + left (x, 0w3)
    val x = U32.xorb (U32.xorb (x, 0wxb55a4f09), right (x, 0w16))
  in
    seed := x;
    Real.fromInt (U32.toInt (U32.andb (x, 0wxfffffff))) / 268435456.0
  end

datatype payload =
    Leaf of {array : int array, text : char vector}
  | Branch of payload * payload

val textBefore = vector
  [#"S", #"t", #"r", #"i", #"n", #"g", #" ", #"f", #"o", #"r", #" ", #"k",
   #"e", #"y", #" "]
val textAfter = vector
  [#" ", #"i", #"n", #" ", #"l", #"e", #"a", #"f", #" ", #"n", #"o", #"d",
   #"e"]

(* A key from 0 to 1 as text, with nine decimals. *)
fun keyText key =
  let
    fun decimals (0, _) = []
      | decimals (n, x) =
          let
            val x = x * 10.0
            val digit = Real.trunc x
          in
            Char.chr (Char.ord #"0" + digit)
            :: decimals (n - 1, x - Real.fromInt digit)
          end
  in Vector.fromList (#"0" :: #"." :: decimals (9, key)) end

fun generatePayloadTree (0, tag) =
      Leaf {array = Array.tabulate (10, fn i => i),
            text = Vector.concat [textBefore, tag, textAfter]}
  | generatePayloadTree (depth, tag) =
      Branch (generatePayloadTree (depth - 1, tag),
              generatePayloadTree (depth - 1, tag))

datatype node =
    Empty
  | Node of {key : real, value : payload, left : node ref, right : node ref}

(* Moves the node with key, or the last one on the search path for it, to
   the root of the tree.  The nodes below key and those above it that the
   path leaves behind are linked into two trees; below and above are the
   links where the next of each goes. *)
fun splay (root, key) =
  let
    val smaller = ref Empty
    val larger = ref Empty
    fun assemble (current, left, right, below, above) =
      (below := !left;
       above := !right;
       left := !smaller;
       right := !larger;
       root := current)
    fun loop (Empty, _, _) = ()  (* only an empty tree *)
      | loop (current as Node {key = k, left, right, ...}, below, above) =
          if key < k then
            case !left of
              Empty => assemble (current, left, right, below, above)
            | child as Node {key = childKey, left = childLeft,
                             right = childRight, ...} =>
                if key < childKey then
                  (* rotate right *)
                  (left := !childRight;
                   childRight := current;
                   case !childLeft of
                     Empty =>
                       assemble (child, childLeft, childRight, below, above)
                   | next => (above := child; loop (next, below, childLeft)))
                else (above := current; loop (child, below, left))
          else if key > k then
            case !right of
              Empty => assemble (current, left, right, below, above)
            | child as Node {key = childKey, left = childLeft,
                             right = childRight, ...} =>
                if key > childKey then
                  (* rotate left *)
                  (right := !childLeft;
                   childLeft := current;
                   case !childRight of
                     Empty =>
                       assemble (child, childLeft, childRight, below, above)
                   | next => (below := child; loop (next, childRight, above)))
                else (below := current; loop (child, right, above))
          else assemble (current, left, right, below, above)
  in loop (!root, smaller, larger) end

fun insert (root, key, value) =
  (splay (root, key);
   case !root of
     Empty =>
       root := Node {key = key, value = value, left = ref Empty,
                     right = ref Empty}
   | old as Node {key = k, left, right, ...} =>
       if Real.== (k, key) then ()
       else if key > k then
         (root := Node {key = key, value = value, left = ref old,
                        right = ref (!right)};
          right := Empty)
       else
         (root := Node {key = key, value = value, left = ref (!left),
                        right = ref old};
          left := Empty))

(* Removes key, which the tree holds. *)
fun remove (root, key) =
  (splay (root, key);
   case !root of
     Empty => ()
   | Node {left, right, ...} =>
       case !left of
         Empty => root := !right
       | smaller =>
           (root := smaller;
            (* Leaves the new root without a right child. *)
            splay (root, key);
            case !root of
              Empty => ()
            | Node {right = newRight, ...} => newRight := !right))

fun contains (root, key) =
  (splay (root, key);
   case !root of
     Empty => false
   | Node {key = k, ...} => Real.== (k, key))

fun maxKey (Empty, best) = best
  | maxKey (Node {key, right, ...}, _) = maxKey (!right, SOME key)

fun greatestLessThan (root, key) =
  (splay (root, key);
   case !root of
     Empty => NONE
   | Node {key = k, left, ...} =>
       if k < key then SOME k else maxKey (!left, NONE))

(* Inserts a node with a new key; the answer is the key. *)
fun insertNewNode (root, seed) =
  let
    fun newKey () =
      let val key = random seed
      in if contains (root, key) then newKey () else key end
    val key = newKey ()
  in
    insert (root, key, generatePayloadTree (payloadDepth, keyText key));
    key
  end

fun foldKeys f acc node =
  case node of
    Empty => acc
  | Node {key, left, right, ...} =>
      foldKeys f (f (key, foldKeys f acc (!left))) (!right)

fun repeat (n, f) = if n = 0 then () else (f (); repeat (n - 1, f))

(* A checksum of the keys, or ~1 when the tree has not its size or its keys
   are not in order. *)
fun verify root =
  let
    val (count, sorted, _, sum) =
      foldKeys (fn (key, (count, sorted, last, sum)) =>
          (count + 1, sorted andalso last < key, key,
           (sum * 31 + Real.trunc (key * 65536.0)) mod 65521))
        (0, true, ~1.0, 0) (!root)
  in if sorted andalso count = treeSize then sum else ~1 end

(* Builds the tree, then replaces some of its nodes. *)
fun benchmark () =
  let
    val root = ref Empty
    val seed = ref (0w49734321 : word)
  in
    repeat (treeSize, fn () => ignore (insertNewNode (root, seed)));
    repeat (treeModifications, fn () =>
      let val key = insertNewNode (root, seed) in
        remove (root, Option.getOpt (greatestLessThan (root, key), key))
      end);
    verify root
  end

val check = 47373

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
