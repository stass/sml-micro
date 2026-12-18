(* Array: SML's mutable arrays (design 4), as far as the primitives
   reach: making one of a length, reading and updating an element, and
   its length.  An index outside the array and a negative length fault
   with `Bounds`, where SML raises `Subscript` and `Size` (design 4,
   "Where SML raises").  Build-time evaluation refuses every operation on
   an array (design 4, "What a top-level value may not do"). *)

structure Array = struct
  (* `array (n, x)`: a new array of `n` elements, each `x`. *)
  val array = Primitive.array

  (* `sub (a, i)`: the element at index `i`. *)
  val sub = Primitive.arraySub

  (* `update (a, i, x)`: stores `x` at index `i`, and returns `()`. *)
  val update = Primitive.arrayUpdate

  val length = Primitive.arrayLength
end
