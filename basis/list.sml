(* List: SML's LIST signature over the initial `list` datatype, each
   function with SML's meaning.  `@` names `append` (design 4, "What each
   operator means"), so this structure writes `append` by name.  Where
   SML raises `Subscript` (`nth`, `take`, `drop`), the function faults
   with `Bounds` (design 4), by the primitive `boundsFault`, and so does
   `tabulate` for a negative count, where SML raises `Size`; `hd`, `tl`
   and `last` fault the same way on `[]`, where SML raises `Empty`.
   `tryNth` returns `NONE` where `nth` faults, and `foldlResult` is
   `foldl` with a step that can fail, and `sort` a stable merge sort by a
   comparison that returns `order` (design 4, "Basis").

   Every function runs in constant stack apart from its callbacks
   (design 4, "Basis"): a loop over a list is a tail call.  A function
   that builds a list conses what it keeps onto a reversed accumulator
   and reverses it at the end, so it allocates two cells per element kept
   and calls its callback on the elements left to right, as SML's Basis
   has it.  `foldr` folds left over a reversed copy: one cell per element,
   callback right to left. *)

structure List = struct
  fun null [] = true
    | null (_ :: _) = false

  local
    fun count (n, []) = n
      | count (n, _ :: rest) = count (n + 1, rest)
  in
    fun length xs = count (0, xs)
  end

  fun revAppend ([], ys) = ys
    | revAppend (x :: xs, ys) = revAppend (xs, x :: ys)

  fun rev xs = revAppend (xs, [])

  (* `append (xs, [])` is `xs` itself, uncopied; otherwise `xs` is copied
     and the result ends in `ys` itself. *)
  fun append (xs, []) = xs
    | append (xs, ys) = revAppend (rev xs, ys)

  fun getItem [] = NONE
    | getItem (x :: xs) = SOME (x, xs)

  (* `gather` holds the elements so far reversed; each inner list costs
     its length, an empty one a single step, and the result shares the
     last inner list as `append` shares its second. *)
  local
    fun gather ([], acc) = rev acc
      | gather ([last], acc) = revAppend (acc, last)
      | gather (xs :: rest, acc) = gather (rest, revAppend (xs, acc))
  in
    fun concat xss = gather (xss, [])
  end

  fun app _ [] = ()
    | app f (x :: xs) = (f x : unit; app f xs)

  (* Each `...Onto` helper below conses what it keeps onto `acc`, which
     holds it reversed, and reverses `acc` once at the end. *)

  local
    fun mapOnto (_, [], acc) = rev acc
      | mapOnto (f, x :: xs, acc) = mapOnto (f, xs, f x :: acc)
  in
    fun map f xs = mapOnto (f, xs, [])
  end

  local
    fun mapPartialOnto (_, [], acc) = rev acc
      | mapPartialOnto (f, x :: xs, acc) =
          case f x of
            SOME y => mapPartialOnto (f, xs, y :: acc)
          | NONE => mapPartialOnto (f, xs, acc)
  in
    fun mapPartial f xs = mapPartialOnto (f, xs, [])
  end

  fun find _ [] = NONE
    | find keep (x :: xs) = if keep x then SOME x else find keep xs

  local
    fun filterOnto (_, [], acc) = rev acc
      | filterOnto (keep, x :: xs, acc) =
          if keep x then filterOnto (keep, xs, x :: acc)
          else filterOnto (keep, xs, acc)
  in
    fun filter keep xs = filterOnto (keep, xs, [])
  end

  local
    fun partitionOnto (_, [], yes, no) = (rev yes, rev no)
      | partitionOnto (keep, x :: xs, yes, no) =
          if keep x then partitionOnto (keep, xs, x :: yes, no)
          else partitionOnto (keep, xs, yes, x :: no)
  in
    fun partition keep xs = partitionOnto (keep, xs, [], [])
  end

  fun foldl _ acc [] = acc
    | foldl f acc (x :: xs) = foldl f (f (x, acc)) xs

  (* Folding left over a reversed copy calls `f` from right to left, as
     SML's recursion does, in constant stack: one cell per element. *)
  fun foldr f acc xs = foldl f acc (rev xs)

  (* `foldl` with a step that can fail: the first `Err` is the result,
     returned as the step gave it, and the step does not run again. *)
  fun foldlResult _ acc [] = Ok acc
    | foldlResult f acc (x :: xs) =
        case f (x, acc) of
          Ok next => foldlResult f next xs
        | failed => failed

  fun exists _ [] = false
    | exists p (x :: xs) = p x orelse exists p xs

  fun all _ [] = true
    | all p (x :: xs) = p x andalso all p xs

  (* The annotation gives SML's type: both lists hold one element type. *)
  fun collate _ ([], []) = EQUAL
    | collate _ ([], _ :: _) = LESS
    | collate _ (_ :: _, []) = GREATER
    | collate (compare : 'a * 'a -> order) (x :: xs, y :: ys) =
        case compare (x, y) of
          EQUAL => collate compare (xs, ys)
        | unequal => unequal

  fun nth (xs, i) =
    if i < 0 then Primitive.boundsFault ()
    else
      case xs of
        [] => Primitive.boundsFault ()
      | x :: rest => if i = 0 then x else nth (rest, i - 1)

  (* `nth` with `NONE` where `nth` faults (design 4, "Basis"). *)
  fun tryNth (xs, i) =
    if i < 0 then NONE
    else
      case xs of
        [] => NONE
      | x :: rest => if i = 0 then SOME x else tryNth (rest, i - 1)

  fun hd [] = Primitive.boundsFault ()
    | hd (x :: _) = x

  fun tl [] = Primitive.boundsFault ()
    | tl (_ :: rest) = rest

  fun last [] = Primitive.boundsFault ()
    | last [x] = x
    | last (_ :: rest) = last rest

  local
    fun takeOnto (xs, n, acc) =
      if n = 0 then rev acc
      else
        case xs of
          [] => Primitive.boundsFault ()
        | x :: rest => takeOnto (rest, n - 1, x :: acc)
  in
    fun take (xs, n) =
      if n < 0 then Primitive.boundsFault () else takeOnto (xs, n, [])
  end

  fun drop (xs, n) =
    if n < 0 then Primitive.boundsFault ()
    else if n = 0 then xs
    else
      case xs of
        [] => Primitive.boundsFault ()
      | _ :: rest => drop (rest, n - 1)

  (* [f 0] first, as SML has it; the loop is a tail call. *)
  fun tabulate (n, f) =
    let
      fun build (i, built) =
        if i = n then rev built else build (i + 1, f i :: built)
    in
      if n < 0 then Primitive.boundsFault () else build (0, [])
    end

  (* `sort` is a stable bottom-up merge sort (design 4, "Basis"): each
     pass of `mergeRuns` merges neighboring runs, each run sorted, until
     one is left.  A merge conses onto an accumulator, so its result runs
     the other way, and a pass conses its results onto `merged`, so it
     reverses the order of the runs; the passes alternate direction
     instead of reversing back.  With `up`, each run ascends and the list
     of runs holds them first to last; otherwise each run descends and the
     list holds them last to first, so `first` is the earlier run of a
     pair with `up` and the later one without.

     `mergeOnto` always asks `compare (earlier, later)` and moves the
     later run's element ahead only on `GREATER`, as OCaml's
     `stable_sort` does, so equal elements keep their order even under a
     comparison that never answers `EQUAL`.  Ascending, it takes the
     smaller head; descending, the larger, and a tie takes the later
     run's, which consing then puts after the earlier run's.

     The singleton runs take two cells per element; a pass conses one
     cell per element, reversing a last run left without a partner to the
     new direction, and one per run it makes; a descending final run is
     reversed.  So `sort` makes at most about n (ceil (log2 n) + 4) cells,
     and all but the result's n are garbage when it returns. *)
  local
    fun mergeOnto (_, _, [], second, acc) = revAppend (second, acc)
      | mergeOnto (_, _, first, [], acc) = revAppend (first, acc)
      | mergeOnto
          (compare, up, first as x :: restFirst, second as y :: restSecond,
           acc) =
          let
            val takeSecond =
              if up then compare (x, y) = GREATER
              else compare (y, x) = GREATER
          in
            if takeSecond then
              mergeOnto (compare, up, first, restSecond, y :: acc)
            else mergeOnto (compare, up, restFirst, second, x :: acc)
          end

    fun mergeRuns (_, [], _, []) = []
      | mergeRuns (_, [run], up, []) = if up then run else rev run
      | mergeRuns (compare, [], up, merged) =
          mergeRuns (compare, merged, not up, [])
      | mergeRuns (compare, [run], up, merged) =
          mergeRuns (compare, [], up, rev run :: merged)
      | mergeRuns (compare, first :: second :: rest, up, merged) =
          let val run = mergeOnto (compare, up, first, second, [])
          in mergeRuns (compare, rest, up, run :: merged) end
  in
    fun sort compare xs =
      mergeRuns
        (compare, foldl (fn (x, runs) => [x] :: runs) [] xs, false, [])
  end

end

val null = List.null
val hd = List.hd
val tl = List.tl
val length = List.length
val rev = List.rev
val app = List.app
val map = List.map
val foldl = List.foldl
val foldr = List.foldr
