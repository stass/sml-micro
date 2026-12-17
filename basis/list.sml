(* List: SML's LIST signature over the initial `list` datatype, each
   function with SML's meaning.  `@` names `append` (design 4, "What each
   operator means"), so this structure writes `append` by name.  Where
   SML raises `Subscript` (`nth`, `take`, `drop`), the function faults
   with `Bounds` (design 4), by the primitive `boundsFault`, and so does
   `tabulate` for a negative count, where SML raises `Size`; `hd`, `tl`
   and `last` fault the same way on `[]`, where SML raises `Empty`.  Left
   out: `collate`, whose SML type
   `('a * 'a -> order) -> 'a list * 'a list -> order` its body cannot
   state without an annotation with a type variable
   (basis_review_leftovers).  A loop over a list is a tail call,
   so `length`, `rev` and `foldl` run in constant depth; `append`, `map`
   and `foldr` recurse once per element, as in SML. *)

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

  fun append ([], ys) = ys
    | append (x :: xs, ys) = x :: append (xs, ys)

  fun getItem [] = NONE
    | getItem (x :: xs) = SOME (x, xs)

  fun concat [] = []
    | concat (xs :: rest) = append (xs, concat rest)

  fun app _ [] = ()
    | app f (x :: xs) = (f x : unit; app f xs)

  fun map _ [] = []
    | map f (x :: xs) = f x :: map f xs

  fun mapPartial _ [] = []
    | mapPartial f (x :: xs) =
        case f x of
          SOME y => y :: mapPartial f xs
        | NONE => mapPartial f xs

  fun find _ [] = NONE
    | find keep (x :: xs) = if keep x then SOME x else find keep xs

  fun filter _ [] = []
    | filter keep (x :: xs) =
        if keep x then x :: filter keep xs else filter keep xs

  fun partition _ [] = ([], [])
    | partition keep (x :: xs) =
        let val (yes, no) = partition keep xs in
          if keep x then (x :: yes, no) else (yes, x :: no)
        end

  fun foldl _ acc [] = acc
    | foldl f acc (x :: xs) = foldl f (f (x, acc)) xs

  fun foldr _ acc [] = acc
    | foldr f acc (x :: xs) = f (x, foldr f acc xs)

  fun exists _ [] = false
    | exists p (x :: xs) = p x orelse exists p xs

  fun all _ [] = true
    | all p (x :: xs) = p x andalso all p xs

  fun nth (xs, i) =
    if i < 0 then Primitive.boundsFault ()
    else
      case xs of
        [] => Primitive.boundsFault ()
      | x :: rest => if i = 0 then x else nth (rest, i - 1)

  fun hd [] = Primitive.boundsFault ()
    | hd (x :: _) = x

  fun tl [] = Primitive.boundsFault ()
    | tl (_ :: rest) = rest

  fun last [] = Primitive.boundsFault ()
    | last [x] = x
    | last (_ :: rest) = last rest

  fun take (xs, n) =
    if n < 0 then Primitive.boundsFault ()
    else if n = 0 then []
    else
      case xs of
        [] => Primitive.boundsFault ()
      | x :: rest => x :: take (rest, n - 1)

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
