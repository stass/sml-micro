(* Equality: the verdict on [=] and [<>] at one operand type.  [bool] is a
   nullary enum; [int] and [char] are scalars; no float type is in the
   initial environment.  Entry point: [classify].  Caller: Infer, when it
   closes a top-level declaration. *)

type refused = On_text | On_list | On_ref | On_function | On_tuple | On_unit

type verdict = Admitted | Open | Refused of refused

let classify_builtin : Types.builtin -> verdict = function
  | Int | Bool | Char -> Admitted
  | String -> Refused On_text
  | List -> Refused On_list
  | Ref -> Refused On_ref

let classify operand =
  match Types.view operand with
  | Variable _ -> Open
  | Constructed { tycon = Builtin builtin; _ } -> classify_builtin builtin
  | Function _ -> Refused On_function
  | Tuple [] -> Refused On_unit
  | Tuple (_ :: _) -> Refused On_tuple
