(* ListPair: SML's LIST_PAIR signature, each function with SML's
   meaning.  The plain forms stop at the end of the shorter list and
   leave the rest of the longer one unread.  Where SML raises
   `UnequalLengths`, the `Eq` forms fault with `Bounds`, by the
   primitive `boundsFault`; `allEq` gives `false` for lists of unequal
   length, as SML has it.

   Every function runs in constant stack apart from its callbacks and
   calls them on the pairs from left to right, `foldr` and `foldrEq` from
   right to left, as `List`'s do.  `appEq`, `mapEq`, `foldlEq` and
   `allEq` run their function on the pairs before the shorter list ends,
   as SML's Basis asks of a form that needs equal lengths; `zipEq`
   and `foldrEq` pair the lists first, so `foldrEq` faults before it calls
   its function.  The builders gather in reverse and then reverse, two
   cells per pair; `foldr` folds left over the reversed pairs, one cell
   per pair; `unzip` builds both lists from the end of a reversed copy,
   three cells per pair. *)

structure ListPair = struct
  local
    (* The pairs of both lists onto `acc`, reversed: lists of unequal length
       fault when `exact` asks for equal ones. *)
    fun pairsOnto (exact, x :: xs, y :: ys, acc) =
          pairsOnto (exact, xs, ys, (x, y) :: acc)
      | pairsOnto (_, [], [], acc) = acc
      | pairsOnto (exact, _, _, acc) =
          if exact then Primitive.boundsFault () else acc

  in
    fun zip (xs, ys) = List.rev (pairsOnto (false, xs, ys, []))
    fun zipEq (xs, ys) = List.rev (pairsOnto (true, xs, ys, []))

    (* Folding left over the reversed pairs calls `f` from right to left,
       as SML's recursion does, in constant stack. *)
    fun foldr f init (xs, ys) =
      List.foldl (fn ((x, y), acc) => f (x, y, acc)) init
        (pairsOnto (false, xs, ys, []))

    fun foldrEq f init (xs, ys) =
      List.foldl (fn ((x, y), acc) => f (x, y, acc)) init
        (pairsOnto (true, xs, ys, []))
  end

  (* The loop of a plain form stops where either list ends; that of
     `appEq`, `mapEq` and `foldlEq` faults where only one does. *)

  fun app f (xs, ys) =
    let
      fun loop (x :: xs, y :: ys) = (f (x, y) : unit; loop (xs, ys))
        | loop _ = ()
    in
      loop (xs, ys)
    end

  fun appEq f (xs, ys) =
    let
      fun loop (x :: xs, y :: ys) = (f (x, y) : unit; loop (xs, ys))
        | loop ([], []) = ()
        | loop _ = Primitive.boundsFault ()
    in
      loop (xs, ys)
    end

  fun map f (xs, ys) =
    let
      fun loop (x :: xs, y :: ys, acc) = loop (xs, ys, f (x, y) :: acc)
        | loop (_, _, acc) = List.rev acc
    in
      loop (xs, ys, [])
    end

  fun mapEq f (xs, ys) =
    let
      fun loop (x :: xs, y :: ys, acc) = loop (xs, ys, f (x, y) :: acc)
        | loop ([], [], acc) = List.rev acc
        | loop _ = Primitive.boundsFault ()
    in
      loop (xs, ys, [])
    end

  fun foldl f init (xs, ys) =
    let
      fun loop (x :: xs, y :: ys, acc) = loop (xs, ys, f (x, y, acc))
        | loop (_, _, acc) = acc
    in
      loop (xs, ys, init)
    end

  fun foldlEq f init (xs, ys) =
    let
      fun loop (x :: xs, y :: ys, acc) = loop (xs, ys, f (x, y, acc))
        | loop ([], [], acc) = acc
        | loop _ = Primitive.boundsFault ()
    in
      loop (xs, ys, init)
    end

  local
    fun splitOnto ([], xs, ys) = (xs, ys)
      | splitOnto ((x, y) :: rest, xs, ys) = splitOnto (rest, x :: xs, y :: ys)
  in
    fun unzip pairs = splitOnto (List.rev pairs, [], [])
  end

  fun all p (xs, ys) =
    let
      fun loop (x :: xs, y :: ys) = p (x, y) andalso loop (xs, ys)
        | loop _ = true
    in
      loop (xs, ys)
    end

  fun exists p (xs, ys) =
    let
      fun loop (x :: xs, y :: ys) = p (x, y) orelse loop (xs, ys)
        | loop _ = false
    in
      loop (xs, ys)
    end

  fun allEq p (xs, ys) =
    let
      fun loop (x :: xs, y :: ys) = p (x, y) andalso loop (xs, ys)
        | loop ([], []) = true
        | loop _ = false
    in
      loop (xs, ys)
    end
end
