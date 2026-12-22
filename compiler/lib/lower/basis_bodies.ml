(* Each primitive that has a body, with its binder; none where the
   Basis declares no function of the body's name. *)
type t = (Primitive.named * Value_var.t option) list

(* Every function the Basis's source declares, with the variables its
   group quantifies. *)
let rec functions (dec : Typed_tree.dec) =
  match dec.desc with
  | Fun { functions; generalized } ->
      List.map (fun (binding : Typed_tree.function_binding) -> (binding, generalized)) functions
  | Val _ | Datatype _ -> []
  | Local { hidden; visible } -> List.concat_map functions (hidden @ visible)

(* Whether [found], quantifying [variables], is [scheme] with its
   variables renamed: the two types have one shape, and the variables
   correspond one to one, each a quantified one of its own scheme. *)
let same_scheme (scheme : Types.scheme) ~variables found =
  let quantified_in vars v = List.exists (Types.same_variable v) vars in
  let pairs = ref [] in
  let same_variables v w =
    quantified_in scheme.quantified v
    && quantified_in variables w
    &&
    match List.find_opt (fun (v', _) -> Types.same_variable v v') !pairs with
    | Some (_, w') -> Types.same_variable w w'
    | None ->
        (not (List.exists (fun (_, w') -> Types.same_variable w w') !pairs))
        &&
        (pairs := (v, w) :: !pairs;
         true)
  in
  let rec same a b =
    match (Types.revealed_view a, Types.revealed_view b) with
    | Variable v, Variable w -> same_variables v w
    | Constructed a, Constructed b ->
        Types.same_tycon a.tycon b.tycon && all a.args b.args
    | Function a, Function b -> same a.domain b.domain && same a.range b.range
    | Tuple a, Tuple b -> all a b
    | Record a, Record b ->
        List.length a = List.length b
        && List.for_all2
             (fun (x : Types.field) (y : Types.field) ->
               x.label = y.label && same x.field_ty y.field_ty)
             a b
    | (Variable _ | Constructed _ | Function _ | Tuple _ | Record _), _ -> false
  and all a b = List.length a = List.length b && List.for_all2 same a b in
  List.length scheme.quantified = List.length variables && same scheme.body found

(* The body of [named] among the functions [declared]: none if no [fun]
   is named [name]; the internal error if two are, or if the one there
   has a type scheme other than the primitive's. *)
let resolve_one declared named name =
  let refuse what =
    Internal_error.unlocated
      (Printf.sprintf "the Basis's body %s of the primitive %s %s" name
         (Primitive.name named) what)
  in
  match
    List.filter
      (fun ((binding : Typed_tree.function_binding), _) ->
        Value_var.name binding.var = name)
      declared
  with
  | [] -> (named, None)
  | _ :: _ :: _ -> refuse "is declared more than once"
  | [ (binding, variables) ] ->
      if not (same_scheme (Initial.primitive_scheme named) ~variables binding.function_ty)
      then refuse "has a type scheme other than the primitive's";
      (named, Some binding.var)

let resolve basis =
  let declared = List.concat_map functions basis in
  List.filter_map
    (fun named ->
      match Primitive_lowering.form (Named named) with
      | Body name -> Some (resolve_one declared named name)
      | Operation _ | Unit_equality _ | Constructor_equality _
      | Integer_operation _ | Negate _ | Absolute _ | Complement _ | Convert _
      | Convert_option _ | Fault _ | Float_sign _ | Deref | Assign | New_array
      | New_array_in | Try_new_array_in | Element_read | Element_write | Object_length | New_zeroed_array
      | New_zeroed_array_in
      | Freeze | Same_view | View_length | View_read _ | View_slice ->
          None)
    Primitive.all

let body t (primitive : Primitive.t) =
  match primitive with
  | Named named -> (
      match List.assoc_opt named t with
      | None -> None
      | Some (Some body) -> Some body
      | Some None ->
          Internal_error.unlocated
            (Printf.sprintf "the primitive %s has no body in the Basis"
               (Primitive.name named)))
  | Overloaded _ -> None
