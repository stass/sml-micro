type t = (string * Span.t) list

module Name_set = Set.Make (String)

(* The first occurrence of each name, in order. *)
let union parts =
  let _, kept =
    List.fold_left
      (fun (seen, kept) (name, span) ->
        if Name_set.mem name seen then (seen, kept)
        else (Name_set.add name seen, (name, span) :: kept))
      (Name_set.empty, []) (List.concat parts)
  in
  List.rev kept

(* The walks follow the syntax tree, whose depth Parse bounds; [union]
   runs once, on the whole list. *)

(* The occurrences of a type, each added to the list once whatever its
   depth: a signature's types are read again at each use of it. *)
let ty_occurrences ty =
  let rec add found (ty : Ast.ty) =
    match ty.desc with
    | Ty_var name -> (name, ty.span) :: found
    | Ty_con { args; con = _ } -> List.fold_left add found args
    | Ty_tuple tys -> List.fold_left add found tys
    | Ty_record fields ->
        List.fold_left
          (fun found ({ label = _; value } : Ast.ty Ast.field) ->
            add found value)
          found fields
    | Ty_arrow { domain; range } -> add (add found domain) range
    | Ty_local marked -> add found marked
  in
  List.rev (add [] ty)

let rec pat_occurrences (pat : Ast.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_name _ -> []
  | Pat_con { con = _; arg } | Pat_op_con { operator = _; arg } ->
      pat_occurrences arg
  | Pat_cons { head; tail } -> pat_occurrences head @ pat_occurrences tail
  | Pat_tuple pats | Pat_list pats -> List.concat_map pat_occurrences pats
  | Pat_record { fields; flexible = _ } ->
      List.concat_map
        (fun ({ label = _; value } : Ast.pat Ast.field) ->
          pat_occurrences value)
        fields
  | Pat_constraint { pat; ty } -> pat_occurrences pat @ ty_occurrences ty
  | Pat_as { alias = _; pat } -> pat_occurrences pat
  | Pat_bits _ -> []

(* A [let]'s declarations scope what they name (they guard it, in the
   sense of "unguarded", not a rule's guard), so only its body counts. *)
let rec exp_occurrences (exp : Ast.exp) =
  match exp.desc with
  | Literal _ | Name _ | Operator _ | Selector _ -> []
  | Tuple exps | Sequence exps | List exps ->
      List.concat_map exp_occurrences exps
  | Record fields ->
      List.concat_map
        (fun ({ label = _; value } : Ast.exp Ast.field) ->
          exp_occurrences value)
        fields
  | Let { decs = _; body } -> exp_occurrences body
  | Val_star { pattern; definition; rest } ->
      pat_occurrences pattern
      @ exp_occurrences definition
      @ exp_occurrences rest
  | Apply { func = left; arg = right }
  | Infix { operator = _; left; right }
  | Andalso { left; right }
  | Orelse { left; right }
  | While { condition = left; body = right } ->
      exp_occurrences left @ exp_occurrences right
  | Constraint { exp; ty } -> exp_occurrences exp @ ty_occurrences ty
  | If { condition; consequent; alternative } ->
      exp_occurrences condition
      @ exp_occurrences consequent
      @ exp_occurrences alternative
  | Case { subject; rules } ->
      exp_occurrences subject @ List.concat_map rule_occurrences rules
  | Fn rules -> List.concat_map rule_occurrences rules
  | Region { limit; body; _ } -> exp_occurrences limit @ exp_occurrences body
  | At { exp; _ } -> exp_occurrences exp
  | Parse { subject; on_done; on_need; on_bad; _ } ->
      exp_occurrences subject
      @ exp_occurrences on_done
      @ exp_occurrences on_need
      @ exp_occurrences on_bad
  | Bits segments ->
      List.concat_map
        (fun (segment : Ast.exp Ast.segment) ->
          match segment.term.desc with
          | Term_expression exp -> exp_occurrences exp
          | Term_name _ | Term_skip | Term_literal _ | Term_pin _ | Term_string ->
              [])
        segments

and rule_occurrences ({ pat; guard; body } : Ast.rule) =
  pat_occurrences pat
  @ Option.fold ~none:[] ~some:exp_occurrences guard
  @ exp_occurrences body

let ty ty = union [ ty_occurrences ty ]

let pat pat = union [ pat_occurrences pat ]

let exp exp = union [ exp_occurrences exp ]
