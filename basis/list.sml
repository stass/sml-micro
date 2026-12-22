(* List: SML's LIST signature over the initial `list` datatype, each
   function with SML's meaning.  `@` names `append`, so this structure
   writes `append` by name.  Where SML raises `Subscript` (`nth`,
   `take`, `drop`), the function faults with `Bounds`, by the
   primitive `boundsFault`, and so does `tabulate` for a negative
   count, where SML raises `Size`; `hd`, `tl` and `last` fault the
   same way on `[]`, where SML raises `Empty`.  `tryNth` returns
   `NONE` where `nth` faults, and `foldlResult` is `foldl` with a step
   that can fail, and `sort` a stable merge sort by a comparison that
   returns `order`.

   Every function runs in constant stack apart from its callbacks: a
   loop over a list is a tail call.  A function that builds a list
   conses what it keeps onto a reversed accumulator and reverses it at
   the end, so it allocates two cells per element kept and calls its
   callback on the elements left to right, as SML's Basis has it.
   `foldr` folds left over a reversed copy: one cell per element,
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

  (* Each function below that takes a function applies it in a loop of its
     own, and hands it to no other function: the form in which a call can
     be compiled with the code of the function it gives built in. *)

  fun app f xs =
    let
      fun loop [] = ()
        | loop (x :: rest) = (f x : unit; loop rest)
    in
      loop xs
    end

  (* A loop that builds a list conses what it keeps onto `acc`, which
     holds it reversed, and reverses `acc` once at the end. *)

  fun map f xs =
    let
      fun loop ([], acc) = rev acc
        | loop (x :: rest, acc) = loop (rest, f x :: acc)
    in
      loop (xs, [])
    end

  fun mapPartial f xs =
    let
      fun loop ([], acc) = rev acc
        | loop (x :: rest, acc) =
            case f x of
              SOME y => loop (rest, y :: acc)
            | NONE => loop (rest, acc)
    in
      loop (xs, [])
    end

  fun find keep xs =
    let
      fun loop [] = NONE
        | loop (x :: rest) = if keep x then SOME x else loop rest
    in
      loop xs
    end

  fun filter keep xs =
    let
      fun loop ([], acc) = rev acc
        | loop (x :: rest, acc) =
            if keep x then loop (rest, x :: acc) else loop (rest, acc)
    in
      loop (xs, [])
    end

  fun partition keep xs =
    let
      fun loop ([], yes, no) = (rev yes, rev no)
        | loop (x :: rest, yes, no) =
            if keep x then loop (rest, x :: yes, no)
            else loop (rest, yes, x :: no)
    in
      loop (xs, [], [])
    end

  fun foldl f acc xs =
    let
      fun loop ([], acc) = acc
        | loop (x :: rest, acc) = loop (rest, f (x, acc))
    in
      loop (xs, acc)
    end

  (* Folding left over a reversed copy calls `f` from right to left, as
     SML's recursion does, in constant stack: one cell per element. *)
  fun foldr f acc xs =
    let
      fun loop ([], acc) = acc
        | loop (x :: rest, acc) = loop (rest, f (x, acc))
    in
      loop (rev xs, acc)
    end

  (* `foldl` with a step that can fail: the first `Err` is the result,
     returned as the step gave it, and the step does not run again. *)
  fun foldlResult f acc xs =
    let
      fun loop ([], acc) = Ok acc
        | loop (x :: rest, acc) =
            case f (x, acc) of
              Ok next => loop (rest, next)
            | failed => failed
    in
      loop (xs, acc)
    end

  fun exists p xs =
    let
      fun loop [] = false
        | loop (x :: rest) = p x orelse loop rest
    in
      loop xs
    end

  fun all p xs =
    let
      fun loop [] = true
        | loop (x :: rest) = p x andalso loop rest
    in
      loop xs
    end

  (* The annotation gives SML's type: both lists hold one element type. *)
  fun collate (compare : 'a * 'a -> order) (xs, ys) =
    let
      fun loop ([], []) = EQUAL
        | loop ([], _ :: _) = LESS
        | loop (_ :: _, []) = GREATER
        | loop (x :: xs, y :: ys) =
            case compare (x, y) of
              EQUAL => loop (xs, ys)
            | unequal => unequal
    in
      loop (xs, ys)
    end

  fun nth (xs, i) =
    if i < 0 then Primitive.boundsFault ()
    else
      case xs of
        [] => Primitive.boundsFault ()
      | x :: rest => if i = 0 then x else nth (rest, i - 1)

  (* `nth` with `NONE` where `nth` faults. *)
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

  (* `sort` is a stable bottom-up merge sort: each pass of `mergeRuns`
     merges neighboring runs, each run sorted, until one is left.  A merge
     conses onto an accumulator, so its result runs the other way, and a
     pass conses its results onto `merged`, so it reverses the order of the
     runs; the passes alternate direction instead of reversing back.  With
     `up`, each run ascends and the list of runs holds them first to last;
     otherwise each run descends and the list holds them last to first, so
     `first` is the earlier run of a pair with `up` and the later one
     without.

     `mergeOnto` always asks `compare (earlier, later)` and moves the later
     run's element ahead only on `GREATER`, as OCaml's `stable_sort` does, so
     equal elements keep their order even under a comparison that never answers
     `EQUAL`.  Ascending, it takes the smaller head; descending, the larger,
     and a tie takes the later run's, which consing then puts after the earlier
     run's.

     The singleton runs take two cells per element; a pass conses one
     cell per element, reversing a last run left without a partner to the
     new direction, and one per run it makes; a descending final run is
     reversed.  So `sort` makes at most about n (ceil (log2 n) + 4) cells,
     and all but the result's n are garbage when it returns. *)
  fun sort compare xs =
    let
      fun mergeOnto (_, [], second, acc) = revAppend (second, acc)
        | mergeOnto (_, first, [], acc) = revAppend (first, acc)
        | mergeOnto
            (up, first as x :: restFirst, second as y :: restSecond, acc) =
            let
              val takeSecond =
                if up then compare (x, y) = GREATER
                else compare (y, x) = GREATER
            in
              if takeSecond then mergeOnto (up, first, restSecond, y :: acc)
              else mergeOnto (up, restFirst, second, x :: acc)
            end

      fun mergeRuns ([], _, []) = []
        | mergeRuns ([run], up, []) = if up then run else rev run
        | mergeRuns ([], up, merged) = mergeRuns (merged, not up, [])
        | mergeRuns ([run], up, merged) =
            mergeRuns ([], up, rev run :: merged)
        | mergeRuns (first :: second :: rest, up, merged) =
            let val run = mergeOnto (up, first, second, [])
            in mergeRuns (rest, up, run :: merged) end
    in
      mergeRuns (foldl (fn (x, runs) => [x] :: runs) [] xs, false, [])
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
