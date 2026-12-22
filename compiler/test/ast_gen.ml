(* Ast_gen: random syntax trees of the shapes the parser builds.

   The generator draws names from small pools that cover the lexical
   classes (alphanumeric, symbolic, a symbolic name that starts with "*",
   qualified names; an infix identifier is never a name, but an operator
   node), literals that cover each kind and
   the edges of the integer range, and nests constructs up to a fixed
   depth.  It keeps to the shapes of Ast's header: no one-element tuple, a
   sequence of two or more, a function of one or more clauses of one or
   more parameters.  Spans are all one fixed span, as Strip makes them.

   Entry point: [program].  Callers: test_syntax, fuzz_syntax. *)

module Gen = QCheck2.Gen

let origin = { Span.line = 0; column = 0 }

let file = Source_text.path "generated.sml"

let node desc : _ Ast.node =
  { desc; span = { file; start = origin; stop = origin } }

let alnum_names = [ "x"; "y'"; "f_1"; "SOME"; "nil" ]

let symbolic_names = [ "!"; "++"; "~"; "*!"; "<$>" ]

(* A name, which never spells an infix identifier (Ast.long_name). *)
let name_gen = Gen.oneof_list (alnum_names @ symbolic_names)

let unqualified_gen names =
  Gen.map (fun name -> { Ast.qualifiers = []; name }) (Gen.oneof_list names)

let long_name_gen =
  Gen.oneof
    [ Gen.map (fun name -> { Ast.qualifiers = []; name }) name_gen;
      Gen.map (fun name -> { Ast.qualifiers = [ "List" ]; name }) name_gen;
      Gen.return { Ast.qualifiers = [ "A"; "B" ]; name = "c" } ]

let infix_gen = Gen.oneof_list Infix.all

let tycon_gen =
  Gen.oneof
    [ unqualified_gen [ "int"; "t"; "list" ];
      Gen.return { Ast.qualifiers = [ "U32" ]; name = "t" } ]

let label_gen = Gen.oneof_list [ "a"; "b"; "1"; "2"; "10" ]

let tyvars_gen = Gen.oneof_list [ []; [ "a" ]; [ "a"; "b'" ] ]

let magnitude_gen =
  Gen.oneof
    [ Gen.oneof_list [ 0L; 1L; 255L; Int64.max_int; Int64.min_int; -1L ];
      Gen.map Int64.of_int Gen.nat ]

let text_gen =
  let code_point =
    Gen.oneof
      [ Gen.int_range 0 0x7F; Gen.int_range 0x80 0xD7FF;
        Gen.int_range 0xE000 0x10FFFF ]
  in
  let encode codes =
    let buffer = Buffer.create 16 in
    List.iter
      (fun code -> Buffer.add_utf_8_uchar buffer (Uchar.of_int code))
      codes;
    Buffer.contents buffer
  in
  Gen.map encode (Gen.list_size (Gen.int_range 0 6) code_point)

let literal_gen : Ast.literal Gen.t =
  Gen.oneof
    [ Gen.map2
        (fun negative magnitude -> Ast.Int { negative; magnitude })
        Gen.bool
        magnitude_gen;
      Gen.map (fun value -> Ast.Word value) magnitude_gen;
      Gen.map
        (fun text -> Ast.Real text)
        (Gen.oneof_list [ "1.5"; "~2.0"; "6.02E23"; "1E~9"; "0.0e0" ]);
      Gen.map (fun byte -> Ast.Char (Source_text.character byte)) Gen.char;
      Gen.map
        (fun text -> Ast.String (Option.get (Source_text.of_utf_8 text)))
        text_gen ]

(* Lists of up to [most] elements, and of [least] or more. *)
let list_gen ~least ~most gen = Gen.list_size (Gen.int_range least most) gen

let annotations_gen =
  list_gen ~least:0 ~most:2 (Gen.map node (Gen.oneof_list Annotation.all))

let fields_gen gen =
  list_gen ~least:0 ~most:3
    (Gen.map2 (fun label value -> { Ast.label; value }) label_gen gen)

(* A tuple has no one element. *)
let tuple_gen gen =
  Gen.oneof [ Gen.return []; list_gen ~least:2 ~most:3 gen ]

let rec ty_gen depth : Ast.ty Gen.t =
  let leaves =
    [ Gen.map (fun v -> node (Ast.Ty_var v)) (Gen.oneof_list [ "a"; "b'" ]);
      Gen.map (fun con -> node (Ast.Ty_con { args = []; con })) tycon_gen ]
  in
  if depth = 0 then Gen.oneof leaves
  else
    let inner = ty_gen (depth - 1) in
    Gen.oneof
      (leaves
      @ [ Gen.map2
            (fun args con -> node (Ast.Ty_con { args; con }))
            (list_gen ~least:1 ~most:3 inner)
            tycon_gen;
          Gen.map
            (fun ts -> node (Ast.Ty_tuple ts))
            (list_gen ~least:2 ~most:3 inner);
          Gen.map
            (fun fields -> node (Ast.Ty_record fields))
            (fields_gen inner);
          Gen.map2
            (fun domain range -> node (Ast.Ty_arrow { domain; range }))
            inner
            inner;
          Gen.map (fun marked -> node (Ast.Ty_local marked)) inner ])

let rec pat_gen depth : Ast.pat Gen.t =
  let leaves =
    [ Gen.return (node Ast.Pat_wildcard);
      Gen.map (fun l -> node (Ast.Pat_literal l)) literal_gen;
      Gen.map (fun n -> node (Ast.Pat_name n)) long_name_gen ]
  in
  if depth = 0 then Gen.oneof leaves
  else
    let inner = pat_gen (depth - 1) in
    Gen.oneof
      (leaves
      @ [ Gen.map2
            (fun con arg -> node (Ast.Pat_con { con; arg }))
            long_name_gen
            inner;
          Gen.map2
            (fun operator arg -> node (Ast.Pat_op_con { operator; arg }))
            infix_gen
            inner;
          Gen.map2
            (fun head tail -> node (Ast.Pat_cons { head; tail }))
            inner
            inner;
          Gen.map (fun ps -> node (Ast.Pat_tuple ps)) (tuple_gen inner);
          Gen.map
            (fun ps -> node (Ast.Pat_list ps))
            (list_gen ~least:0 ~most:3 inner);
          Gen.map2
            (fun fields flexible -> node (Ast.Pat_record { fields; flexible }))
            (fields_gen inner)
            Gen.bool;
          Gen.map2
            (fun pat ty -> node (Ast.Pat_constraint { pat; ty }))
            inner
            (ty_gen 1);
          Gen.map2
            (fun alias pat -> node (Ast.Pat_as { alias; pat }))
            name_gen
            inner ])

let rule_gen pat exp =
  Gen.map3
    (fun pat guard body -> { Ast.pat; guard; body })
    pat (Gen.option exp) exp

let type_binding_gen =
  Gen.map3
    (fun type_params type_name abbreviation ->
      node { Ast.type_params; type_name; abbreviation })
    tyvars_gen
    (Gen.oneof_list [ "t"; "u" ])
    (ty_gen 2)

let constructor_gen =
  Gen.map2
    (fun constructor_name argument ->
      node { Ast.constructor_name; argument })
    (Gen.oneof_list [ "A"; "B"; "++" ])
    (Gen.option (ty_gen 1))

let datatype_binding_gen =
  Gen.map3
    (fun datatype_params datatype_name constructors ->
      node { Ast.datatype_params; datatype_name; constructors })
    tyvars_gen
    (Gen.oneof_list [ "t"; "u" ])
    (list_gen ~least:1 ~most:3 constructor_gen)

let rec exp_gen depth : Ast.exp Gen.t =
  let leaves =
    [ Gen.map (fun l -> node (Ast.Literal l)) literal_gen;
      Gen.map (fun n -> node (Ast.Name n)) long_name_gen;
      Gen.map (fun o -> node (Ast.Operator o)) infix_gen;
      Gen.map (fun l -> node (Ast.Selector l)) label_gen ]
  in
  if depth = 0 then Gen.oneof leaves
  else
    let inner = exp_gen (depth - 1) in
    let pair make = Gen.map2 make inner inner in
    let rules = list_gen ~least:1 ~most:3 (rule_gen (pat_gen 2) inner) in
    Gen.oneof
      (leaves
      @ [ Gen.map (fun es -> node (Ast.Tuple es)) (tuple_gen inner);
          Gen.map
            (fun es -> node (Ast.Sequence es))
            (list_gen ~least:2 ~most:3 inner);
          Gen.map
            (fun es -> node (Ast.List es))
            (list_gen ~least:0 ~most:3 inner);
          Gen.map (fun fields -> node (Ast.Record fields)) (fields_gen inner);
          Gen.map2
            (fun decs body -> node (Ast.Let { decs; body }))
            (list_gen ~least:0 ~most:2 (dec_gen (depth - 1)))
            inner;
          Gen.map3
            (fun pattern definition rest ->
              node (Ast.Val_star { pattern; definition; rest }))
            (pat_gen 2)
            inner
            inner;
          pair (fun func arg -> node (Ast.Apply { func; arg }));
          Gen.map3
            (fun operator left right ->
              node (Ast.Infix { operator; left; right }))
            infix_gen
            inner
            inner;
          Gen.map2
            (fun exp ty -> node (Ast.Constraint { exp; ty }))
            inner
            (ty_gen 1);
          pair (fun left right -> node (Ast.Andalso { left; right }));
          pair (fun left right -> node (Ast.Orelse { left; right }));
          Gen.map3
            (fun condition consequent alternative ->
              node (Ast.If { condition; consequent; alternative }))
            inner
            inner
            inner;
          pair (fun condition body -> node (Ast.While { condition; body }));
          Gen.map2
            (fun subject rules -> node (Ast.Case { subject; rules }))
            inner
            rules;
          Gen.map (fun rules -> node (Ast.Fn rules)) rules ])

and dec_gen depth : Ast.dec Gen.t =
  let exp = exp_gen depth in
  let val_binding =
    Gen.map2
      (fun pattern definition -> { Ast.pattern; definition })
      (pat_gen 2)
      exp
  in
  let clause =
    Gen.map4
      (fun fun_name params (result_ty, clause_guard) clause_body ->
        node { Ast.fun_name; params; result_ty; clause_guard; clause_body })
      name_gen
      (list_gen ~least:1 ~most:3 (pat_gen 1))
      (Gen.pair (Gen.option (ty_gen 1)) (Gen.option exp))
      exp
  in
  let leaves =
    [ Gen.map3
        (fun tyvars recursive bindings ->
          node (Ast.Val { tyvars; recursive; bindings }))
        tyvars_gen
        Gen.bool
        (list_gen ~least:1 ~most:2 val_binding);
      Gen.map3
        (fun annotations tyvars functions ->
          node (Ast.Fun { annotations; tyvars; functions }))
        annotations_gen
        tyvars_gen
        (list_gen ~least:1 ~most:2 (list_gen ~least:1 ~most:3 clause));
      Gen.map
        (fun bindings -> node (Ast.Type bindings))
        (list_gen ~least:1 ~most:2 type_binding_gen);
      Gen.map2
        (fun datatypes withtypes ->
          node (Ast.Datatype { datatypes; withtypes }))
        (list_gen ~least:1 ~most:2 datatype_binding_gen)
        (list_gen ~least:0 ~most:1 type_binding_gen);
      Gen.map2
        (fun replica original ->
          node (Ast.Datatype_replication { replica; original = node original }))
        (Gen.oneof_list [ "t"; "u" ])
        tycon_gen ]
  in
  if depth = 0 then Gen.oneof leaves
  else
    let inner = list_gen ~least:0 ~most:2 (dec_gen (depth - 1)) in
    Gen.oneof
      (leaves
      @ [ Gen.map2
            (fun hidden visible -> node (Ast.Local { hidden; visible }))
            inner
            inner ])

let program = list_gen ~least:0 ~most:3 (dec_gen 3)
