(* Result: the combinators design 4 names for the initial `result`
   datatype, curried as Option's are. *)

structure Result = struct
  fun map f (Ok x) = Ok (f x)
    | map _ (Err e) = Err e

  fun mapErr _ (Ok x) = Ok x
    | mapErr f (Err e) = Err (f e)

  fun bind f (Ok x) = f x
    | bind _ (Err e) = Err e

  fun withDefault _ (Ok x) = x
    | withDefault default (Err _) = default
end
