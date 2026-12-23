(* Message_types: a program settled as the compiler settles it, and the
   parameter types of the functions it reaches. *)

type t = {
  settled : Mono.t;
  at : Mono.place;
  span : Span.t;
  functions : (string * Types.t) list;
}

let parameter (binding : Typed_tree.function_binding) =
  match Types.view binding.function_ty with
  | Function { domain; _ } -> domain
  | Variable _ | Constructed _ | Tuple _ | Record _ ->
      failwith "a function of no function type"

let of_text ?(path = "message.sml") text =
  let ( let* ) = Result.bind in
  let* parsed = Result.map_error Parse.describe (Parse.program ~path text) in
  let* closed =
    Result.map_error Type_error.describe (Basis_fixture.closed parsed)
  in
  let* checked =
    Result.map_error
      (fun errors -> String.concat "\n" (List.map Match_check.describe errors))
      (Match_check.closed closed)
  in
  let* written =
    Result.map_error Eval.describe_stop (Write_back.program checked)
  in
  let* settled =
    Result.map_error Mono.describe_error
      (Mono.program
         (fst (Core_name.program_names ()))
         written
         [ { qualifiers = []; name = "main" } ])
  in
  let named instance =
    let binding = Mono.binding instance in
    match Value_var.name binding.var with
    | "main" -> None
    | name -> Some (name, parameter binding)
  in
  match Mono.entries settled with
  | [ main ] ->
      Ok
        {
          settled;
          at = Mono.function_place main;
          span = Value_var.span (Mono.binding main).var;
          functions = List.filter_map named (Mono.functions settled);
        }
  | [] | _ :: _ :: _ -> failwith "a program entered at main has one entry"

let settled t = t.settled
let names t = List.map fst t.functions
let ty t name = List.assoc_opt name t.functions
let layout t = Mono.layout t.settled
let check t ty ~limit = Sendable.check t.settled t.at t.span ty ~limit
