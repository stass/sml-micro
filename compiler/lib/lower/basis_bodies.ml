(* Each primitive that has a body, with its binder; none where the
   Basis declares no function of the body's name. *)
type t = (Primitive.t * Value_var.t option) list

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

(* The type scheme of [primitive], which has a body: an operator that has
   one compares two texts. *)
let scheme : Primitive.t -> Types.scheme = function
  | Named named -> Initial.primitive_scheme named
  | Overloaded _ -> Initial.text_comparison_scheme
  | Service _ -> Internal_error.unlocated "a service, which has no body"

(* The body of [primitive] among the functions [declared]: none if no [fun]
   is named [name]; the internal error if two are, or if the one there
   has a type scheme other than the primitive's. *)
let resolve_one declared primitive name =
  let refuse what =
    Internal_error.unlocated
      (Printf.sprintf "the Basis's body %s of the primitive %s %s" name
         (Primitive.spelling primitive) what)
  in
  match
    List.filter
      (fun ((binding : Typed_tree.function_binding), _) ->
        Value_var.name binding.var = name)
      declared
  with
  | [] -> (primitive, None)
  | _ :: _ :: _ -> refuse "is declared more than once"
  | [ (binding, variables) ] ->
      if not (same_scheme (scheme primitive) ~variables binding.function_ty)
      then refuse "has a type scheme other than the primitive's";
      (primitive, Some binding.var)

let resolve basis =
  let declared = List.concat_map functions basis in
  List.filter_map
    (fun primitive ->
      match Primitive_lowering.form primitive with
      | Body name -> Some (resolve_one declared primitive name)
      | Operation _ | Unit_equality _ | Constructor_equality _
      | Address_equality _ | Integer_operation _ | Negate _ | Absolute _
      | Complement _ | Convert _
      | Convert_option _ | Fault _ | Float_sign _ | Deref | Assign | New_array
      | New_array_in | Try_new_array_in | Element_read | Element_write | Object_length | New_zeroed_array
      | New_zeroed_array_in
      | Freeze | Same_leaves | Same_place | View_length _ | View_read _ | View_slice _ | Bit_read
      | Append_views | Bytes_limit
      | Bytes_reserve | Bytes_reserve_in | Bytes_copy | Bytes_put _ | Bytes_seal | Bytes_seal_in
      | Send | Receive _ | Instant_after | Sleep | Device_operation _ | Device_watch | Timer _
      | Cancel | Expect | Reply | Own_address | Service_address | Service_number _ ->
          None)
    (List.map (fun named : Primitive.t -> Named named) Primitive.all
    @ Primitive.text_comparisons)

let body t primitive =
  match List.assoc_opt primitive t with
  | None -> None
  | Some (Some body) -> Some body
  | Some None ->
      Internal_error.unlocated
        (Printf.sprintf "the primitive %s has no body in the Basis"
           (Primitive.spelling primitive))
