(* Vector: SML's immutable vectors: the two constructors, `sub` and
   `length`, which the evaluator computes itself and build-time
   evaluation runs, and SML's top-level `vector`.  An index outside the
   vector and a negative length fault with `Bounds`, where SML raises
   `Subscript` and `Size`.

   The compiled program runs `fromList` as Basis code, its body below,
   which no name this file leaves visible reaches: every use of
   `Vector.fromList`, under any name, is a call of the body, and the
   evaluator computes the vector itself and never runs the body. *)

local
  (* Writes the elements of the list into `a` from index `i` up, each
     once. *)
  fun fillFrom (_, _, []) = ()
    | fillFrom (a, i, x :: rest) =
        (Primitive.arrayUpdate (a, i, x); fillFrom (a, i + 1, rest))

  (* The body of `Vector.fromList`: one walk of the list for its length,
     an array of that length whose elements are zero or null, a second
     walk that writes each element once, from index 0, and the freeze,
     which copies nothing.  The array is reachable from nothing but this
     frame until it is full and frozen, so no element is read before it
     is written. *)
  fun vectorFromList xs =
    let
      val a = Primitive.arrayZeroed (List.length xs)
    in
      fillFrom (a, 0, xs);
      Primitive.freeze a
    end
in
  structure Vector = struct
    (* `fromList l`: the elements of `l`, in order. *)
    val fromList = Primitive.vectorFromList

    (* `tabulate (n, f)`: `f 0`, ..., `f (n - 1)`, applied in that
       order. *)
    val tabulate = Primitive.vectorTabulate

    (* `sub (v, i)`: the element at index `i`. *)
    val sub = Primitive.vectorSub

    val length = Primitive.vectorLength
  end
end

val vector = Vector.fromList
