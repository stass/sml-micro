(* Program_gen: random well-typed first-order programs over integers and,
   on request, floats.

   The generator is type directed: it fixes the type of each expression
   first, then draws a form of that type, reading the variables,
   functions and datatypes in scope from its context [cx].  So every
   program it answers is well typed by construction, and it knows the
   type of each top-level binder.  It writes syntax trees, which Pretty
   prints, rather than typed trees: the syntax tree is what the compiler
   reads, so the tests can check that Infer gives each binder the
   intended type and that Match_check accepts every match.

   A program declares a few datatypes (enums, and constructors carrying
   integers, booleans, tuples or earlier datatypes; none recursive), then
   a few functions and values in any order, and ends with a value.  The
   expressions are literals of every integer width (their edges too),
   variables, arithmetic that may overflow or divide by zero, ordering
   and equality, [andalso], [orelse], [if], [let] (of a value, a tuple
   taken apart, or a local function), [case], tuples, constructors,
   calls and type constraints.  With [~floats:true] the types include
   [real] and [f32] as well: float literals (zeros of both signs, the
   largest and least values of each format and small decimals),
   arithmetic, [~], [abs] and ordering over them, and a float matched by a
   catch-all only, as a float literal pattern is refused (design 4).
   Without it the generator draws exactly as it would with no float in
   it, so the lowering tests, which floats do not reach yet, see the same
   programs.

   Four rules keep the programs well typed and finite:
   - A literal of a type other than [int] carries a constraint naming its
     type, since a literal nothing else fixes defaults to [int], unless
     its context fixes the type ([cx.typed_by_context]): then the
     constraint is left out at random, so unification types it.
   - The rules of a [case] are a cover of the subject's type
     ([cover_gen]): every value matches a rule, and every rule matches a
     value no earlier rule matches, so the match check accepts them.  A
     rule, and a function's one clause, may follow a guarded copy of
     itself with a body of its own: the match check reads a guarded rule
     as able to fail, so the cover stays exhaustive and nothing in it
     becomes redundant.
   - A function recurses only in one shape, [if n <= 0 then base else
     let val r = f (n - 1, args) in step end], where [base], [args] and
     [step] cannot call [f], and every other call passes a fuel literal
     from 0 to 3: a call runs its body at most four times.
   - No binder shadows another: a binder made at depth [d] of the walk is
     named after [d], which only decreases going inward, so the variables
     in scope at a point all have distinct names.  Top-level functions'
     binders are named after [top_level], above any depth a body starts
     at.  [add_values] hides an earlier binding of a name all the same.

   A function's call runs at most four times its body, but the cost
   multiplies along chains of calls and has no stated bound yet (tracker
   [generated_program_cost_bound]).

   Entry points: [generate], [program].  Callers: test_program_gen, and
   the lowering tests through [program]. *)

module Gen = QCheck2.Gen

let ( let* ) = Gen.( let* )

let ( let+ ) = Gen.( let+ )

let ( and+ ) = Gen.( and+ )

type ty =
  | Integer of Types.integer
  | Float of Types.float_format
  | Bool
  | Tuple of ty list
  | Data of datatype

and datatype = { datatype_name : string; constructors : constructor list }

and constructor = { constructor_name : string; argument : ty option }

type binder_ty =
  | Value_ty of ty
  | Function_ty of { params : ty list; result : ty }

type binder = { binder_name : string; binder_ty : binder_ty }

type t = { program : Ast.program; binders : binder list }

(* A function in scope.  A [fueled] function takes a fuel parameter of
   type [int] before [params]. *)
type signature = {
  function_name : string;
  params : ty list;
  result : ty;
  fueled : bool;
}

(* What is in scope where an expression is generated, and whether its
   context fixes its type: an annotation, a parameter or a constructor
   it is the argument of, or such a context of an enclosing [if], [case],
   [let] body, tuple or arithmetic.  There a literal needs no constraint. *)
type cx = {
  values : (string * ty) list;
  functions : signature list;
  datatypes : datatype list;
  typed_by_context : bool;
  floats : bool;  (** whether a float type may be drawn *)
}

(* Syntax *)

let origin = { Span.line = 0; column = 0 }

let file = Source_text.path "generated.sml"

let node desc : _ Ast.node =
  { desc; span = { file; start = origin; stop = origin } }

let long_name name = { Ast.qualifiers = []; name }

let name_exp name = node (Ast.Name (long_name name))

let name_pat name = node (Ast.Pat_name (long_name name))

let bool_name value = if value then "true" else "false"

let int_literal value =
  node (Ast.Literal (Int { negative = false; magnitude = Int64.of_int value }))

let infix operator left right = node (Ast.Infix { operator; left; right })

let tuple_exp = function [ single ] -> single | exps -> node (Ast.Tuple exps)

let apply function_name arguments =
  node (Ast.Apply { func = name_exp function_name; arg = tuple_exp arguments })

let val_dec pattern definition =
  node
    (Ast.Val
       { tyvars = [];
         recursive = false;
         bindings = [ { pattern; definition } ] })

(* Binder names, after the depth of the construct that binds them. *)
let binder_name level index = Printf.sprintf "x%d_%d" level index

let fuel_name level = Printf.sprintf "n%d" level

let step_name level = Printf.sprintf "r%d" level

(* The depth given to top-level functions' binders, above any depth an
   expression starts at. *)
let top_level = 9

(* Types *)

let integers = [ Types.I8; I16; I32; I64; U8; U16; U32; U64 ]

(* Every name of an integer type in the initial environment. *)
let integer_type_names : Types.integer -> string list = function
  | I8 -> [ "i8" ]
  | I16 -> [ "i16" ]
  | I32 -> [ "int"; "i32" ]
  | I64 -> [ "i64" ]
  | U8 -> [ "u8"; "byte" ]
  | U16 -> [ "u16" ]
  | U32 -> [ "u32"; "word" ]
  | U64 -> [ "u64" ]

let named_ty name = node (Ast.Ty_con { args = []; con = long_name name })

(* The type written in source, choosing among the names of an integer
   type. *)
let rec ast_ty_gen : ty -> Ast.ty Gen.t = function
  | Integer integer ->
      Gen.map named_ty (Gen.oneof_list (integer_type_names integer))
  | Float F64 -> Gen.map named_ty (Gen.oneof_list [ "real"; "f64" ])
  | Float F32 -> Gen.return (named_ty "f32")
  | Bool -> Gen.return (named_ty "bool")
  | Tuple components ->
      Gen.map
        (fun tys -> node (Ast.Ty_tuple tys))
        (Gen.flatten_list (List.map ast_ty_gen components))
  | Data datatype -> Gen.return (named_ty datatype.datatype_name)

let float_formats = [ Types.F64; F32 ]

(* A type of [depth] levels of tuples at most; a float format only when
   [floats]. *)
let rec ty_gen ~floats datatypes depth =
  let scalars =
    [ (4, Gen.map (fun integer -> Integer integer) (Gen.oneof_list integers));
      (2, Gen.return Bool) ]
    @
    if floats then
      [ (2, Gen.map (fun format -> Float format) (Gen.oneof_list float_formats))
      ]
    else []
  in
  let data =
    match datatypes with
    | [] -> []
    | _ :: _ ->
        [ ( 2,
            Gen.map
              (fun datatype -> Data datatype)
              (Gen.oneof_list datatypes) ) ]
  in
  let tuples =
    if depth <= 0 then []
    else
      [ ( 1,
          Gen.map
            (fun components -> Tuple components)
            (Gen.list_size
               (Gen.int_range 2 3)
               (ty_gen ~floats datatypes (depth - 1)))
        ) ]
  in
  Gen.oneof_weighted (scalars @ data @ tuples)

let is_enum datatype =
  List.for_all
    (fun { argument; _ } -> Option.is_none argument)
    datatype.constructors

(* The types [=] applies to (design 4): integers, [bool] and enums. *)
let equality_types datatypes =
  List.map (fun integer -> Integer integer) integers
  @ [ Bool ]
  @ List.filter_map
      (fun datatype -> if is_enum datatype then Some (Data datatype) else None)
      datatypes

(* The types ordering applies to: integers, and floats when [cx.floats]. *)
let ordered_types cx =
  List.map (fun integer -> Integer integer) integers
  @
  if cx.floats then List.map (fun format -> Float format) float_formats
  else []

(* Literals *)

(* A magnitude from [smallest] to [limit], both read unsigned: the edges,
   and small numbers.  Every limit of an integer type is 127 or more, so
   the small numbers, up to 100, are within it. *)
let magnitude_gen ~smallest limit =
  Gen.oneof
    [ Gen.oneof_list [ smallest; 1L; 2L; limit; Int64.sub limit 1L ];
      Gen.map Int64.of_int (Gen.int_range 3 100) ]

(* A literal in the range of [integer].  A negative one has a magnitude of
   one or more, so each value has one spelling. *)
let literal_gen integer : Ast.literal Gen.t =
  let { Types.negative_limit; positive_limit } = Types.integer_range integer in
  let positive =
    Gen.map
      (fun magnitude -> Ast.Int { negative = false; magnitude })
      (magnitude_gen ~smallest:0L positive_limit)
  in
  let negative =
    Gen.map
      (fun magnitude -> Ast.Int { negative = true; magnitude })
      (magnitude_gen ~smallest:1L negative_limit)
  in
  if Int64.equal negative_limit 0L then positive
  else Gen.oneof [ positive; negative ]

(* A float literal of [format]: a zero of either sign, the largest and
   least values, or a small decimal.  None rounds to an infinity, which
   typing refuses. *)
let float_literal_gen (format : Types.float_format) =
  let edges =
    match format with
    | F64 ->
        [ "0.0"; "~0.0"; "1.0"; "~1.5"; "0.1"; "1.7976931348623157E308";
          "~2.2250738585072014E~308"; "4.9E~324"; "1E300" ]
    | F32 ->
        [ "0.0"; "~0.0"; "1.0"; "~1.5"; "0.1"; "3.4028235E38";
          "~1.17549435E~38"; "1E~45"; "16777217.0" ]
  in
  let+ text =
    Gen.oneof
      [ Gen.oneof_list edges;
        (let+ whole = Gen.int_range 0 99 and+ tenths = Gen.int_range 0 9 in
         Printf.sprintf "%d.%d" whole tenths) ]
  in
  Ast.Real text

let constrained exp ty =
  Gen.map (fun ty -> node (Ast.Constraint { exp; ty })) (ast_ty_gen ty)

(* A literal, with a constraint where nothing else would fix its type:
   unless its context fixes it or its type is [int], the default. *)
let literal_exp_gen ~typed_by_context integer =
  let* literal = literal_gen integer in
  let exp = node (Ast.Literal literal) in
  let optional =
    Gen.oneof [ Gen.return exp; constrained exp (Integer integer) ]
  in
  match integer with
  | Types.I32 -> optional
  | I8 | I16 | I64 | U8 | U16 | U32 | U64 ->
      if typed_by_context then optional else constrained exp (Integer integer)

(* A float literal, with a constraint where nothing else would fix its
   type: unless its context fixes it or its type is [real], the
   default. *)
let float_literal_exp_gen ~typed_by_context format =
  let* literal = float_literal_gen format in
  let exp = node (Ast.Literal literal) in
  let optional = Gen.oneof [ Gen.return exp; constrained exp (Float format) ] in
  match format with
  | Types.F64 -> optional
  | F32 -> if typed_by_context then optional else constrained exp (Float format)

(* Patterns *)

(* A pattern before its binders are named. *)
type pattern =
  | Binder of ty
  | Wildcard
  | Literal_pattern of Ast.literal
  | Bool_pattern of bool
  | Constructor_pattern of constructor * pattern option
  | Tuple_pattern of pattern list

(* [pattern] as syntax, its binders named [level] and numbered left to
   right after the [bound] ones; and the bindings, newest first. *)
let rec ast_pattern level bound pattern : Ast.pat * (string * ty) list =
  match pattern with
  | Binder ty ->
      let name = binder_name level (List.length bound) in
      (name_pat name, (name, ty) :: bound)
  | Wildcard -> (node Ast.Pat_wildcard, bound)
  | Literal_pattern literal -> (node (Ast.Pat_literal literal), bound)
  | Bool_pattern value -> (name_pat (bool_name value), bound)
  | Constructor_pattern ({ constructor_name; _ }, None) ->
      (name_pat constructor_name, bound)
  | Constructor_pattern ({ constructor_name; _ }, Some arg) ->
      let arg, bound = ast_pattern level bound arg in
      (node (Ast.Pat_con { con = long_name constructor_name; arg }), bound)
  | Tuple_pattern components ->
      let reversed, bound =
        List.fold_left
          (fun (pats, bound) component ->
            let pat, bound = ast_pattern level bound component in
            (pat :: pats, bound))
          ([], bound)
          components
      in
      (node (Ast.Pat_tuple (List.rev reversed)), bound)

let catch_all_gen ty = Gen.oneof_list [ Binder ty; Wildcard ]

(* Every way to pick one pattern from each list, in order. *)
let rec product = function
  | [] -> [ [] ]
  | choices :: rest ->
      let tails = product rest in
      List.concat_map
        (fun choice -> List.map (fun tail -> choice :: tail) tails)
        choices

(* A cover of [ty]: patterns that together match every value of [ty],
   each matching a value no earlier one matches.  [depth] bounds how deep
   the patterns refine. *)
let rec cover_gen depth ty =
  let irrefutable = Gen.map (fun pattern -> [ pattern ]) (catch_all_gen ty) in
  if depth <= 0 then irrefutable
  else Gen.oneof [ irrefutable; refined_cover_gen (depth - 1) ty ]

and refined_cover_gen depth = function
  | Integer integer as ty ->
      (* Distinct literals, then a catch-all: no integer type has as few
         values as eight.  Up to eight, so that a switch's search splits
         its keys (design 8, "A switch by comparisons searches its
         keys"). *)
      let+ literals = Gen.list_size (Gen.int_range 1 8) (literal_gen integer)
      and+ last = catch_all_gen ty in
      List.map
        (fun literal -> Literal_pattern literal)
        (List.sort_uniq compare literals)
      @ [ last ]
  | Float _ as ty ->
      (* A float literal pattern is refused (design 4), so only a
         catch-all covers a float. *)
      Gen.map (fun pattern -> [ pattern ]) (catch_all_gen ty)
  | Bool as ty ->
      Gen.oneof
        [ Gen.map
            (List.map (fun value -> Bool_pattern value))
            (Gen.shuffle_list [ true; false ]);
          (let+ value = Gen.bool and+ last = catch_all_gen ty in
           [ Bool_pattern value; last ]) ]
  | Tuple components ->
      (* One component refined, the others caught whole. *)
      let* refined = Gen.int_range 0 (List.length components - 1) in
      let+ choices =
        Gen.flatten_list
          (List.mapi
             (fun index component ->
               if index = refined then cover_gen depth component
               else
                 Gen.map (fun pattern -> [ pattern ]) (catch_all_gen component))
             components)
      in
      List.map (fun row -> Tuple_pattern row) (product choices)
  | Data datatype as ty ->
      (* Some constructors in any order, each covered, then a catch-all
         unless they are all. *)
      let* shuffled = Gen.shuffle_list datatype.constructors in
      let count = List.length shuffled in
      let* kept = Gen.int_range 1 count in
      let* covers =
        Gen.flatten_list
          (List.map
             (constructor_cover_gen depth)
             (List.filteri (fun index _ -> index < kept) shuffled))
      in
      if kept = count then Gen.return (List.concat covers)
      else
        Gen.map
          (fun last -> List.concat covers @ [ last ])
          (catch_all_gen ty)

and constructor_cover_gen depth constructor =
  match constructor.argument with
  | None -> Gen.return [ Constructor_pattern (constructor, None) ]
  | Some argument ->
      Gen.map
        (List.map (fun pattern ->
             Constructor_pattern (constructor, Some pattern)))
        (cover_gen depth argument)

(* Expressions *)

(* [cx] with [bindings] in scope.  Binder names never repeat along a path
   (header), but a binding still hides any earlier one of its name, so
   [leaf_gen] could not read a variable at the type of another. *)
let add_values cx bindings =
  let hidden (name, _) = List.mem_assoc name bindings in
  let kept = List.filter (fun binding -> not (hidden binding)) cx.values in
  { cx with values = bindings @ kept }

let fixed cx = { cx with typed_by_context = true }

let unfixed cx = { cx with typed_by_context = false }

(* The parameters as one pattern, each with its type: a tuple of them, or
   the one alone. *)
let parameter_pattern_gen parameters =
  let+ pats =
    Gen.flatten_list
      (List.map
         (fun (name, ty) ->
           Gen.map
             (fun ty -> node (Ast.Pat_constraint { pat = name_pat name; ty }))
             (ast_ty_gen ty))
         parameters)
  in
  match pats with [ single ] -> single | _ -> node (Ast.Pat_tuple pats)

(* The forms an expression can take, whatever its type or for its type.
   Choosing the form first builds only the generator of the form
   chosen. *)
type form =
  | Leaf
  | If
  | Let
  | Case
  | Constrained
  | Call of signature
  | Arithmetic
  | Sign  (** [~] or [abs] on a float *)
  | Comparison
  | Equality
  | Andalso
  | Orelse
  | Tuple_form of ty list
  | Construction of datatype

let shaped_forms = function
  | Integer _ -> [ (5, Arithmetic) ]
  | Float _ -> [ (5, Arithmetic); (1, Sign) ]
  | Bool -> [ (3, Comparison); (2, Equality); (1, Andalso); (1, Orelse) ]
  | Tuple components -> [ (2, Tuple_form components) ]
  | Data datatype -> [ (2, Construction datatype) ]

let forms cx ty =
  let calls =
    List.filter_map
      (fun signature ->
        if signature.result = ty then Some (2, Call signature) else None)
      cx.functions
  in
  [ (2, Leaf); (2, If); (2, Let); (2, Case); (1, Constrained) ]
  @ calls
  @ shaped_forms ty

(* What a [let] declares. *)
type let_kind = Let_value | Let_tuple | Let_function

let arithmetic_operators = [ Infix.Plus; Minus; Times; Div; Mod ]

let float_operators = [ Infix.Plus; Minus; Times; Divide ]

let comparison_operators = [ Infix.Less; Greater; Less_equal; Greater_equal ]

let construct_gen argument_gen constructor =
  match constructor.argument with
  | None -> Gen.return (name_exp constructor.constructor_name)
  | Some argument ->
      Gen.map
        (fun arg -> apply constructor.constructor_name [ arg ])
        (argument_gen argument)

(* A variable or a constant. *)
let rec leaf_gen cx ty =
  let variables =
    List.filter_map
      (fun (name, value_ty) -> if value_ty = ty then Some name else None)
      cx.values
  in
  match variables with
  | [] -> constant_gen cx ty
  | _ :: _ ->
      Gen.oneof_weighted
        [ (3, Gen.map name_exp (Gen.oneof_list variables));
          (2, constant_gen cx ty) ]

and constant_gen cx = function
  | Integer integer ->
      literal_exp_gen ~typed_by_context:cx.typed_by_context integer
  | Float format ->
      float_literal_exp_gen ~typed_by_context:cx.typed_by_context format
  | Bool -> Gen.map (fun value -> name_exp (bool_name value)) Gen.bool
  | Tuple components ->
      Gen.map tuple_exp (Gen.flatten_list (List.map (leaf_gen cx) components))
  | Data datatype ->
      let* constructor = Gen.oneof_list datatype.constructors in
      construct_gen (leaf_gen (fixed cx)) constructor

(* An expression of type [ty], nested [depth] levels at most. *)
let rec exp_gen cx depth ty : Ast.exp Gen.t =
  if depth <= 0 then leaf_gen cx ty
  else
    let* form = Gen.oneof_list_weighted (forms cx ty) in
    form_gen cx depth ty form

and form_gen cx depth ty form =
  let inner = exp_gen cx (depth - 1) in
  match form with
  | Leaf -> leaf_gen cx ty
  | If ->
      let+ condition = inner Bool
      and+ consequent = inner ty
      and+ alternative = inner ty in
      node (Ast.If { condition; consequent; alternative })
  | Let -> let_gen cx depth ty
  | Case -> case_gen cx depth ty
  | Constrained ->
      let* exp = exp_gen (fixed cx) (depth - 1) ty in
      constrained exp ty
  | Call signature -> call_gen cx depth signature
  | Arithmetic ->
      let operators =
        match ty with
        | Float _ -> float_operators
        | Integer _ | Bool | Tuple _ | Data _ -> arithmetic_operators
      in
      let+ operator = Gen.oneof_list operators
      and+ left = inner ty
      and+ right = inner ty in
      infix operator left right
  | Sign ->
      let+ name = Gen.oneof_list [ "~"; "abs" ] and+ operand = inner ty in
      apply name [ operand ]
  | Comparison ->
      let operand = exp_gen (unfixed cx) (depth - 1) in
      let* operand_ty = Gen.oneof_list (ordered_types cx) in
      let+ operator = Gen.oneof_list comparison_operators
      and+ left = operand operand_ty
      and+ right = operand operand_ty in
      infix operator left right
  | Equality ->
      let operand = exp_gen (unfixed cx) (depth - 1) in
      let* operand_ty = Gen.oneof_list (equality_types cx.datatypes) in
      let+ operator = Gen.oneof_list [ Infix.Equal; Not_equal ]
      and+ left = operand operand_ty
      and+ right = operand operand_ty in
      infix operator left right
  | Andalso ->
      let+ left = inner Bool and+ right = inner Bool in
      node (Ast.Andalso { left; right })
  | Orelse ->
      let+ left = inner Bool and+ right = inner Bool in
      node (Ast.Orelse { left; right })
  | Tuple_form components ->
      Gen.map tuple_exp (Gen.flatten_list (List.map inner components))
  | Construction datatype ->
      let* constructor = Gen.oneof_list datatype.constructors in
      construct_gen (exp_gen (fixed cx) (depth - 1)) constructor

and let_gen cx depth ty =
  let* dec, body_cx = let_dec_gen cx depth in
  let+ body = exp_gen body_cx (depth - 1) ty in
  node (Ast.Let { decs = [ dec ]; body })

(* A declaration of a [let] and what is in scope after it: a value, a
   tuple taken apart, or a local function. *)
and let_dec_gen cx depth =
  let* kind =
    Gen.oneof_list_weighted
      [ (3, Let_value); (1, Let_tuple); (1, Let_function) ]
  in
  match kind with
  | Let_value ->
      let* ty = ty_gen ~floats:cx.floats cx.datatypes 1 in
      let+ definition = exp_gen (unfixed cx) (depth - 1) ty in
      let name = binder_name depth 0 in
      (val_dec (name_pat name) definition, add_values cx [ (name, ty) ])
  | Let_tuple ->
      let* components =
        Gen.list_size
          (Gen.int_range 2 3)
          (ty_gen ~floats:cx.floats cx.datatypes 0)
      in
      let* pattern =
        Gen.map (fun row -> Tuple_pattern row)
          (Gen.flatten_list (List.map catch_all_gen components))
      in
      let+ definition = exp_gen (unfixed cx) (depth - 1) (Tuple components) in
      let pat, bindings = ast_pattern depth [] pattern in
      (val_dec pat definition, add_values cx bindings)
  | Let_function ->
      let+ dec, signature =
        function_gen cx
          ~function_name:(Printf.sprintf "g%d" depth)
          ~level:depth (depth - 1)
      in
      (dec, { cx with functions = signature :: cx.functions })

and case_gen cx depth ty =
  let* subject_ty = ty_gen ~floats:cx.floats cx.datatypes 1 in
  let* subject = exp_gen (unfixed cx) (depth - 1) subject_ty in
  let* patterns = cover_gen 2 subject_ty in
  let+ rules = Gen.flatten_list (List.map (rules_gen cx depth ty) patterns) in
  node (Ast.Case { subject; rules = List.concat rules })

(* The rule of [pattern], at random after a guarded copy of it whose guard
   and body see the pattern's variables. *)
and rules_gen cx depth ty pattern =
  let pat, bindings = ast_pattern depth [] pattern in
  let rule_cx = add_values cx bindings in
  let+ guarded = Gen.option ~ratio:0.25 (guarded_gen rule_cx (depth - 1) ty)
  and+ body = exp_gen rule_cx (depth - 1) ty in
  let rule = { Ast.pat; guard = None; body } in
  match guarded with
  | None -> [ rule ]
  | Some (guard, body) -> [ { Ast.pat; guard = Some guard; body }; rule ]

(* A guard and a body of type [ty], for a guarded copy of a rule or a
   clause. *)
and guarded_gen cx depth ty =
  Gen.pair (exp_gen cx depth Bool) (exp_gen cx depth ty)

and call_gen cx depth signature =
  let+ fuel_arguments =
    if signature.fueled then
      Gen.map (fun fuel -> [ int_literal fuel ]) (Gen.int_range 0 3)
    else Gen.return []
  and+ arguments =
    Gen.flatten_list
      (List.map (exp_gen (fixed cx) (depth - 1)) signature.params)
  in
  apply signature.function_name (fuel_arguments @ arguments)

(* A function declaration named [function_name], its binders named
   [level], its body nested [depth] levels at most; and its signature. *)
and function_gen cx ~function_name ~level depth =
  let* params =
    Gen.list_size
      (Gen.int_range 1 3)
      (ty_gen ~floats:cx.floats cx.datatypes 1)
  in
  let* result = ty_gen ~floats:cx.floats cx.datatypes 1 in
  let* fueled = Gen.bool in
  let signature = { function_name; params; result; fueled } in
  let named =
    List.mapi (fun index ty -> (binder_name level index, ty)) params
  in
  let parameters =
    if fueled then (fuel_name level, Integer I32) :: named else named
  in
  let body_cx = fixed (add_values cx parameters) in
  let+ clause_body =
    if fueled then recursive_body_gen body_cx ~level depth signature
    else exp_gen body_cx depth result
  and+ guarded = Gen.option ~ratio:0.25 (guarded_gen body_cx depth result)
  and+ param = parameter_pattern_gen parameters
  and+ result_ty = ast_ty_gen result in
  let clause clause_guard clause_body =
    node
      { Ast.fun_name = function_name;
        params = [ param ];
        result_ty = Some result_ty;
        clause_guard;
        clause_body }
  in
  let clauses =
    match guarded with
    | None -> [ clause None clause_body ]
    | Some (guard, body) -> [ clause (Some guard) body; clause None clause_body ]
  in
  let dec =
    node (Ast.Fun { annotations = []; tyvars = []; functions = [ clauses ] })
  in
  (dec, signature)

(* [if n <= 0 then base else let val r = f (n - 1, args) in step end],
   where [cx] holds the parameters but not the function itself. *)
and recursive_body_gen cx ~level depth signature =
  let result_name = step_name level in
  let+ base = exp_gen cx depth signature.result
  and+ arguments =
    Gen.flatten_list (List.map (exp_gen cx depth) signature.params)
  and+ step =
    exp_gen (add_values cx [ (result_name, signature.result) ]) depth
      signature.result
  in
  let fuel = name_exp (fuel_name level) in
  let call =
    apply signature.function_name
      (infix Infix.Minus fuel (int_literal 1) :: arguments)
  in
  node
    (Ast.If
       { condition = infix Infix.Less_equal fuel (int_literal 0);
         consequent = base;
         alternative =
           node
             (Ast.Let
                { decs = [ val_dec (name_pat result_name) call ]; body = step })
       })

(* Programs *)

let datatype_gen ~floats earlier index =
  let argument_gen =
    Gen.oneof
      [ Gen.return None; Gen.map Option.some (ty_gen ~floats earlier 1) ]
  in
  let+ arguments = Gen.list_size (Gen.int_range 1 4) argument_gen in
  { datatype_name = Printf.sprintf "t%d" index;
    constructors =
      List.mapi
        (fun position argument ->
          { constructor_name = Printf.sprintf "C%d_%d" index position;
            argument })
        arguments }

let datatype_dec_gen datatype =
  let+ constructors =
    Gen.flatten_list
      (List.map
         (fun { constructor_name; argument } ->
           let+ argument =
             match argument with
             | None -> Gen.return None
             | Some ty -> Gen.map Option.some (ast_ty_gen ty)
           in
           node { Ast.constructor_name; argument })
         datatype.constructors)
  in
  node
    (Ast.Datatype
       { datatypes =
           [ node
               { Ast.datatype_params = [];
                 datatype_name = datatype.datatype_name;
                 constructors } ];
         withtypes = [] })

(* [count] datatypes, each after [earlier] (newest first), whose
   constructors it may carry. *)
let rec datatypes_gen ~floats earlier count =
  if count = 0 then Gen.return (List.rev earlier)
  else
    let* datatype = datatype_gen ~floats earlier (List.length earlier) in
    datatypes_gen ~floats (datatype :: earlier) (count - 1)

(* One top-level declaration that binds [index]'s name: a function or a
   value; and what is in scope after it. *)
type item = { dec : Ast.dec; binder : binder; after : cx }

let value_item_gen cx index =
  let* ty = ty_gen ~floats:cx.floats cx.datatypes 1 in
  let* depth = Gen.int_range 0 4 in
  let+ definition = exp_gen (unfixed cx) depth ty in
  let binder_name = Printf.sprintf "v%d" index in
  { dec = val_dec (name_pat binder_name) definition;
    binder = { binder_name; binder_ty = Value_ty ty };
    after = add_values cx [ (binder_name, ty) ] }

let function_item_gen cx index =
  let* depth = Gen.int_range 0 3 in
  let+ dec, signature =
    function_gen cx
      ~function_name:(Printf.sprintf "f%d" index)
      ~level:top_level depth
  in
  let params =
    if signature.fueled then Integer I32 :: signature.params
    else signature.params
  in
  { dec;
    binder =
      { binder_name = signature.function_name;
        binder_ty = Function_ty { params; result = signature.result } };
    after = { cx with functions = signature :: cx.functions } }

(* The app's entry, [fun main () = e]: what [e] computes runs on the VM,
   not at build time as a top-level value does (design 8, "Top-level
   values"). *)
let main_item_gen cx =
  let* ty = ty_gen ~floats:cx.floats cx.datatypes 1 in
  let* depth = Gen.int_range 0 4 in
  let+ clause_body = exp_gen (unfixed cx) depth ty
  and+ result_ty = ast_ty_gen ty in
  let clause =
    node
      { Ast.fun_name = "main";
        params = [ node (Ast.Pat_tuple []) ];
        result_ty = Some result_ty;
        clause_guard = None;
        clause_body }
  in
  { dec =
      node
        (Ast.Fun { annotations = []; tyvars = []; functions = [ [ clause ] ] });
    binder =
      { binder_name = "main";
        binder_ty = Function_ty { params = []; result = ty } };
    after = cx }

(* [count] declarations, then the entry [main]; [items] are the earlier
   ones, newest first. *)
let rec items_gen cx items count =
  let index = List.length items in
  if count = 0 then
    let+ last = main_item_gen cx in
    List.rev (last :: items)
  else
    let* item =
      Gen.oneof [ function_item_gen cx index; value_item_gen cx index ]
    in
    items_gen item.after (item :: items) (count - 1)

let generate ~floats =
  let* datatype_count = Gen.int_range 0 3 in
  let* datatypes = datatypes_gen ~floats [] datatype_count in
  let* item_count = Gen.int_range 0 3 in
  let+ datatype_decs = Gen.flatten_list (List.map datatype_dec_gen datatypes)
  and+ items =
    items_gen
      { values = [];
        functions = [];
        datatypes;
        typed_by_context = false;
        floats }
      []
      item_count
  in
  { program = datatype_decs @ List.map (fun item -> item.dec) items;
    binders = List.map (fun item -> item.binder) items }
