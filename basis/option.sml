(* Option: SML's OPTION signature, with `bind` and `withDefault` (design 4,
   "Basis").  `valOf NONE` faults with `Bounds`, where SML raises `Option`
   (design 4, "Where SML raises"). *)

structure Option = struct
  fun getOpt (SOME x, _) = x
    | getOpt (NONE, default) = default

  fun valOf (SOME x) = x
    | valOf NONE = Primitive.boundsFault ()

  fun isSome (SOME _) = true
    | isSome NONE = false

  fun filter keep x = if keep x then SOME x else NONE

  fun join (SOME inner) = inner
    | join NONE = NONE

  fun app f (SOME x) = f x
    | app _ NONE = ()

  fun map f (SOME x) = SOME (f x)
    | map _ NONE = NONE

  fun mapPartial f (SOME x) = f x
    | mapPartial _ NONE = NONE

  fun compose (f, g) x =
    case g x of
      SOME y => SOME (f y)
    | NONE => NONE

  fun composePartial (f, g) x =
    case g x of
      SOME y => f y
    | NONE => NONE

  (* `bind f x` is `mapPartial f x`, under the name design 4 gives it. *)
  fun bind f x = mapPartial f x

  (* `withDefault default x` is `getOpt (x, default)`, curried. *)
  fun withDefault default x = getOpt (x, default)
end

val getOpt = Option.getOpt
val valOf = Option.valOf
val isSome = Option.isSome
