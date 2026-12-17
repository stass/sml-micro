(* Overload: the overloaded primitives and their spellings.  Callers:
   Primitive, Types (a use's site), Initial (the names [~] and [abs]),
   Type_error (diagnostics). *)

type t = Operator of Infix.operation | Negate | Absolute

(* The operator whose meaning is the operation: Infix fixes one operator
   per operation. *)
let operator_spelling operation =
  match
    List.find_opt
      (fun operator -> Infix.meaning operator = Operation operation)
      Infix.all
  with
  | Some operator -> Infix.spelling operator
  | None -> Internal_error.unlocated "an operation no operator denotes"

let spelling = function
  | Operator operation -> operator_spelling operation
  | Negate -> "~"
  | Absolute -> "abs"

let named = [ Negate; Absolute ]
