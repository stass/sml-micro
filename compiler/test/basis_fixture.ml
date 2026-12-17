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

let rec binders (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.filter_map
        (fun ({ pattern; _ } : Typed_tree.val_binding) ->
          match pattern.desc with
          | Pat_bind var -> Some var
          | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _
          | Pat_record _ | Pat_list _ | Pat_as _ ->
              None)
        bindings
  | Fun { functions; _ } ->
      List.map (fun (f : Typed_tree.function_binding) -> f.var) functions
  | Local { visible; _ } -> List.concat_map binders visible
  | Datatype _ | Abbreviation | Open -> []

let basis_binder typed name =
  let basis_part =
    List.filteri
      (fun index _ -> index < List.length (Lazy.force basis_only))
      typed
  in
  List.find_opt
    (fun var -> String.equal (Value_var.name var) name)
    (List.rev (List.concat_map binders basis_part))

let basis_bindings =
  lazy (List.length (Eval.program (Lazy.force basis_only)).bindings)

let program_bindings bindings = drop (Lazy.force basis_bindings) bindings
