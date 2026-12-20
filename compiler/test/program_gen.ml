(* Program_gen: random well-typed programs over integers and, on
   request, floats and objects.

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
   catch-all only, as a float literal pattern is refused.
   Without it the generator draws exactly as it would with no float in
   it, so the lowering tests, which floats do not reach yet, see the same
   programs.

   With [~objects:true] the types include objects as well: lists, refs,
   arrays, vectors and functions, and datatypes whose constructors carry
   them.  They are built (list literals and [::], [ref], [Array.array],
   [Vector.fromList], [fn] closing over the variables in scope, and a
   function declared without fuel named as a value) and read back
   ([case] over [[]] and [::], [!], [Array.sub], [Vector.sub], the
   lengths, application, and an assignment or [Array.update] of a ref or
   array in scope before an expression).  A function declared without
   fuel may be curried, [fun f params last = e] or [fun f params = fn
   last => e] (its body one [fn]); it is called with all its arguments
   ([f params last]), with its first group only, or named as a value.  A
   [let] may bind a function value taking its arguments curried (a [fn]
   of a [fn], such a function, or its first group applied), which its
   body applies.  When a function in scope gives a function, [main]
   gives, half the time, that function's range, so that its body may
   call it with all its arguments.  The type of a top-level value and of
   [main]'s result reaches no object, so a test reads every result
   as scalars; the objects live inside the computation.  A top-level
   value's body builds no object and calls no top-level function, as the
   build-time evaluation refuses a ref or an array and a top-level
   function's body may build one.  These programs name the Basis, so they
   are typed after it.  Without [~objects:true] the generator draws
   exactly as it would with no object in it.

   With objects the programs use regions too: [region q limit n in e
   end] blocks, nested ones among them; objects placed in the innermost
   region ([x :: xs at q], [ref x at q], a constructor of a boxed datatype
   at [q], [(fn x => e) at q], [Array.newIn] and [Vector.fromListIn]);
   a [while] that places in it a few times; and functions taking a region
   first, called with the innermost one.  The locality check accepts them
   by construction, as one rule keeps every value that may borrow from a
   region inside its block: such a value is bound only to a local
   ([cx.locals]), and a local is used only as the object a reader reads
   ([!], [sub], [length], a [case] subject whose variables are locals in
   turn, a write into it, a closure applied for a data result, a list's
   tail placed in a region).  So no result of a block or a function, no
   argument, no stored value and no heap closure's capture is a local, and
   what a block gives is a heap value or data.  A [fn]'s or a [fun]'s body
   starts with no region innermost: nothing in it is placed in a region
   opened outside it, and it calls a function taking a region only inside
   a block it opens itself.

   Five rules keep the programs well typed and finite:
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
   - No function reaches itself through an object: the element of a ref
     or an array has no function in its type, a [fn] cannot name itself,
     and a function's body sees only the functions declared before it.
   - No binder shadows another: a binder made at depth [d] of the walk is
     named after [d], which only decreases going inward, so the variables
     in scope at a point all have distinct names.  Top-level functions'
     binders are named after [top_level], above any depth a body starts
     at.  [add_values] hides an earlier binding of a name all the same.

   A function's call runs at most four times its body, but the cost
   multiplies along chains of calls and has no stated bound yet (tracker
   [generated_program_cost_bound]).

   Entry point: [generate].  Callers: test_program_gen, the differential,
   and the match-compile, lowering, SSA, slot and emit tests. *)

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
  | List of ty
  | Ref of ty
  | Array of ty
  | Vector of ty
  | Arrow of { domain : ty; range : ty }

and datatype = { datatype_name : string; constructors : constructor list }

and constructor = { constructor_name : string; argument : ty option }

(* Which object types may be drawn: none, all but functions (the
   element of a ref or an array), or all. *)
type objects = No_objects | Without_functions | With_functions

type binder_ty =
  | Value_ty of ty
  | Function_ty of { region : bool; params : ty list; result : ty }

type binder = { binder_name : string; binder_ty : binder_ty }

type t = { program : Ast.program; binders : binder list }

(* A function in scope.  A [fueled] function takes a fuel parameter of
   type [int] before [params], and a [region] one takes a region before
   both, which its calls pass the innermost region for. *)
type signature = {
  function_name : string;
  region : bool;
  at_top_level : bool;  (** declared at top level, capturing nothing *)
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
  objects : objects;  (** which object types may be drawn *)
  region : string option;
      (** the innermost region, which a placement names and a call of a
          function taking a region passes; none in a [fn]'s body, which
          may run inside a block opened after the [fn] was built *)
  locals : (string * ty) list;
      (** the variables whose values may borrow from a region in scope,
          which only a reader takes as its object: never a result, an
          argument, a stored value or a heap closure's capture *)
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

(* [structure.name (arguments)], a function of the Basis applied. *)
let apply_basis structure name arguments =
  let func = node (Ast.Name { Ast.qualifiers = [ structure ]; name }) in
  node (Ast.Apply { func; arg = tuple_exp arguments })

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
  | List element -> container_ty_gen "list" element
  | Ref element -> container_ty_gen "ref" element
  | Array element -> container_ty_gen "array" element
  | Vector element -> container_ty_gen "vector" element
  | Arrow { domain; range } ->
      let+ domain = ast_ty_gen domain and+ range = ast_ty_gen range in
      node (Ast.Ty_arrow { domain; range })

and container_ty_gen con element =
  Gen.map
    (fun element ->
      node (Ast.Ty_con { args = [ element ]; con = long_name con }))
    (ast_ty_gen element)

let float_formats = [ Types.F64; F32 ]

(* Whether [ty] reaches only the object types [objects] allows. *)
let rec allowed objects = function
  | Integer _ | Float _ | Bool -> true
  | Tuple components -> List.for_all (allowed objects) components
  | Data datatype ->
      List.for_all
        (fun { argument; _ } ->
          Option.fold ~none:true ~some:(allowed objects) argument)
        datatype.constructors
  | List element | Ref element | Array element | Vector element ->
      objects <> No_objects && allowed objects element
  | Arrow { domain; range } ->
      objects = With_functions && allowed objects domain
      && allowed objects range

(* A type of [depth] levels of tuples and objects at most; a float format
   only when [floats], an object type only as [objects] allows. *)
let rec ty_gen ~floats ~objects datatypes depth =
  let element below = ty_gen ~floats ~objects:below datatypes (depth - 1) in
  let containers =
    if depth <= 0 || objects = No_objects then []
    else
      [ (2, Gen.map (fun ty -> List ty) (element objects));
        (1, Gen.map (fun ty -> Vector ty) (element objects));
        (1, Gen.map (fun ty -> Ref ty) (element Without_functions));
        (1, Gen.map (fun ty -> Array ty) (element Without_functions)) ]
  in
  let functions =
    if depth <= 0 || objects <> With_functions then []
    else
      [ ( 2,
          let+ domain = element objects and+ range = element objects in
          Arrow { domain; range } ) ]
  in
  let drawable =
    List.filter (fun datatype -> allowed objects (Data datatype)) datatypes
  in
  Gen.oneof_weighted
    (plain_ty_weights ~floats ~objects drawable depth
    @ containers @ functions)

(* The weights of the types other than objects. *)
and plain_ty_weights ~floats ~objects datatypes depth =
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
               (ty_gen ~floats ~objects datatypes (depth - 1)))
        ) ]
  in
  scalars @ data @ tuples

(* A type of [depth] levels at most that [cx] allows. *)
let cx_ty_gen cx depth =
  ty_gen ~floats:cx.floats ~objects:cx.objects cx.datatypes depth

let is_enum datatype =
  List.for_all
    (fun { argument; _ } -> Option.is_none argument)
    datatype.constructors

(* The types [=] applies to: integers, [bool] and enums. *)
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
  | Nil_pattern
  | Cons_pattern of pattern * pattern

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
  | Nil_pattern -> (node (Ast.Pat_list []), bound)
  | Cons_pattern (head, tail) ->
      let head, bound = ast_pattern level bound head in
      let tail, bound = ast_pattern level bound tail in
      (node (Ast.Pat_cons { head; tail }), bound)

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
         its keys. *)
      let+ literals = Gen.list_size (Gen.int_range 1 8) (literal_gen integer)
      and+ last = catch_all_gen ty in
      List.map
        (fun literal -> Literal_pattern literal)
        (List.sort_uniq compare literals)
      @ [ last ]
  | Float _ as ty ->
      (* A float literal pattern is refused, so only a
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
  | List element as ty ->
      (* [[]] before or after the conses, whose head or tail is refined,
         the other caught whole. *)
      let catch ty = Gen.map (fun pattern -> [ pattern ]) (catch_all_gen ty) in
      let* refine_head = Gen.bool in
      let+ heads =
        if refine_head then cover_gen depth element else catch element
      and+ tails = if refine_head then catch ty else cover_gen depth ty
      and+ nil_first = Gen.bool in
      let conses =
        List.concat_map
          (fun head -> List.map (fun tail -> Cons_pattern (head, tail)) tails)
          heads
      in
      if nil_first then Nil_pattern :: conses else conses @ [ Nil_pattern ]
  | (Ref _ | Array _ | Vector _ | Arrow _) as ty ->
      Gen.map (fun pattern -> [ pattern ]) (catch_all_gen ty)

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
  let kept bound = List.filter (fun binding -> not (hidden binding)) bound in
  { cx with values = bindings @ kept cx.values; locals = kept cx.locals }

(* Whether a value of [ty] can hold a reference.  A value of any other type
   borrows from nothing, whatever it was computed from, so it is never
   local. *)
let borrows ty = not (allowed No_objects ty)

(* [cx] with [bindings] in scope that may borrow from a region in scope:
   those of a type that borrows are locals, the rest plain values. *)
let add_locals cx bindings =
  let borrowing, data = List.partition (fun (_, ty) -> borrows ty) bindings in
  let cx = add_values cx data in
  let hidden (name, _) = List.mem_assoc name borrowing in
  let kept bound = List.filter (fun binding -> not (hidden binding)) bound in
  { cx with values = kept cx.values; locals = borrowing @ kept cx.locals }

(* [cx] for the body of code that runs when it is called, a [fn] or a
   [fun]: no region is innermost there, so the body places nothing in a
   region opened outside it.  A heap closure captures no local, so its
   body sees none.  A [fn] placed in a region ([~placed:true]) keeps them,
   for its readers: its environment is one origin, local when the [fn]
   captures a local, so every captured value that may borrow is a local
   there, which only a reader takes, and the body neither gives one nor
   stores, passes or captures one.  A local function is called with its
   captures, so none is in scope there; a top-level one captures
   nothing. *)
let closure_cx ~placed cx =
  if not placed then { cx with region = None; locals = [] }
  else
    let borrowing, data =
      List.partition (fun (_, ty) -> borrows ty) cx.values
    in
    let at_top_level signature = signature.at_top_level in
    { cx with
      region = None;
      values = data;
      locals = borrowing @ cx.locals;
      functions = List.filter at_top_level cx.functions }

let fixed cx = { cx with typed_by_context = true }

let unfixed cx = { cx with typed_by_context = false }

(* The name of a region opened, or taken as a parameter, at [level]: no
   variable's name, so a region never hides one. *)
let region_name level = Printf.sprintf "q%d" level

(* The parameters as one pattern, each with its type: a tuple of them, or
   the one alone; after a parameter of type [region] named [region] when
   given. *)
let parameter_pattern_gen ?region parameters =
  let+ pats =
    Gen.flatten_list
      (List.map
         (fun (name, ty) ->
           Gen.map
             (fun ty -> node (Ast.Pat_constraint { pat = name_pat name; ty }))
             (ast_ty_gen ty))
         parameters)
  in
  let pats =
    match region with
    | None -> pats
    | Some name ->
        node
          (Ast.Pat_constraint { pat = name_pat name; ty = named_ty "region" })
        :: pats
  in
  match pats with [ single ] -> single | _ -> node (Ast.Pat_tuple pats)

(* The limits a generated block states, read as unsigned 32-bit counts of
   bytes: each far above what a block places, one above 65535 so that the
   limit is loaded in two halves.  A run that still passes a limit, or the
   runner's scratch, which bounds every region, stops with RegionLimit, the
   earlier stop the contract allows. *)
let region_limits = [ 1_024; 4_096; 70_000 ]

(* The constructors of [datatype] that build an object, which [at] may
   then place: those whose payload is a tuple holding two 64-bit scalars,
   more than three slots, which makes the datatype boxed and the payload
   fill words.  Some constructors that build an object are left out, and
   are never placed. *)
let placeable_constructors datatype =
  let wide = function
    | Integer (I64 | U64) | Float F64 -> true
    | Integer (I8 | I16 | I32 | U8 | U16 | U32) | Float F32 | Bool | Tuple _
    | Data _ | List _ | Ref _ | Array _ | Vector _ | Arrow _ ->
        false
  in
  List.filter
    (fun { argument; _ } ->
      match argument with
      | Some (Tuple components) ->
          List.length (List.filter wide components) >= 2
      | Some
          ( Integer _ | Float _ | Bool | Data _ | List _ | Ref _ | Array _
          | Vector _ | Arrow _ )
      | None ->
          false)
    datatype.constructors

(* The domain and range of a function type. *)
let arrow = function
  | Arrow { domain; range } -> Some (domain, range)
  | Integer _ | Float _ | Bool | Tuple _ | Data _ | List _ | Ref _ | Array _
  | Vector _ ->
      None

(* The type of a function named as a value, its parameters taken as one. *)
let value_ty signature =
  let domain =
    match signature.params with [ single ] -> single | params -> Tuple params
  in
  Arrow { domain; range = signature.result }

(* A [fun] declaration of one function of one clause, after a guarded
   copy of it when [guarded] gives a guard and a body. *)
let function_dec ~function_name ~params ~result_ty ~guarded clause_body =
  let clause clause_guard clause_body =
    node
      { Ast.fun_name = function_name;
        params;
        result_ty = Some result_ty;
        clause_guard;
        clause_body }
  in
  let clauses =
    match guarded with
    | None -> [ clause None clause_body ]
    | Some (guard, body) ->
        [ clause (Some guard) body; clause None clause_body ]
  in
  node (Ast.Fun { annotations = []; tyvars = []; functions = [ clauses ] })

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
  | List_form of ty  (** a list of the element type written out, or [::] *)
  | Ref_form of ty
  | Array_form of ty
  | Vector_form of ty
  | Fn_form of { domain : ty; range : ty }
  | Deref  (** [!] of a ref *)
  | Subscript  (** [Array.sub] or [Vector.sub] *)
  | Length  (** of a list, an array or a vector *)
  | Application  (** of a function value *)
  | Full_call of { signature : signature; last : ty }
      (** [f args last] of a function whose result is a function *)
  | Value_application of { name : string; domains : ty list }
      (** a variable of function type applied to one argument or, curried,
          to two *)
  | Update  (** [:=] or [Array.update] of a variable, then an expression *)
  | Region_block  (** [region q limit n in e end] *)
  | Region_loop of string
      (** a [while] that places in the innermost region, named, a few
          times, then an expression *)

let shaped_forms = function
  | Integer _ -> [ (5, Arithmetic) ]
  | Float _ -> [ (5, Arithmetic); (1, Sign) ]
  | Bool -> [ (3, Comparison); (2, Equality); (1, Andalso); (1, Orelse) ]
  | Tuple components -> [ (2, Tuple_form components) ]
  | Data datatype -> [ (2, Construction datatype) ]
  | List element -> [ (3, List_form element) ]
  | Ref element -> [ (2, Ref_form element) ]
  | Array element -> [ (2, Array_form element) ]
  | Vector element -> [ (2, Vector_form element) ]
  | Arrow { domain; range } -> [ (3, Fn_form { domain; range }) ]

(* A variable in scope that [Update] writes, by its element type. *)
type mutable_value = Ref_cell of ty | Array_cells of ty

(* The variables in scope that hold a ref or an array, locals too: a
   write stores into the object, never the object itself. *)
let mutable_values cx =
  List.filter_map
    (fun (name, ty) ->
      match ty with
      | Ref element -> Some (name, Ref_cell element)
      | Array element -> Some (name, Array_cells element)
      | Integer _ | Float _ | Bool | Tuple _ | Data _ | List _ | Vector _
      | Arrow _ ->
          None)
    (cx.values @ cx.locals)

(* The forms over objects that give a value of [ty]: reading an object
   back, or writing a ref or an array in scope before an expression. *)
let object_forms cx ty =
  if cx.objects = No_objects then []
  else
    let mutable_element =
      if allowed Without_functions ty then [ (1, Deref) ] else []
    in
    let length = if ty = Integer I32 then [ (1, Length) ] else [] in
    let update = if mutable_values cx = [] then [] else [ (1, Update) ] in
    [ (1, Application); (1, Subscript) ] @ mutable_element @ length @ update

(* Whether a call of [signature] can be written in [cx]: one taking a
   region only where a region is innermost, which it passes. *)
let callable (cx : cx) (signature : signature) =
  (not signature.region) || Option.is_some cx.region

(* The region a call of [signature] passes before its other arguments:
   the innermost, where [callable] holds. *)
let region_arguments (cx : cx) (signature : signature) =
  match (signature.region, cx.region) with
  | false, _ -> []
  | true, Some region -> [ name_exp region ]
  | true, None -> invalid_arg "Program_gen: a call taking a region outside one"

let forms cx ty =
  let calls =
    List.filter_map
      (fun signature ->
        if signature.result = ty && callable cx signature then
          Some (2, Call signature)
        else None)
      cx.functions
  in
  let full_calls =
    List.filter_map
      (fun signature ->
        match arrow signature.result with
        | Some (last, range) when range = ty && callable cx signature ->
            Some (4, Full_call { signature; last })
        | Some _ | None -> None)
      cx.functions
  in
  let value_applications =
    List.concat_map
      (fun (name, value_ty) ->
        match arrow value_ty with
        | None -> []
        | Some (first, range) ->
            let once =
              if range = ty then
                [ (1, Value_application { name; domains = [ first ] }) ]
              else []
            in
            let twice =
              match arrow range with
              | Some (second, range) when range = ty ->
                  [ ( 2,
                      Value_application { name; domains = [ first; second ] }
                    ) ]
              | Some _ | None -> []
            in
            once @ twice)
      cx.values
  in
  let regions =
    if cx.objects = No_objects then []
    else
      (1, Region_block)
      :: Option.fold ~none:[]
           ~some:(fun region -> [ (1, Region_loop region) ])
           cx.region
  in
  [ (2, Leaf); (2, If); (2, Let); (2, Case); (1, Constrained) ]
  @ calls @ full_calls @ value_applications
  @ shaped_forms ty
  @ object_forms cx ty
  @ regions

(* What a [let] declares. *)
type let_kind =
  | Let_value
  | Let_tuple
  | Let_function
  | Let_curried
  | Let_placed of string  (** a local: an object placed in the region named *)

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

(* The functions in scope, declared without fuel, that are values of
   [ty]: a fueled one is never a value, as its fuel would come from
   outside the literals that bound its recursion, nor one taking a region,
   whose call passes the region the caller names. *)
let function_values cx ty =
  List.filter_map
    (fun signature ->
      if (not signature.fueled) && (not signature.region)
         && value_ty signature = ty
      then
        Some signature.function_name
      else None)
    cx.functions

(* A list written out of [elements]; an empty one carries a constraint
   naming its type unless its context fixes the type. *)
let list_literal cx ty elements =
  let literal = node (Ast.List elements) in
  if elements = [] && not cx.typed_by_context then constrained literal ty
  else Gen.return literal

(* The length of a list, a vector or an array a leaf writes out, and of
   an array an expression makes: mostly one to three, now and then
   empty. *)
let length_gen =
  Gen.oneof_weighted [ (1, Gen.return 0); (6, Gen.int_range 1 3) ]

(* An index into an array or a vector: mostly 0 or 1, which the
   containers drawn mostly hold, now and then 2 or 3, past the end of
   most, so that some subscripts and updates fault and most read on. *)
let index_gen =
  Gen.oneof_weighted
    [ (6, Gen.return 0); (3, Gen.return 1); (1, Gen.int_range 2 3) ]

(* A variable or a constant. *)
let rec leaf_gen cx ty =
  let variables =
    List.filter_map
      (fun (name, value_ty) -> if value_ty = ty then Some name else None)
      cx.values
    @ function_values cx ty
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
  | List element as ty ->
      let* elements = Gen.list_size length_gen (leaf_gen cx element) in
      list_literal cx ty elements
  | Ref element ->
      Gen.map (fun leaf -> apply "ref" [ leaf ]) (leaf_gen cx element)
  | Array element ->
      let+ size = length_gen and+ initial = leaf_gen cx element in
      apply_basis "Array" "array" [ int_literal size; initial ]
  | Vector element ->
      let* elements = Gen.list_size length_gen (leaf_gen cx element) in
      let+ list = list_literal cx (List element) elements in
      apply_basis "Vector" "fromList" [ list ]
  | Arrow { domain; range } ->
      let+ domain = ast_ty_gen domain and+ body = leaf_gen cx range in
      let pat =
        node (Ast.Pat_constraint { pat = node Ast.Pat_wildcard; ty = domain })
      in
      node (Ast.Fn [ { pat; guard = None; body } ])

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
        | Integer _ | Bool | Tuple _ | Data _ | List _ | Ref _ | Array _
        | Vector _ | Arrow _ ->
            arithmetic_operators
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
  | List_form element ->
      Gen.oneof
        [ (let* elements = Gen.list_size (Gen.int_range 1 3) (inner element) in
           list_literal cx ty elements);
          (let+ head = inner element and+ tail = inner ty in
           infix Infix.Cons head tail) ]
  | Ref_form element -> Gen.map (fun exp -> apply "ref" [ exp ]) (inner element)
  | Array_form element ->
      let+ size = length_gen and+ initial = inner element in
      apply_basis "Array" "array" [ int_literal size; initial ]
  | Vector_form element ->
      Gen.map
        (fun list -> apply_basis "Vector" "fromList" [ list ])
        (inner (List element))
  | Fn_form { domain; range } ->
      let name = binder_name depth 0 in
      let fn_cx = add_values (closure_cx ~placed:false cx) [ (name, domain) ] in
      let+ domain_ty = ast_ty_gen domain
      and+ guarded =
        Gen.option ~ratio:0.25 (guarded_gen fn_cx (depth - 1) range)
      and+ body = exp_gen fn_cx (depth - 1) range in
      let pat =
        node (Ast.Pat_constraint { pat = name_pat name; ty = domain_ty })
      in
      let rule = { Ast.pat; guard = None; body } in
      (* At random after a guarded copy, as a case's rules are. *)
      node
        (Ast.Fn
           (match guarded with
           | None -> [ rule ]
           | Some (guard, body) ->
               [ { Ast.pat; guard = Some guard; body }; rule ]))
  | Deref ->
      Gen.map
        (fun exp -> apply "!" [ exp ])
        (subject_gen cx (depth - 1) (Ref ty))
  | Subscript ->
      let* use_array =
        if allowed Without_functions ty then Gen.bool else Gen.return false
      in
      let structure, container =
        if use_array then ("Array", Array ty) else ("Vector", Vector ty)
      in
      let+ container = subject_gen cx (depth - 1) container
      and+ index = index_gen in
      apply_basis structure "sub" [ container; int_literal index ]
  | Length ->
      (* Nothing fixes the element's type but the container itself. *)
      let* element =
        ty_gen ~floats:cx.floats ~objects:Without_functions cx.datatypes 0
      in
      let container = subject_gen (unfixed cx) (depth - 1) in
      let length structure container_ty =
        Gen.map
          (fun exp -> apply_basis structure "length" [ exp ])
          (container container_ty)
      in
      Gen.oneof
        [ length "List" (List element);
          length "Array" (Array element);
          length "Vector" (Vector element) ]
  | Application ->
      let* domain = cx_ty_gen cx 0 in
      (* A local closure's result may borrow from what it captured. *)
      let func = if borrows ty then inner else subject_gen cx (depth - 1) in
      let+ func = func (Arrow { domain; range = ty })
      and+ arg = exp_gen (unfixed cx) (depth - 1) domain in
      node (Ast.Apply { func; arg })
  | Full_call { signature; last } ->
      let+ func = call_gen cx depth signature
      and+ arg = exp_gen (fixed cx) (depth - 1) last in
      node (Ast.Apply { func; arg })
  | Value_application { name; domains } ->
      let+ args =
        Gen.flatten_list (List.map (exp_gen (fixed cx) (depth - 1)) domains)
      in
      List.fold_left
        (fun func arg -> node (Ast.Apply { func; arg }))
        (name_exp name) args
  | Update ->
      let* name, target = Gen.oneof_list (mutable_values cx) in
      let value = exp_gen (fixed cx) (depth - 1) in
      let* write =
        match target with
        | Ref_cell element ->
            Gen.map
              (fun exp -> infix Infix.Assign (name_exp name) exp)
              (value element)
        | Array_cells element ->
            let+ index = index_gen and+ exp = value element in
            apply_basis "Array" "update"
              [ name_exp name; int_literal index; exp ]
      in
      let+ body = inner ty in
      node (Ast.Sequence [ write; body ])
  | Region_block ->
      let region = region_name depth in
      let block_cx = { cx with region = Some region } in
      let+ limit = Gen.oneof_list region_limits
      and+ body =
        Gen.oneof
          [ exp_gen block_cx (depth - 1) ty;
            let_gen ~kind:(Let_placed region) block_cx depth ty ]
      in
      node (Ast.Region { region; limit = int_literal limit; body })
  | Region_loop region ->
      (* [let val i = ref 0 in while !i < count do (placed; i := !i + 1);
         e end], the counter on the heap. *)
      let counter = name_exp (binder_name depth 0) in
      let read = apply "!" [ counter ] in
      let* placed_ty = placed_ty_gen cx ty in
      let+ count = Gen.int_range 0 3
      and+ placed = placed_gen (unfixed cx) (depth - 1) region placed_ty
      and+ body = inner ty in
      let step =
        infix Infix.Assign counter (infix Infix.Plus read (int_literal 1))
      in
      let loop =
        node
          (Ast.While
             { condition = infix Infix.Less read (int_literal count);
               body = node (Ast.Sequence [ placed; step ]) })
      in
      node
        (Ast.Let
           { decs =
               [ val_dec (name_pat (binder_name depth 0))
                   (apply "ref" [ int_literal 0 ]) ];
             body = node (Ast.Sequence [ loop; body ]) })

(* The object a reader reads, of type [ty]: now and then a local of that
   type, which only a reader takes, as the value it gives borrows from
   nothing the local does (a ref's contents, an array's or a vector's
   element, a length, a data result).  Without a local of [ty] it draws as
   [exp_gen] does. *)
and subject_gen cx depth ty =
  match
    List.filter_map
      (fun (name, t) -> if t = ty then Some name else None)
      cx.locals
  with
  | [] -> exp_gen cx depth ty
  | names ->
      Gen.oneof_weighted
        [
          (2, Gen.map name_exp (Gen.oneof_list names));
          (1, exp_gen cx depth ty);
        ]

(* A type an object placed in a region may have, for a [let] whose body
   is of type [body_ty]: half the time built around [body_ty], so that a
   reader of the local gives the body's type. *)
and placed_ty_gen cx body_ty =
  let* element = Gen.oneof [ Gen.return body_ty; cx_ty_gen cx 1 ] in
  let* domain = cx_ty_gen cx 0 in
  let mutable_types =
    if allowed Without_functions element then [ Ref element; Array element ]
    else []
  in
  let functions =
    if cx.objects = With_functions then [ Arrow { domain; range = element } ]
    else []
  in
  let datatypes =
    List.filter_map
      (fun datatype ->
        if
          placeable_constructors datatype <> []
          && allowed cx.objects (Data datatype)
        then Some (Data datatype)
        else None)
      cx.datatypes
  in
  [ List element; Vector element ] @ mutable_types @ functions @ datatypes
  |> Gen.oneof_list

(* An object of [ty] placed in [region]: [x :: xs at q], [ref x at q], a
   constructor of a boxed datatype at [q], [(fn x => e) at q],
   [Array.newIn (q, n, x)] or [Vector.fromListIn (q, xs)].  What it stores
   is global, as a mutable object's contents must be; a list's tail may be
   a local, as a region's object may hold one.  A placed [fn] may read
   the locals it captures, but runs where no region is innermost. *)
and placed_gen cx depth region ty =
  let at exp = node (Ast.At { exp; region }) in
  let stored = exp_gen cx (depth - 1) in
  match ty with
  | List element ->
      let+ head = stored element and+ tail = subject_gen cx (depth - 1) ty in
      at (infix Infix.Cons head tail)
  | Ref element ->
      Gen.map (fun exp -> at (apply "ref" [ exp ])) (stored element)
  | Data datatype ->
      let carrying =
        placeable_constructors datatype
      in
      let* constructor = Gen.oneof_list carrying in
      Gen.map at (construct_gen (exp_gen (fixed cx) (depth - 1)) constructor)
  | Arrow { domain; range } ->
      let name = binder_name depth 0 in
      let fn_cx = add_values (closure_cx ~placed:true cx) [ (name, domain) ] in
      let+ domain_ty = ast_ty_gen domain
      and+ body = exp_gen fn_cx (depth - 1) range in
      let pat =
        node (Ast.Pat_constraint { pat = name_pat name; ty = domain_ty })
      in
      at (node (Ast.Fn [ { Ast.pat; guard = None; body } ]))
  | Array element ->
      let+ size = length_gen and+ initial = stored element in
      apply_basis "Array" "newIn" [ name_exp region; int_literal size; initial ]
  | Vector element ->
      Gen.map
        (fun list ->
          apply_basis "Vector" "fromListIn" [ name_exp region; list ])
        (stored (List element))
  | Integer _ | Float _ | Bool | Tuple _ ->
      invalid_arg "Program_gen.placed_gen: a type that builds no object"

and let_gen ?kind cx depth ty =
  let* dec, body_cx = let_dec_gen ?kind cx depth ty in
  let+ body = exp_gen body_cx (depth - 1) ty in
  node (Ast.Let { decs = [ dec ]; body })

(* A declaration of a [let] whose body is of type [body_ty], and what is in
   scope after it: a value, a tuple taken apart, a local function, or,
   with functions among the objects, a function value taking its
   arguments curried, for the body to apply. *)
and let_dec_gen ?kind cx depth body_ty =
  let curried =
    if cx.objects = With_functions then [ (1, Let_curried) ] else []
  in
  let placed =
    Option.fold ~none:[]
      ~some:(fun region -> [ (2, Let_placed region) ])
      cx.region
  in
  let* kind =
    match kind with
    | Some kind -> Gen.return kind
    | None ->
        Gen.oneof_list_weighted
          ([ (3, Let_value); (1, Let_tuple); (1, Let_function) ]
          @ curried @ placed)
  in
  match kind with
  | Let_placed region ->
      let* ty = placed_ty_gen cx body_ty in
      let+ definition = placed_gen (unfixed cx) (depth - 1) region ty in
      let name = binder_name depth 0 in
      (val_dec (name_pat name) definition, add_locals cx [ (name, ty) ])
  | Let_value ->
      (* Two levels with objects, so that an object holds objects (a
         vector of refs, a list of lists). *)
      let levels = if cx.objects = No_objects then 1 else 2 in
      let* ty = cx_ty_gen cx levels in
      let+ definition = exp_gen (unfixed cx) (depth - 1) ty in
      let name = binder_name depth 0 in
      (val_dec (name_pat name) definition, add_values cx [ (name, ty) ])
  | Let_tuple ->
      let* components =
        Gen.list_size
          (Gen.int_range 2 3)
          (cx_ty_gen cx 0)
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
  | Let_curried ->
      let+ definition, ty = curried_value_gen cx depth body_ty in
      let name = binder_name depth 0 in
      (val_dec (name_pat name) definition, add_values cx [ (name, ty) ])

(* A function value taking its arguments curried, and its type:
   [fn a => fn b => e] giving [range], which a local [val] binding it
   makes a known closure; a function in scope whose result is a function,
   named as a value (two arguments); or such a function applied to its
   first group (one argument left).  The [fn]s' parameters are named
   after [depth], as the [val] that binds the value is. *)
and curried_value_gen cx depth range =
  let fresh =
    let* first = cx_ty_gen cx 0 in
    let* second = cx_ty_gen cx 0 in
    let first_name = binder_name depth 1
    and second_name = binder_name depth 2 in
    let body_cx =
      unfixed
        (add_values (closure_cx ~placed:false cx)
           [ (first_name, first); (second_name, second) ])
    in
    let+ first_ty = ast_ty_gen first
    and+ second_ty = ast_ty_gen second
    and+ body = exp_gen body_cx (depth - 1) range in
    let fn name ty body =
      let pat = node (Ast.Pat_constraint { pat = name_pat name; ty }) in
      node (Ast.Fn [ { pat; guard = None; body } ])
    in
    ( fn first_name first_ty (fn second_name second_ty body),
      Arrow { domain = first; range = Arrow { domain = second; range } } )
  in
  let named =
    List.filter_map
      (fun signature ->
        if
          signature.fueled || signature.region
          || arrow signature.result = None
        then None
        else
          Some
            (Gen.return (name_exp signature.function_name, value_ty signature)))
      cx.functions
  in
  let applied =
    List.filter_map
      (fun signature ->
        if arrow signature.result = None || not (callable cx signature)
        then None
        else
          Some
            (Gen.map
               (fun call -> (call, signature.result))
               (call_gen cx depth signature)))
      cx.functions
  in
  let weighted weight = function
    | [] -> []
    | gens -> [ (weight, Gen.oneof gens) ]
  in
  Gen.oneof_weighted ((2, fresh) :: weighted 1 named @ weighted 1 applied)

and case_gen cx depth ty =
  let rules_of subject_ty subject ~add =
    let* patterns = cover_gen 2 subject_ty in
    let+ rules =
      Gen.flatten_list (List.map (rules_gen cx ~add depth ty) patterns)
    in
    node (Ast.Case { subject; rules = List.concat rules })
  in
  let drawn =
    let* subject_ty = cx_ty_gen cx 1 in
    let* subject = exp_gen (unfixed cx) (depth - 1) subject_ty in
    rules_of subject_ty subject ~add:add_values
  in
  (* A local subject's variables borrow from it, so they are locals too.
     Without locals the draws are those of a case with none. *)
  match cx.locals with
  | [] -> drawn
  | locals ->
      let local =
        let* name, subject_ty = Gen.oneof_list locals in
        rules_of subject_ty (name_exp name) ~add:add_locals
      in
      Gen.oneof_weighted [ (2, drawn); (1, local) ]

(* The rule of [pattern], at random after a guarded copy of it whose guard
   and body see the pattern's variables. *)
and rules_gen cx ~add depth ty pattern =
  let pat, bindings = ast_pattern depth [] pattern in
  let rule_cx = add cx bindings in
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
  apply signature.function_name
    (region_arguments cx signature @ fuel_arguments @ arguments)

(* A function declaration named [function_name], its binders named
   [level], its body nested [depth] levels at most; and its signature.
   With functions among the objects, one declared without fuel may be
   curried instead. *)
and function_gen cx ~function_name ~level depth =
  let cx = closure_cx ~placed:false cx in
  let* params =
    Gen.list_size
      (Gen.int_range 1 3)
      (cx_ty_gen cx 1)
  in
  let* result = cx_ty_gen cx 1 in
  let* fueled = Gen.bool in
  (* A region parameter is drawn only with objects, which a region holds,
     so that without them the draws stay those of a function without one. *)
  let declared region =
    let named =
      List.mapi (fun index ty -> (binder_name level index, ty)) params
    in
    let uncurried =
      let signature =
        {
          function_name;
          region = Option.is_some region;
          at_top_level = level = top_level;
          params;
          result;
          fueled;
        }
      in
      let parameters =
        if fueled then (fuel_name level, Integer I32) :: named else named
      in
      let body_cx = fixed (add_values { cx with region } parameters) in
      let+ clause_body =
        if fueled then recursive_body_gen body_cx ~level depth signature
        else exp_gen body_cx depth result
      and+ guarded = Gen.option ~ratio:0.25 (guarded_gen body_cx depth result)
      and+ param = parameter_pattern_gen ?region parameters
      and+ result_ty = ast_ty_gen result in
      ( function_dec ~function_name ~params:[ param ] ~result_ty ~guarded
          clause_body,
        signature )
    in
    (* Drawn only when a curried shape may be, so that without objects the
       draws stay those of an uncurried function. *)
    if fueled || Option.is_some region || cx.objects <> With_functions
    then uncurried
    else
      let* last = cx_ty_gen cx 0 in
      let signature =
        { function_name;
          region = false;
          at_top_level = level = top_level;
          params;
          result = Arrow { domain = last; range = result };
          fueled }
      in
      let body_cx = fixed (add_values cx named) in
      Gen.oneof_weighted
        [ (1, uncurried);
          ( 1,
            curried_clause_gen body_cx ~level depth signature ~named ~last
              ~range:result );
          (2, curried_fn_gen body_cx depth signature ~named ~last ~range:result)
        ]
  in
  if cx.objects = No_objects then declared None
  else
    let* region =
      Gen.oneof_weighted
        [ (3, Gen.return None); (1, Gen.return (Some (region_name level))) ]
    in
    declared region

(* [fun f params last = e], where [cx] holds the first group of
   parameters [named].  It lowers to one function taking both groups, so
   arity raising has nothing to do for it; it exercises the function
   applied to its first group only or named as a value. *)
and curried_clause_gen cx ~level depth signature ~named ~last ~range =
  let last_parameter = (binder_name level (List.length named), last) in
  let clause_cx = add_values cx [ last_parameter ] in
  let+ clause_body = exp_gen clause_cx depth range
  and+ guarded = Gen.option ~ratio:0.25 (guarded_gen clause_cx depth range)
  and+ param = parameter_pattern_gen named
  and+ last_param = parameter_pattern_gen [ last_parameter ]
  and+ result_ty = ast_ty_gen range in
  ( function_dec ~function_name:signature.function_name
      ~params:[ param; last_param ] ~result_ty ~guarded clause_body,
    signature )

(* [fun f params = fn last => e], where [cx] holds the parameters
   [named]: a function whose body is one [fn], which arity raising
   rewrites where it is called with all its arguments.  At [depth] 0 the
   [fn] is made all the same, its body a leaf.  No guarded copy of the
   clause, which would make the body a match. *)
and curried_fn_gen cx depth signature ~named ~last ~range =
  let+ clause_body =
    form_gen cx depth signature.result (Fn_form { domain = last; range })
  and+ param = parameter_pattern_gen named
  and+ result_ty = ast_ty_gen signature.result in
  ( function_dec ~function_name:signature.function_name ~params:[ param ]
      ~result_ty ~guarded:None clause_body,
    signature )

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
      (region_arguments cx signature
       @ (infix Infix.Minus fuel (int_literal 1) :: arguments))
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

let datatype_gen ~floats ~objects earlier index =
  let argument_gen =
    Gen.oneof
      [ Gen.return None;
        Gen.map Option.some (ty_gen ~floats ~objects earlier 1) ]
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
let rec datatypes_gen ~floats ~objects earlier count =
  if count = 0 then Gen.return (List.rev earlier)
  else
    let* datatype =
      datatype_gen ~floats ~objects earlier (List.length earlier)
    in
    datatypes_gen ~floats ~objects (datatype :: earlier) (count - 1)

(* One top-level declaration that binds [index]'s name: a function or a
   value; and what is in scope after it. *)
type item = { dec : Ast.dec; binder : binder; after : cx }

let value_item_gen cx index =
  let* ty = ty_gen ~floats:cx.floats ~objects:No_objects cx.datatypes 1 in
  let* depth = Gen.int_range 0 4 in
  (* The build-time evaluation refuses a ref or an array, which an object
     form or a top-level function's body may create; without objects
     nothing creates one, and the context stays as it is, so the draws do
     too. *)
  let body_cx =
    if cx.objects = No_objects then cx
    else { cx with objects = No_objects; functions = [] }
  in
  let+ definition = exp_gen (unfixed body_cx) depth ty in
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
        binder_ty =
          Function_ty
            { region = signature.region; params; result = signature.result }
      };
    after = { cx with functions = signature :: cx.functions } }

(* The app's entry, [fun main () = e]: what [e] computes runs on the VM,
   not at build time as a top-level value does. *)
let main_item_gen cx =
  (* Half the time, when a function in scope gives a function whose range
     reaches no object, [main] gives that range, so that its body may
     call the function with all its arguments, which is what arity
     raising rewrites; a type drawn as it comes seldom matches. *)
  let ranges =
    List.filter_map
      (fun signature ->
        match arrow signature.result with
        | Some (_, range) when allowed No_objects range -> Some range
        | Some _ | None -> None)
      cx.functions
  in
  let drawn = ty_gen ~floats:cx.floats ~objects:No_objects cx.datatypes 1 in
  let* ty =
    match ranges with
    | [] -> drawn
    | _ :: _ -> Gen.oneof [ drawn; Gen.oneof_list ranges ]
  in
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
        binder_ty = Function_ty { region = false; params = []; result = ty } };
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

let generate ~floats ~objects =
  let object_kinds = if objects then With_functions else No_objects in
  let* datatype_count = Gen.int_range 0 3 in
  let* datatypes =
    datatypes_gen ~floats ~objects:object_kinds [] datatype_count
  in
  let* item_count = Gen.int_range 0 3 in
  let+ datatype_decs = Gen.flatten_list (List.map datatype_dec_gen datatypes)
  and+ items =
    items_gen
      { values = [];
        functions = [];
        datatypes;
        typed_by_context = false;
        floats;
        objects = object_kinds;
        region = None;
        locals = [] }
      []
      item_count
  in
  { program = datatype_decs @ List.map (fun item -> item.dec) items;
    binders = List.map (fun item -> item.binder) items }
