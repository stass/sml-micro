(* Basis_fixture: the Basis around a test program, and its parts of the
   answers counted once from the Basis alone. *)

let closed program = Infer.program ~basis:(Basis.declarations ()) program

let infer program =
  Result.map (fun (closed : Infer.closed) -> closed.typed) (closed program)

let basis_only =
  lazy
    (match infer [] with
    | Ok typed -> typed
    | Error error -> failwith ("the Basis: " ^ Type_error.describe error))

let rec drop count list =
  match list with
  | _ :: rest when count > 0 -> drop (count - 1) rest
  | _ -> list

let program_part typed = drop (List.length (Lazy.force basis_only)) typed

let basis_binder (closed : Infer.closed) ~structure name =
  let members = Env.find_structure closed.basis_environment [ structure ] in
  match Option.bind members (fun members -> Env.find members name) with
  | Some (Value { var; _ }) -> Some var
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None -> None

let basis_bindings =
  lazy (List.length (Eval.program (Lazy.force basis_only)).bindings)

let program_bindings bindings = drop (Lazy.force basis_bindings) bindings
