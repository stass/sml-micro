(* Result: the combinators design 4 names for the initial `result`
   datatype, curried as Option's are.  `fromOption` brings an option into
   a chain of `val*`, naming the error its absence means (design 4,
   "Passing an error on"); `toOption` goes the other way and drops the
   error. *)

structure Result = struct
  fun map f (Ok x) = Ok (f x)
    | map _ (Err e) = Err e

  fun mapErr _ (Ok x) = Ok x
    | mapErr f (Err e) = Err (f e)

  fun bind f (Ok x) = f x
    | bind _ (Err e) = Err e

  fun withDefault _ (Ok x) = x
    | withDefault default (Err _) = default

  fun fromOption _ (SOME x) = Ok x
    | fromOption err NONE = Err err

  fun isOk (Ok _) = true
    | isOk (Err _) = false

  fun toOption (Ok x) = SOME x
    | toOption (Err _) = NONE

  (* `f` runs on an `Ok` value only, as `Option.app` runs on `SOME`. *)
  fun app f (Ok x) = f x
    | app _ (Err _) = ()
end
