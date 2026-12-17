(* ListPair: SML's LIST_PAIR signature, each function with SML's meaning
   (design 4, "Basis").  The plain forms stop at the end of the shorter
   list and leave the rest of the longer one unread.  Where SML raises
   `UnequalLengths`, the `Eq` forms fault with `Bounds` (design 4,
   "Failure model"), by the primitive `boundsFault`; `allEq` gives `false`
   for lists of unequal length, as SML has it.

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
    (* Where a walk over both lists stops: lists of unequal length fault
       when `exact` asks for equal ones. *)
    fun atEnd (_, [], []) = ()
      | atEnd (exact, _, _) = if exact then Primitive.boundsFault () else ()

    fun pairsOnto (exact, x :: xs, y :: ys, acc) =
          pairsOnto (exact, xs, ys, (x, y) :: acc)
      | pairsOnto (exact, xs, ys, acc) = (atEnd (exact, xs, ys); acc)

    fun appBoth (exact, f, x :: xs, y :: ys) =
          (f (x, y) : unit; appBoth (exact, f, xs, ys))
      | appBoth (exact, _, xs, ys) = atEnd (exact, xs, ys)

    fun mapOnto (exact, f, x :: xs, y :: ys, acc) =
          mapOnto (exact, f, xs, ys, f (x, y) :: acc)
      | mapOnto (exact, _, xs, ys, acc) = (atEnd (exact, xs, ys); List.rev acc)

    fun foldlBoth (exact, f, acc, x :: xs, y :: ys) =
          foldlBoth (exact, f, f (x, y, acc), xs, ys)
      | foldlBoth (exact, _, acc, xs, ys) = (atEnd (exact, xs, ys); acc)

    (* Folding left over the reversed pairs calls `f` from right to left,
       as SML's recursion does, in constant stack. *)
    fun foldrBoth (exact, f, init, xs, ys) =
      List.foldl (fn ((x, y), acc) => f (x, y, acc)) init
        (pairsOnto (exact, xs, ys, []))
  in
    fun zip (xs, ys) = List.rev (pairsOnto (false, xs, ys, []))
    fun zipEq (xs, ys) = List.rev (pairsOnto (true, xs, ys, []))
    fun app f (xs, ys) = appBoth (false, f, xs, ys)
    fun appEq f (xs, ys) = appBoth (true, f, xs, ys)
    fun map f (xs, ys) = mapOnto (false, f, xs, ys, [])
    fun mapEq f (xs, ys) = mapOnto (true, f, xs, ys, [])
    fun foldl f init (xs, ys) = foldlBoth (false, f, init, xs, ys)
    fun foldlEq f init (xs, ys) = foldlBoth (true, f, init, xs, ys)
    fun foldr f init (xs, ys) = foldrBoth (false, f, init, xs, ys)
    fun foldrEq f init (xs, ys) = foldrBoth (true, f, init, xs, ys)
  end

  local
    fun splitOnto ([], xs, ys) = (xs, ys)
      | splitOnto ((x, y) :: rest, xs, ys) = splitOnto (rest, x :: xs, y :: ys)
  in
    fun unzip pairs = splitOnto (List.rev pairs, [], [])
  end

  fun all p (x :: xs, y :: ys) = p (x, y) andalso all p (xs, ys)
    | all _ _ = true

  fun exists p (x :: xs, y :: ys) = p (x, y) orelse exists p (xs, ys)
    | exists _ _ = false

  fun allEq p (x :: xs, y :: ys) = p (x, y) andalso allEq p (xs, ys)
    | allEq _ ([], []) = true
    | allEq _ _ = false
end
