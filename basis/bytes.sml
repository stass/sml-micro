(* Bytes: byte strings.  `buildIn (r, <<...>>)` builds whole bytes in the
   innermost region `r`, and `buildHeap <<...>>` builds an immutable heap
   value.  Each is a build function, the name of a build rather than a
   value: it stands only applied to its builder.

   The concatenations are primitives, which the evaluator computes itself.
   The compiled program runs each as Basis code, its body below, which no
   name this file leaves visible reaches: every use of a concatenation,
   under any name, is a use of its body.  A body opens one build, copies
   each part into it once and seals it.  While the build is open a body only
   walks its list and copies: the compiler refuses anything else there, a
   call included, so the loop of copies is each body's own and no function
   that both call. *)

local
  (* The bytes of the parts together, and `total`; `ObjectTooLarge` at the
     first part that takes the sum above what a byte string holds, so no sum
     leaves `int`. *)
  fun totalLength ([], total) = total
    | totalLength (part :: rest, total) =
        let
          val sum = total + Primitive.bytesLength part
        in
          if Primitive.bytesLimit () < sum then Primitive.objectTooLargeFault ()
          else totalLength (rest, sum)
        end

  (* The body of `Bytes.concatHeap`. *)
  fun bytesConcatHeap parts =
    let
      val total = totalLength (parts, 0)
      fun copyEach [] = ()
        | copyEach (part :: rest) = (Primitive.bytesCopy part; copyEach rest)
    in
      Primitive.bytesReserve total;
      copyEach parts;
      Primitive.bytesSeal ()
    end

  (* The body of `Bytes.concatIn`: that of `Bytes.concatHeap` with its
     build, and so the value, placed in region `r`. *)
  fun bytesConcatIn (r, parts) =
    let
      val total = totalLength (parts, 0)
      fun copyEach [] = ()
        | copyEach (part :: rest) = (Primitive.bytesCopy part; copyEach rest)
    in
      Primitive.bytesReserveIn (r, total);
      copyEach parts;
      Primitive.bytesSealIn r
    end
in
  structure Bytes = struct
    open Primitive.Bytes

    (* `concatHeap parts`: one heap value of the parts' bytes, in list
       order.  The parts may lie in a region or a loan, since their bytes
       are copied.  `ObjectTooLarge` where they are more than a byte string
       holds. *)
    val concatHeap = Primitive.bytesConcatHeap

    (* `concatIn (r, parts)`: `concatHeap parts`, placed in region `r`. *)
    val concatIn = Primitive.bytesConcatIn
  end
end
