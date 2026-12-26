(* Kinds: see kinds.mli. *)

let max_files = 16

let release () =
  List.map
    (fun (path, text) ->
      match Kind.read ~path text with
      | Ok structure -> structure
      | Error reason -> Internal_error.unlocated ("refused: " ^ reason))
    Kinds_text.files

let same_identification structures =
  Kind.alike
    (fun { Kind.identification; _ } -> identification)
    (List.concat_map (fun { Kind.kinds; _ } -> kinds) structures)

let rec structures_of declarations =
  List.concat_map
    (fun { Ast.desc; _ } ->
      match desc with
      | Ast.Local { visible; hidden = _ } -> structures_of visible
      | Ast.Structure bindings ->
        List.map (fun { Ast.desc; _ } -> desc.Ast.structure_name) bindings
      | Val _ | Fun _ | Type _ | Datatype _ | Datatype_replication _
      | Open _ | Signature _ -> [])
    declarations

exception Refused of string

let with_product files =
  let refuse path reason =
    let path = Source_text.escaped_path (Source_text.path path) in
    raise (Refused (path ^ ": " ^ reason))
  in
  let release = release () in
  let owned_by owner names = 
    List.map (fun name -> (Kind.folded name, (owner, name))) names
  in
  let taken =
    owned_by "the Basis" (structures_of (Basis.declarations ()))
    @ owned_by "every app" [ Infer.services_structure ]
    @ owned_by "this smlmc's release"
        (List.map (fun { Kind.structure; _ } -> structure) release)
  in
  let add (taken, structures) (path, text) =
    match Kind.read ~path text with
    | Error reason -> raise (Refused reason)
    | Ok { structure; basis = true; _ } ->
      refuse path
        (Printf.sprintf
           "structure %s: the Basis stands behind none but the kinds of the \
            release: remove the key basis"
           structure)
    | Ok ({ structure; basis = false; _ } as declared) ->
      Option.iter
        (fun (owner, name) ->
          refuse path
            (Printf.sprintf "structure %s: %s has a structure %s" structure
               owner name))
        (List.assoc_opt (Kind.folded structure) taken);
      ( owned_by "another of the files" [ structure ] @ taken,
        declared :: structures )
  in
  match List.fold_left add (taken, release) files with
  | exception Refused reason -> Error reason
  | _, structures -> (
    match same_identification structures with
    | Some (a, b) ->
      Error
        (Printf.sprintf "the kinds %s and %s have one identification" a.name
           b.name)
    | None ->
      let compared a b = String.compare a.Kind.structure b.Kind.structure in
      Ok (List.sort compared structures))
