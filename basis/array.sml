(* Array: SML's mutable arrays, SML's ARRAY signature without
   `maxLen`.  An index outside the array, a destination range of
   `copy` or `copyVec` outside it and a negative length fault with
   `Bounds`, where SML raises `Subscript` and `Size`.  Build-time
   evaluation refuses every operation on an array.

   Every function below reads and writes the array by `sub` and `update`
   from index 0 up, or from the last index down for a right fold, and
   calls its callback once per element, in that order; a search stops at
   the first element that answers.  A fold moves its index after the
   callback, so that it holds one index and not two. *)

local
  (* The body of `Array.tabulate`, which the compiled program runs and
     the evaluator never does: one array whose elements start zero or
     null, `f` applied once per index in increasing order and its result
     written there.  The array is reachable from nothing but this frame
     until every element is written, so no element is read before it is
     written; a negative length faults before `f` is applied. *)
  fun arrayTabulate (n, f) =
    let
      val a = Primitive.arrayZeroed n
      fun fill i =
        if i < n then (Primitive.arrayUpdate (a, i, f i); fill (i + 1))
        else ()
    in
      fill 0;
      a
    end

  (* The body of `Array.fromList`: one walk of the list for its length,
     an array that starts as `arrayTabulate`'s does, and a second walk
     that writes each element once, from index 0. *)
  fun arrayFromList xs =
    let
      val a = Primitive.arrayZeroed (List.length xs)
      fun fill (_, []) = ()
        | fill (i, x :: rest) =
            (Primitive.arrayUpdate (a, i, x); fill (i + 1, rest))
    in
      fill (0, xs);
      a
    end
in
structure Array = struct
  (* `array (n, x)`: a new array of `n` elements, each `x`. *)
  val array = Primitive.array

  (* `newIn (r, n, x)`: a new array of `n` elements, each `x`, in region
     `r`, which must be the innermost region open; faults with
     `RegionLimit` where the region's ceiling leaves no room for it. *)
  val newIn = Primitive.arrayNewIn

  (* `tryNewIn (r, n, x)`: `SOME` of what `newIn (r, n, x)` gives, or
     `NONE`, with nothing allocated, where `newIn` would fault with
     `RegionLimit`; a negative length still faults with `Bounds`, and a
     length above an array's limit with `ObjectTooLarge`. *)
  val tryNewIn = Primitive.arrayTryNewIn

  (* `sub (a, i)`: the element at index `i`. *)
  val sub = Primitive.arraySub

  (* `update (a, i, x)`: stores `x` at index `i`, and returns `()`. *)
  val update = Primitive.arrayUpdate

  val length = Primitive.arrayLength

  (* `tabulate (n, f)`: a new array of `f 0`, ..., `f (n - 1)`, applied
     in that order. *)
  val tabulate = Primitive.arrayTabulate

  (* `fromList l`: a new array of the elements of `l`, in order. *)
  val fromList = Primitive.arrayFromList

  (* `vector a`: a new vector of the elements `a` holds now. *)
  fun vector a = Vector.tabulate (length a, fn i => sub (a, i))

  (* `copy {src, dst, di}`: stores the elements of `src` into `dst` from
     index `di` up, and returns `()`; a range outside `dst` faults before
     anything is stored.  `src` and `dst` overlap only when they are one
     array and `di` is 0, where every element is stored over itself. *)
  fun copy {src, dst, di} =
    if di < 0 orelse length dst - length src < di then Primitive.boundsFault ()
    else
      let
        val n = length src
        fun loop (i, j) =
          if i < n then (update (dst, j, sub (src, i)); loop (i + 1, j + 1))
          else ()
      in
        loop (0, di)
      end

  (* `copyVec {src, dst, di}`: `copy` from a vector. *)
  fun copyVec {src, dst, di} =
    if di < 0 orelse length dst - Vector.length src < di then
      Primitive.boundsFault ()
    else
      let
        val n = Vector.length src
        fun loop (i, j) =
          if i < n then (update (dst, j, Vector.sub (src, i)); loop (i + 1, j + 1))
          else ()
      in
        loop (0, di)
      end

  fun appi f a =
    let
      fun loop i =
        if i < length a then (f (i, sub (a, i)) : unit; loop (i + 1)) else ()
    in
      loop 0
    end

  fun app f a = appi (fn (_, x) => f x) a

  (* `modifyi f a`: stores `f (i, x)` over each element `x` at index
     `i`, reading each element just before storing over it. *)
  fun modifyi f a =
    let
      fun loop i =
        if i < length a then
          (update (a, i, f (i, sub (a, i))); loop (i + 1))
        else ()
    in
      loop 0
    end

  fun modify f a = modifyi (fn (_, x) => f x) a

  fun foldli f acc a =
    let
      fun loop (i, acc) =
        if i < length a then
          let val acc = f (i, sub (a, i), acc) in loop (i + 1, acc) end
        else acc
    in
      loop (0, acc)
    end

  fun foldri f acc a =
    let
      fun loop (i, acc) =
        if 0 <= i then
          let val acc = f (i, sub (a, i), acc) in loop (i - 1, acc) end
        else acc
    in
      loop (length a - 1, acc)
    end

  fun foldl f acc a = foldli (fn (_, x, acc) => f (x, acc)) acc a

  fun foldr f acc a = foldri (fn (_, x, acc) => f (x, acc)) acc a

  fun findi p a =
    let
      fun loop i =
        if length a <= i then NONE
        else
          let val x = sub (a, i) in
            if p (i, x) then SOME (i, x) else loop (i + 1)
          end
    in
      loop 0
    end

  fun find p a =
    case findi (fn (_, x) => p x) a of
      NONE => NONE
    | SOME (_, x) => SOME x

  fun exists p a =
    case findi (fn (_, x) => p x) a of
      NONE => false
    | SOME _ => true

  fun all p a = not (exists (fn x => not (p x)) a)

  (* `collate compare (a, b)`: `Vector.collate`'s order, each pair of
     elements read when the walk reaches its index, so an update
     `compare` makes at a later index is seen.  The annotation gives
     SML's type: both arrays hold one element type. *)
  fun collate (compare : 'a * 'a -> order) (a, b) =
    let
      val n = length a
      val m = length b
      val common = if n < m then n else m
      fun loop i =
        if i < common then
          case compare (sub (a, i), sub (b, i)) of
            EQUAL => loop (i + 1)
          | unequal => unequal
        else Int.compare (n, m)
    in
      loop 0
    end
end
end
