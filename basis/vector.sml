(* Vector: SML's immutable vectors, SML's VECTOR signature without
   `maxLen`, and SML's top-level `vector`.  An index outside the vector
   and a negative length fault with `Bounds`, where SML raises
   `Subscript` and `Size`.

   The constructors, `sub` and `length` are primitives, which the
   evaluator computes itself, so build-time evaluation runs them and
   every function below that is written over them.  The compiled program
   runs each constructor as Basis code, its body below, which no name
   this file leaves visible reaches: every use of a constructor, under
   any name, is a use of its body.  A body
   builds the vector through an array whose elements are zero or null,
   reachable from nothing but the body's frame until every element is
   written and the array is frozen, so no element is read before it is
   written, and the freeze copies nothing. *)

local
  (* Writes the elements of the list into `a` from index `i` up, each
     once. *)
  fun fillFrom (_, _, []) = ()
    | fillFrom (a, i, x :: rest) =
        (Primitive.arrayUpdate (a, i, x); fillFrom (a, i + 1, rest))

  (* The body of `Vector.fromList`: one walk of the list for its length,
     one array, a second walk that writes each element once, from index
     0, and the freeze. *)
  fun vectorFromList xs =
    let
      val a = Primitive.arrayZeroed (List.length xs)
    in
      fillFrom (a, 0, xs);
      Primitive.freeze a
    end

  (* The body of `Vector.tabulate`: one array, `f` applied once per index
     in increasing order and its result written there, and the freeze.  A
     negative length faults before `f` is applied. *)
  fun vectorTabulate (n, f) =
    let
      val a = Primitive.arrayZeroed n
      fun fill i =
        if i < n then (Primitive.arrayUpdate (a, i, f i); fill (i + 1))
        else ()
    in
      fill 0;
      Primitive.freeze a
    end

  (* The body of `Vector.fromListIn`: that of `Vector.fromList` with its
     array, and so the vector, placed in region `r`. *)
  fun vectorFromListIn (r, xs) =
    let
      val a = Primitive.arrayZeroedIn (r, List.length xs)
    in
      fillFrom (a, 0, xs);
      Primitive.freeze a
    end

  (* The body of `Vector.tabulateIn`: that of `Vector.tabulate` with its
     array, and so the vector, placed in region `r`. *)
  fun vectorTabulateIn (r, n, f) =
    let
      val a = Primitive.arrayZeroedIn (r, n)
      fun fill i =
        if i < n then (Primitive.arrayUpdate (a, i, f i); fill (i + 1))
        else ()
    in
      fill 0;
      Primitive.freeze a
    end

  (* The body of `Vector.concat`: one walk of the list for the length of
     the result, one array, a second walk that writes each element once,
     from index 0, and the freeze.  The first walk counts down from the
     greatest `int`, and a length above it faults with `ObjectTooLarge`,
     as one above the largest vector does where the array is made. *)
  fun vectorConcat vs =
    let
      val greatestInt = 0x7FFFFFFF
      fun unused ([], left) = left
        | unused (v :: rest, left) =
            let
              val n = Primitive.vectorLength v
            in
              if left < n then Primitive.objectTooLargeFault ()
              else unused (rest, left - n)
            end
      val a = Primitive.arrayZeroed (greatestInt - unused (vs, greatestInt))
      (* Writes the elements of `v`, which has `n`, from index `i` up into
         `a` from index `j` up, and gives the index after the last one
         written. *)
      fun copy (v, n, i, j) =
        if i < n then
          (Primitive.arrayUpdate (a, j, Primitive.vectorSub (v, i));
           copy (v, n, i + 1, j + 1))
        else j
      fun copyEach ([], _) = ()
        | copyEach (v :: rest, j) =
            copyEach (rest, copy (v, Primitive.vectorLength v, 0, j))
    in
      copyEach (vs, 0);
      Primitive.freeze a
    end
in
  structure Vector = struct
    (* `fromList l`: the elements of `l`, in order. *)
    val fromList = Primitive.vectorFromList

    (* `tabulate (n, f)`: `f 0`, ..., `f (n - 1)`, applied in that
       order. *)
    val tabulate = Primitive.vectorTabulate

    (* `fromListIn (r, l)`: `fromList l`, placed in region `r`.  As every
       vector's, its elements reach no region and no `local` value, so a
       list placed in `r` may hold data but no boxed value. *)
    val fromListIn = Primitive.vectorFromListIn

    (* `tabulateIn (r, n, f)`: `tabulate (n, f)`, placed in region `r`. *)
    val tabulateIn = Primitive.vectorTabulateIn

    (* `sub (v, i)`: the element at index `i`. *)
    val sub = Primitive.vectorSub

    val length = Primitive.vectorLength

    (* Every function below reads the vector by `sub` from index 0 up,
       or from the last index down for a right fold, and calls its
       callback once per element read, in that order; a search stops at
       the first element that answers.  A fold moves its index
       after the callback, so that it holds one index and not two. *)

    (* `update (v, i, x)`: a new vector equal to `v` but `x` at index
       `i`; an index outside `v` faults before anything is built. *)
    fun update (v, i, x) =
      if i < 0 orelse length v <= i then Primitive.boundsFault ()
      else tabulate (length v, fn j => if j = i then x else sub (v, j))

    (* `concat vs`: the elements of each vector of `vs`, in order. *)
    val concat = Primitive.vectorConcat

    fun mapi f v = tabulate (length v, fn i => f (i, sub (v, i)))

    fun map f v = tabulate (length v, fn i => f (sub (v, i)))

    fun appi f v =
      let
        fun loop i =
          if i < length v then (f (i, sub (v, i)) : unit; loop (i + 1))
          else ()
      in
        loop 0
      end

    fun app f v = appi (fn (_, x) => f x) v

    fun foldli f acc v =
      let
        fun loop (i, acc) =
          if i < length v then
            let val acc = f (i, sub (v, i), acc) in loop (i + 1, acc) end
          else acc
      in
        loop (0, acc)
      end

    fun foldri f acc v =
      let
        fun loop (i, acc) =
          if 0 <= i then
            let val acc = f (i, sub (v, i), acc) in loop (i - 1, acc) end
          else acc
      in
        loop (length v - 1, acc)
      end

    fun foldl f acc v = foldli (fn (_, x, acc) => f (x, acc)) acc v

    fun foldr f acc v = foldri (fn (_, x, acc) => f (x, acc)) acc v

    fun findi p v =
      let
        fun loop i =
          if length v <= i then NONE
          else
            let val x = sub (v, i) in
              if p (i, x) then SOME (i, x) else loop (i + 1)
            end
      in
        loop 0
      end

    fun find p v =
      case findi (fn (_, x) => p x) v of
        NONE => NONE
      | SOME (_, x) => SOME x

    fun exists p v =
      case findi (fn (_, x) => p x) v of
        NONE => false
      | SOME _ => true

    fun all p v = not (exists (fn x => not (p x)) v)

    (* `collate compare (v, w)`: compares the elements at each index
       from 0 up by `compare` and returns the first result that is not
       `EQUAL`, calling `compare` no further; when one vector runs out
       first it is less, and when both run out together the result is
       `EQUAL`.  The annotation gives SML's type: both vectors hold one
       element type. *)
    fun collate (compare : 'a * 'a -> order) (v, w) =
      let
        val n = length v
        val m = length w
        val common = if n < m then n else m
        fun loop i =
          if i < common then
            case compare (sub (v, i), sub (w, i)) of
              EQUAL => loop (i + 1)
            | unequal => unequal
          else Int.compare (n, m)
      in
        loop 0
      end
  end
end

val vector = Vector.fromList
