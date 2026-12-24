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

   With [~objects:true] the types include objects as well: texts, lists,
   refs, arrays, vectors and functions, and datatypes whose constructors carry
   them.  They are built (list literals and [::], [ref], [Array.array],
   [Vector.fromList], [fn] closing over the variables in scope, and a
   function declared without fuel named as a value) and read back
   ([case] over [[]] and [::], [!], [Array.sub], [Vector.sub], the
   lengths, application, and an assignment or [Array.update] of a ref or
   array in scope before an expression).  A text is a literal, two joined
   by [^] or the start of one ([substring]); it is compared by every
   operator, matched with literals and measured ([size]).  A function declared without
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

   Two in three of the programs with objects call loops that are given
   functions: those of the Basis over lists, arrays and vectors
   ([basis_loop_gen]) and the program's own ([loop_item_gen]), a top-level
   function that applies one or two parameters, at one place or at two, in
   an iteration, in one nested in another, or in a function it gives on to
   a loop, or to itself. What it is given is a [fn], or a local function or
   one in scope named with no argument or with some missing, whose body
   reads up to five variables, writes a ref and now and then faults
   ([given_gen]). The ref is read and written by the arguments beside it,
   so that the order of evaluation shows. Now and then the functions given
   hold as many leaves as the figure of functions as code, or one more
   ([Code_holding]). A loop is called once or twice, now and then once more
   than it gets versions. Some loops store the parameter or pass it on,
   some also take a value of type ['a], which they pass to it before its
   own argument, some give their iteration as a function, and some take a
   region. [main] mostly gives what such calls left ([looping_main_gen]).

   Six rules keep the programs well typed and finite:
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
     let val r = f (n - 1, args) in step end], with [val r = f (n - 2, args)]
     after the first call in three of four, where [base], [args] and
     [step] cannot call [f], and every other call passes a fuel literal
     from 0 to 3: a call runs its body at most four times, or nine.
   - A loop of the program's own goes over a list or counts to a bound,
     which each call passes as a literal from 0 to 3; calls of loops stand
     inside each other [max_loops_left] deep in one function; and a loop
     sees only those declared before it, and itself only where it calls
     itself with a smaller count or the rest of its list.
   - No function reaches itself through an object: the element of a ref
     or an array has no function in its type (but for the ref a loop makes
     of a function it was given, reads at once and gives no name), a [fn]
     cannot name itself,
     and a function's body sees only the functions declared before it.
   - No binder shadows another: a binder made at depth [d] of the walk is
     named after [d], which only decreases going inward, so the variables
     in scope at a point all have distinct names.  Top-level functions'
     binders are named after [top_level], above any depth a body starts
     at.  The binders that a loop or a call of one makes beside its
     expressions are told apart by their second number (the [tag]s).
     [add_values] hides an earlier binding of a name all the same.

   A function's call runs at most four times its body, and a loop runs the
   function it is given for each count or element, but the cost
   multiplies along chains of calls and has no stated bound yet (tracker
   [generated_program_cost_bound]).

   Entry point: [generate].  Callers: test_program_gen, the differential,
   and the match-compile, lowering, SSA, slot and emit tests. *)

module Gen = QCheck2.Gen

let ( let* ) = Gen.( let* )

let ( let+ ) = Gen.( let+ )

let ( and+ ) = Gen.( and+ )

let ( and* ) = Gen.( and* )

(* One of [choices] by its weight, whose generator is built once it is
   chosen: one built from expressions costs as much as they do. *)
let weighted_choice choices =
  let* chosen = Gen.oneof_list_weighted choices in
  chosen ()

type ty =
  | Integer of Types.integer
  | Float of Types.float_format
  | Bool
  | Tuple of ty list
  | Data of datatype
  | Text  (** [string] *)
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
  | Loop_ty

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
  applied_only : bool;
      (** a parameter of a loop, whose text applies it and never names it as
          a value *)
}

(* What a loop takes, in its order: a function, whose [range] is none where
   it is applied for its effects and gives unit; a value of any one type,
   which the loop only passes to each function that [carries] it, before that
   function's own argument; a small count; or a value. *)
type argument =
  | Given of { domain : ty; range : ty option; carries : bool }
  | Carried
  | Count
  | Passed of ty

(* A function in scope that applies the functions it is given in a loop, the
   program's own or one of the Basis: [head] names it, [groups] are its
   curried arguments, each group a tuple, and [gives] is its result, none for
   unit.  Where [in_region] holds it takes a region first. *)
type loop = {
  head : Ast.exp;
  in_region : bool;
  groups : argument list list;
  gives : ty option;
  own_words : int;
      (** the words it passes to itself beside its functions, at most; an
          iteration nested in another can pass more *)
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
  loops : loop list;  (** the program's own loops, newest first *)
  loops_left : int;
      (** how many calls of loops may still stand inside each other; none
          in a program without loops *)
}

(* Syntax *)

let origin = { Span.line = 0; column = 0 }

let file = Source_text.path "generated.sml"

let node desc : _ Ast.node =
  { desc; span = { file; start = origin; stop = origin } }

let long_name name = { Ast.qualifiers = []; name }

let name_exp name = node (Ast.Name (long_name name))

let name_pat name = node (Ast.Pat_name (long_name name))

let named_ty name = node (Ast.Ty_con { args = []; con = long_name name })

let bool_name value = if value then "true" else "false"

let int_literal value =
  node (Ast.Literal (Int { negative = false; magnitude = Int64.of_int value }))

let infix operator left right = node (Ast.Infix { operator; left; right })

let tuple_exp = function [ single ] -> single | exps -> node (Ast.Tuple exps)

let apply_exp func arguments =
  node (Ast.Apply { func; arg = tuple_exp arguments })

let apply function_name = apply_exp (name_exp function_name)

let basis_name structure name =
  node (Ast.Name { Ast.qualifiers = [ structure ]; name })

(* [structure.name (arguments)], a function of the Basis applied. *)
let apply_basis structure name = apply_exp (basis_name structure name)

let val_dec pattern definition =
  node
    (Ast.Val
       { tyvars = [];
         recursive = false;
         bindings = [ { pattern; definition } ] })

let let_exp decs body =
  match decs with [] -> body | _ :: _ -> node (Ast.Let { decs; body })

let if_exp condition consequent alternative =
  node (Ast.If { condition; consequent; alternative })

(* A [case] of [subject] with a rule for each pattern and its body. *)
let case_exp subject rules =
  let rule (pat, body) = { Ast.pat; guard = None; body } in
  node (Ast.Case { subject; rules = List.map rule rules })

let unit_exp = node (Ast.Tuple [])

let unit_ty = named_ty "unit"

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
  | Text -> Gen.return (named_ty "string")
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
  | Text -> objects <> No_objects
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
  let texts = if objects = No_objects then [] else [ (2, Gen.return Text) ] in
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
    @ texts @ containers @ functions)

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

(* [string], where objects may be drawn. *)
let text_types cx = if cx.objects = No_objects then [] else [ Text ]

(* The types [=] applies to: integers, [bool], [string] and enums. *)
let equality_types cx =
  List.map (fun integer -> Integer integer) integers
  @ [ Bool ] @ text_types cx
  @ List.filter_map
      (fun datatype -> if is_enum datatype then Some (Data datatype) else None)
      cx.datatypes

(* The types ordering applies to: integers, [string], and floats when
   [cx.floats]. *)
let ordered_types cx =
  List.map (fun integer -> Integer integer) integers
  @ text_types cx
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

(* A text literal, one of a few, so that two drawn apart are often equal or
   share a prefix: of up to two words and one byte, and with bytes above 127. *)
let text_literal_gen =
  Gen.map
    (fun text ->
      match Source_text.of_utf_8 text with
      | Some text -> Ast.String text
      | None -> invalid_arg "Program_gen: a literal that is not UTF-8")
    (Gen.oneof_list
       [ ""; "a"; "b"; "ab"; "abcd"; "abce"; "abcdefgh"; "abcdefghi"; "\xC3\xA9"; "ab\xC3\xA9" ])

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
  | Text as ty ->
      let+ literals = Gen.list_size (Gen.int_range 1 5) text_literal_gen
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

(* Whether a value of [ty] can hold a reference, as the locality check reads
   the type: a datatype with a payload may be boxed, so its value may be a
   reference itself.  A value of any other type borrows from nothing,
   whatever it was computed from, so it is never local. *)
let rec borrows ty =
  match ty with
  | Integer _ | Float _ | Bool -> false
  | Tuple components -> List.exists borrows components
  | Data datatype -> not (is_enum datatype)
  | Text | List _ | Ref _ | Array _ | Vector _ | Arrow _ -> true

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
let tupled_pattern ?region pats =
  let pats =
    match region with
    | None -> pats
    | Some name ->
        node
          (Ast.Pat_constraint { pat = name_pat name; ty = named_ty "region" })
        :: pats
  in
  match pats with [ single ] -> single | _ -> node (Ast.Pat_tuple pats)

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
  tupled_pattern ?region pats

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
    | Data _ | Text | List _ | Ref _ | Array _ | Vector _ | Arrow _ ->
        false
  in
  List.filter
    (fun { argument; _ } ->
      match argument with
      | Some (Tuple components) ->
          List.length (List.filter wide components) >= 2
      | Some
          ( Integer _ | Float _ | Bool | Data _ | Text | List _ | Ref _ | Array _
          | Vector _ | Arrow _ )
      | None ->
          false)
    datatype.constructors

(* The domain and range of a function type. *)
let arrow = function
  | Arrow { domain; range } -> Some (domain, range)
  | Integer _ | Float _ | Bool | Tuple _ | Data _ | Text | List _ | Ref _ | Array _
  | Vector _ ->
      None

(* The type of a function named as a value, its parameters taken as one. *)
let value_ty signature =
  let domain =
    match signature.params with [ single ] -> single | params -> Tuple params
  in
  Arrow { domain; range = signature.result }

(* A [fun] declaration of one function whose clauses differ in their guards
   and bodies only. *)
let clauses_dec ~function_name ~params ~result_ty clauses =
  let clause (clause_guard, clause_body) =
    node
      { Ast.fun_name = function_name;
        params;
        result_ty;
        clause_guard;
        clause_body }
  in
  node
    (Ast.Fun
       { annotations = [];
         tyvars = [];
         functions = [ List.map clause clauses ] })

(* A [fun] declaration of one function of one clause, after a guarded
   copy of it when [guarded] gives a guard and a body. *)
let function_dec ~function_name ~params ~result_ty ~guarded clause_body =
  clauses_dec ~function_name ~params ~result_ty:(Some result_ty)
    ((match guarded with
     | None -> []
     | Some (guard, body) -> [ (Some guard, body) ])
    @ [ (None, clause_body) ])

(* The type written for a result: [unit] where there is none. *)
let result_ty_gen = Option.fold ~none:(Gen.return unit_ty) ~some:ast_ty_gen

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
  | Join  (** [^] *)
  | Cut  (** [substring] from the start *)
  | Length  (** of a list, an array, a vector or a text *)
  | Application  (** of a function value *)
  | Full_call of { signature : signature; last : ty }
      (** [f args last] of a function whose result is a function *)
  | Value_application of { name : string; domains : ty list }
      (** a variable of function type applied to one argument or, curried,
          to two *)
  | Update  (** [:=] or [Array.update] of a variable, then an expression *)
  | Loop_calls  (** calls of a loop, then an expression that reads them *)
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
  | Text -> [ (2, Join); (1, Cut) ]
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
      | Integer _ | Float _ | Bool | Tuple _ | Data _ | Text | List _ | Vector _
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
  let loop_calls = if cx.loops_left > 0 then [ (3, Loop_calls) ] else [] in
  [ (2, Leaf); (2, If); (2, Let); (2, Case); (1, Constrained) ]
  @ loop_calls @ calls @ full_calls @ value_applications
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

(* Loops *)

let int_ty = Integer Types.I32

(* How many calls of loops may stand inside each other, those that a
   function called there makes left out. *)
let max_loops_left = 2

(* The second numbers of the binders that a loop's declaration and a call of
   one make, which keep them apart, as the first number is one depth for all
   of them.  In a declaration, after the parameters: the name a kept
   function goes by, the four of an iteration, those of one nested in it as
   far on again, and the results of the functions applied.  Where loops are
   called, after the values: the ref and the calls' results; then each call
   has a stride and each of its arguments one within it, which holds the
   parameters of a function given, the results of those it applies, the
   arguments it holds, and the value that an argument takes out of the
   ref. *)
let kept_number = 9

let iteration_number = 20

let nested_number = 20

let applied_number = 60

let cell_number = 100

let result_number = 200

let call_stride = 1_000

let argument_stride = 50

let most_arguments = 8

let own_results_number = 10

let held_number = 20

let exchanged_number = 30

(* The generator draws up to these figures and one past each: the leaves a
   program is built with, and versions few enough that a call past them costs
   little. *)
let figures = { Mono.chosen_figures with versions = 4 }

(* The bound of a loop that counts: now and then nothing to do. *)
let count_gen =
  Gen.oneof_weighted [ (1, Gen.return 0); (6, Gen.int_range 1 3) ]

(* The words a call passes, and gives, at most. *)
let max_call_words = 12

(* The words a value of [ty] takes, at most. *)
let rec width = function
  | Integer (I64 | U64) | Float F64 -> 2
  | Integer (I8 | I16 | I32 | U8 | U16 | U32) | Float F32 | Bool | List _
  | Ref _ | Array _ | Vector _ | Arrow _ ->
      1
  | Text -> 3
  | Tuple components ->
      List.fold_left (fun sum ty -> sum + width ty) 0 components
  | Data { constructors; _ } ->
      1
      + List.fold_left
          (fun most { argument; _ } ->
            Int.max most (Option.fold ~none:0 ~some:width argument))
          0 constructors

let argument_words = function
  | Given _ | Count -> 1
  | Carried -> 2
  | Passed ty -> width ty

let words arguments =
  List.fold_left (fun sum argument -> sum + argument_words argument) 0 arguments

(* The words of those of [arguments] that are not functions. *)
let passed_words arguments =
  words
    (List.filter
       (function Given _ -> false | Carried | Count | Passed _ -> true)
       arguments)

(* A loop of the Basis over a list, an array or a vector, whose elements are
   of a type a ref may hold, with an accumulator of a type of no object. *)
let basis_loop_gen cx =
  let drawn objects = ty_gen ~floats:cx.floats ~objects cx.datatypes in
  let* element = drawn Without_functions 1 in
  let* other = drawn No_objects 0 in
  let* structure, container_of =
    Gen.oneof_list
      [ ("List", fun ty -> List ty); ("Array", fun ty -> Array ty);
        ("Vector", fun ty -> Vector ty) ]
  in
  let container = container_of element in
  let given ?range components =
    let domain =
      match components with [ single ] -> single | _ -> Tuple components
    in
    [ Given { domain; range; carries = false } ]
  in
  let over name functions gives =
    (name, functions @ [ [ Passed container ] ], gives)
  in
  let fold name components =
    over name
      [ given (components @ [ other ]) ~range:other; [ Passed other ] ]
      (Some other)
  in
  let test name = over name [ given [ element ] ~range:Bool ] (Some Bool) in
  let map =
    over "map" [ given [ element ] ~range:other ] (Some (container_of other))
  in
  let filter =
    over "filter" [ given [ element ] ~range:Bool ] (Some container)
  in
  let modify = over "modify" [ given [ element ] ~range:element ] None in
  let appi = over "appi" [ given [ int_ty; element ] ] None in
  let foldli = fold "foldli" [ int_ty; element ] in
  let common =
    [ over "app" [ given [ element ] ] None; fold "foldl" [ element ];
      fold "foldr" [ element ]; test "exists"; test "all";
      ( "tabulate", [ Count :: given [ int_ty ] ~range:element ],
        Some container ) ]
  in
  let others =
    match container with
    | List _ -> [ map; filter ]
    | Array _ -> [ appi; foldli; modify ]
    | Integer _ | Float _ | Bool | Tuple _ | Data _ | Text | Ref _ | Vector _
    | Arrow _ ->
        [ map; appi; foldli ]
  in
  let+ name, groups, gives = Gen.oneof_list (common @ others) in
  let own_words =
    1 + passed_words (List.concat groups) (* an index or a length *)
  in
  { head = basis_name structure name; in_region = false; groups; gives;
    own_words }

(* A parameter of a loop that is given a function, as the loop applies it:
   [name], to an argument of type [domain] after the value named [carried],
   if any.  One that is [kept] is stored or passed on before it is applied. *)
type given_parameter = {
  name : string;
  domain : ty;
  range : ty option;
  carried : string option;
  kept : bool;
}

(* What one iteration goes over: the counts below a bound, or a list of
   elements of a type. *)
type iterated = Counted of Ast.exp | Walked of Ast.exp * ty

(* A ref that arguments of a call exchange for constants, so that the order
   they are evaluated in shows. *)
type cell = { cell_name : string; cell_ty : ty }

(* What a function given to a loop may be: any; one that a call can give as
   code; or such a one that holds a leaf for each of these variables, beside
   the ref, and no other. *)
type given_kind =
  | Any_function
  | Any_code
  | Code_holding of (string * ty) list

(* Whether two values of [ty] can be compared, by order or by equality. *)
let comparable cx ty =
  List.mem ty (ordered_types cx) || List.mem ty (equality_types cx)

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
         && (not signature.applied_only) && value_ty signature = ty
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

(* The type of a value that a loop carries: of two words at most. *)
let carried_ty_gen cx =
  let* element =
    Gen.oneof_list (List.filter (fun ty -> width ty <= 2) (ordered_types cx))
  in
  Gen.oneof_list [ element; List element ]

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
  | Text -> Gen.map (fun literal -> node (Ast.Literal literal)) text_literal_gen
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
        | Integer _ | Bool | Tuple _ | Data _ | Text | List _ | Ref _ | Array _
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
      let* operand_ty = Gen.oneof_list (equality_types cx) in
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
  | Join ->
      let+ left = inner Text and+ right = inner Text in
      infix Infix.Concat left right
  | Cut ->
      let+ whole = inner Text and+ size = index_gen in
      apply "substring" [ whole; int_literal 0; int_literal size ]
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
          length "Vector" (Vector element);
          Gen.map (fun exp -> apply "size" [ exp ]) (container Text) ]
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
      let* write = write_gen cx depth in
      let+ body = inner ty in
      node (Ast.Sequence [ write; body ])
  | Loop_calls ->
      let* decs, after, _ = loop_calls_gen cx depth in
      let+ body = exp_gen after (depth - 1) ty in
      let_exp decs body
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

(* A write of a ref or of an array's element, a variable in scope. *)
and write_gen cx depth =
  let* name, target = Gen.oneof_list (mutable_values cx) in
  let value = exp_gen (fixed cx) (depth - 1) in
  match target with
  | Ref_cell element ->
      Gen.map (infix Infix.Assign (name_exp name)) (value element)
  | Array_cells element ->
      let+ index = index_gen and+ exp = value element in
      apply_basis "Array" "update" [ name_exp name; int_literal index; exp ]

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
  | Integer _ | Float _ | Bool | Tuple _ | Text ->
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
          signature.fueled || signature.region || signature.applied_only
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
          applied_only = false;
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
          fueled;
          applied_only = false }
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

(* [if n <= 0 then base else let val r = f (n - 1, args) in step end], or
   with a second call, of [n - 2] and arguments of its own, after the first,
   and a [base] of no depth, which seldom calls,
   where [cx] holds the parameters but not the function itself. *)
and recursive_body_gen cx ~level depth signature =
  let result_name = step_name level in
  let arguments = Gen.flatten_list (List.map (exp_gen cx depth) signature.params) in
  let+ base, calls =
    Gen.oneof_weighted
      [ (1, Gen.pair (exp_gen cx depth signature.result) (Gen.flatten_list [ arguments ]));
        (3, Gen.pair (exp_gen cx 0 signature.result) (Gen.flatten_list [ arguments; arguments ])) ]
  and+ step =
    exp_gen (add_values cx [ (result_name, signature.result) ]) depth
      signature.result
  in
  let fuel = name_exp (fuel_name level) in
  let call index arguments =
    val_dec (name_pat result_name)
      (apply signature.function_name
         (region_arguments cx signature
          @ (infix Infix.Minus fuel (int_literal (index + 1)) :: arguments)))
  in
  node
    (Ast.If
       { condition = infix Infix.Less_equal fuel (int_literal 0);
         consequent = base;
         alternative =
           node
             (Ast.Let
                { decs = List.mapi call calls; body = step })
       })

(* An application of [parameter], which a loop declares, in the loop. *)
and application_gen cx depth { name; domain; carried; kept; range = _ } =
  let+ argument = exp_gen (fixed cx) (depth - 1) domain
  and+ func =
    let func = name_exp name in
    if not kept then Gen.return func
    else
      let through = binder_name top_level kept_number in
      Gen.oneof_list
        [ apply "!" [ apply "ref" [ func ] ];
          let_exp [ val_dec (name_pat through) func ] (name_exp through);
          apply_exp
            (node
               (Ast.Fn
                  [ { pat = name_pat through;
                      guard = None;
                      body = name_exp through } ]))
            [ func ] ]
  in
  apply_exp func (Option.to_list (Option.map name_exp carried) @ [ argument ])

(* [finish cx] after an application of each of [parameters], whose results it
   sees: now and then after one more of the first, or in each arm of a
   conditional, so that a function is applied at two places. *)
and applying_gen cx depth ~level ~tag parameters finish =
  let rec from index cx = function
    | [] -> finish cx
    | parameter :: rest -> (
        let* call = application_gen cx depth parameter in
        match parameter.range with
        | None ->
            let+ body = from index cx rest in
            node (Ast.Sequence [ call; body ])
        | Some ty ->
            let name = binder_name level (tag + index) in
            let+ body = from (index + 1) (add_values cx [ (name, ty) ]) rest in
            let_exp [ val_dec (name_pat name) call ] body)
  in
  match parameters with
  | [] -> finish cx
  | first :: _ ->
      weighted_choice
        [ (3, fun () -> from 0 cx parameters);
          (1, fun () -> from 0 cx (parameters @ [ first ]));
          ( 1, fun () ->
            let+ condition = condition_gen cx
            and+ consequent = from 0 cx parameters
            and+ alternative = from 0 cx parameters in
            if_exp condition consequent alternative ) ]

(* A condition that reads one to five variables. *)
and condition_gen cx =
  let* count =
    Gen.oneof_list_weighted [ (1, 1); (2, 2); (2, 3); (2, 4); (1, 5) ]
  and* shuffled =
    Gen.shuffle_list (List.filter (fun (_, ty) -> comparable cx ty) cx.values)
  in
  reading_gen cx
    (List.map
       (fun (name, ty) -> (name_exp name, ty))
       (List.take count shuffled))

(* A condition that each of [read] decides, expressions that can be compared,
   with their types: comparisons of one with another of its type, or with a
   constant, joined by [=].  So a value that takes another's place shows. *)
and reading_gen cx read =
  let+ constants =
    Gen.flatten_list
      (List.map (fun (_, ty) -> constant_gen (unfixed cx) ty) read)
  and+ by_order = Gen.oneof_list comparison_operators
  and+ otherwise = Gen.bool in
  let rec tests = function
    | [] -> []
    | ((exp, ty), constant) :: rest ->
        let operator =
          if List.mem ty (ordered_types cx) then by_order else Infix.Equal
        in
        let same ((_, other), _) = other = ty in
        let right, rest =
          match List.partition same rest with
          | ((other, _), _) :: more, others -> (other, more @ others)
          | [], _ -> (constant, rest)
        in
        infix operator exp right :: tests rest
  in
  match tests (List.combine read constants) with
  | [] -> name_exp (bool_name otherwise)
  | first :: rest -> List.fold_left (infix Infix.Equal) first rest

(* The body of a function given to a loop, which gives [range]: a result a
   condition over the variables in scope chooses, or a write of one of them,
   or now and then a fault. *)
and given_body_gen cx depth range =
  let chosen consequent alternative =
    let+ condition = condition_gen cx
    and+ consequent = consequent ()
    and+ alternative = alternative () in
    if_exp condition consequent alternative
  in
  let writes = mutable_values cx <> [] in
  let write () = write_gen cx depth in
  match range with
  | None when writes ->
      weighted_choice [ (1, write); (1, fun () -> chosen write write) ]
  | None -> Gen.return unit_exp
  | Some ty ->
      let result () = exp_gen (unfixed cx) (Int.min 1 (depth - 1)) ty in
      let faulting () =
        let quotient = infix Infix.Div (int_literal 1) (int_literal 0) in
        Gen.map
          (let_exp [ val_dec (node Ast.Pat_wildcard) quotient ])
          (result ())
      in
      let after_write () =
        let+ write = write () and+ result = result () in
        node (Ast.Sequence [ write; result ])
      in
      weighted_choice
        ([ (5, fun () -> chosen result result); (2, result);
           (1, fun () -> chosen faulting result) ]
        @ if writes then [ (3, after_write) ] else [])

(* An argument of type [ty]: where [cell] is of that type, half the time what
   it held, a constant put in its place. *)
and passed_gen cx depth ~level ~tag ~cell ty =
  let drawn = exp_gen (unfixed cx) (depth - 1) ty in
  match cell with
  | Some { cell_name; cell_ty } when cell_ty = ty ->
      let held = binder_name level tag in
      Gen.oneof
        [ drawn;
          (let+ constant = constant_gen (unfixed cx) ty in
           let_exp
             [ val_dec (name_pat held) (apply "!" [ name_exp cell_name ]) ]
             (node
                (Ast.Sequence
                   [ infix Infix.Assign (name_exp cell_name) constant;
                     name_exp held ]))) ]
  | Some _ | None -> drawn

(* A function from [domain] to [range], to give to a loop, and the
   declarations its call needs before it: a [fn]; a local function or one in
   scope, named with arguments missing or alone; or, where [parameters] is
   empty, now and then a value, unless [kind] asks for code.  The body of a
   [fn] or a local function applies [parameters], which an enclosing loop was
   given. *)
and given_gen cx depth ~level ~tag ~cell ~parameters ~kind domain range =
  let named =
    List.mapi
      (fun index ty -> (binder_name level (tag + index), ty))
      (match domain with
      | Tuple components -> components
      | Integer _ | Float _ | Bool | Data _ | Text | List _ | Ref _ | Array _
      | Vector _ | Arrow _ ->
          [ domain ])
  in
  let body_cx = closure_cx ~placed:false cx in
  let body more =
    match kind with
    | Any_function | Any_code ->
        applying_gen
          (unfixed (add_values body_cx (more @ named)))
          depth ~level ~tag:(tag + own_results_number) parameters
          (fun cx -> given_body_gen cx depth range)
    | Code_holding held ->
        holding_body_gen body_cx depth ~cell ~more ~named
          (List.drop (List.length more) held)
          range
  in
  let literal () =
    let+ pat = parameter_pattern_gen named and+ body = body [] in
    ([], node (Ast.Fn [ { pat; guard = None; body } ]))
  in
  let local () =
    let* held =
      match kind with
      | Code_holding held ->
          let+ count = Gen.int_range 0 3 in
          List.map snd (List.take count held)
      | Any_function | Any_code ->
          Gen.list_size
            (Gen.int_range 0 3)
            (match cell with
            | Some { cell_ty; _ } ->
                Gen.oneof [ Gen.return cell_ty; cx_ty_gen cx 0 ]
            | None -> cx_ty_gen cx 0)
    in
    let held =
      List.mapi
        (fun index ty -> (binder_name level (tag + held_number + index), ty))
        held
    in
    let* curried = Gen.bool in
    let groups =
      match held with
      | [] -> []
      | _ :: _ when curried -> List.map (fun one -> [ one ]) held
      | _ :: _ -> [ held ]
    in
    let+ params = Gen.flatten_list
        (List.map
           (fun group -> parameter_pattern_gen group)
           (groups @ [ named ]))
    and+ result_ty = result_ty_gen range
    and+ body = body held
    and+ arguments =
      Gen.flatten_list
        (List.map
           (fun (name, ty) ->
             let tag = tag + exchanged_number in
             let+ argument = passed_gen cx depth ~level ~tag ~cell ty in
             (name, argument))
           held)
    in
    let function_name = Printf.sprintf "k%d_%d" level tag in
    ( [ function_dec ~function_name ~params ~result_ty ~guarded:None body ],
      List.fold_left
        (fun func group ->
          apply_exp func
            (List.map (fun (name, _) -> List.assoc name arguments) group))
        (name_exp function_name) groups )
  in
  let alone gen = Gen.map (fun exp -> ([], exp)) gen in
  let as_value ty =
    List.map
      (fun name () -> Gen.return ([], name_exp name))
      (function_values cx ty)
    @ List.filter_map
        (fun signature ->
          if signature.result = ty && callable cx signature then
            Some (fun () -> alone (call_gen cx depth signature))
          else None)
        cx.functions
  in
  let others =
    match (kind, parameters, range) with
    | (Any_code | Code_holding _), _, _ | Any_function, _ :: _, _
    | Any_function, [], None ->
        []
    | Any_function, [], Some range ->
        let ty = Arrow { domain; range } in
        (1, fun () -> alone (exp_gen (unfixed cx) (depth - 1) ty))
        :: List.map (fun named -> (3, named)) (as_value ty)
  in
  weighted_choice ((5, literal) :: (3, local) :: others)

(* The body, which gives [range], of a function that holds a leaf for the
   [cell], one for each of the variables [captured] and one for each
   parameter of [more], and nothing else: only they are in scope beside its
   own parameters [named] and what is at top level, and all are read. *)
and holding_body_gen cx depth ~cell ~more ~named captured range =
  let cell_values, cell_read =
    match cell with
    | Some { cell_name; cell_ty } ->
        ( [ (cell_name, Ref cell_ty) ],
          [ (apply "!" [ name_exp cell_name ], cell_ty) ] )
    | None -> ([], [])
  in
  let held = more @ captured in
  let functions =
    List.filter (fun signature -> signature.at_top_level) cx.functions
  in
  let cx =
    unfixed
      (add_values
         { cx with values = []; functions }
         (cell_values @ held @ named))
  in
  let* read =
    Gen.shuffle_list
      (cell_read @ List.map (fun (name, ty) -> (name_exp name, ty)) held)
  in
  let+ condition = reading_gen cx read
  and+ consequent = given_body_gen cx depth range
  and+ alternative = given_body_gen cx depth range in
  if_exp condition consequent alternative

(* A call of [loop], and the declarations it needs before it.  Its names are
   from [tag] on.  The functions given apply [parameters], and are of a kind,
   as given_gen's are.  A value the loop carries is of a type [carried]
   draws. *)
and loop_call_gen (cx : cx) depth ~level ~tag ~cell ~parameters ~kind ~carried
    loop =
  let* carried = carried in
  let passed tag ty =
    let+ exp = passed_gen cx depth ~level ~tag ~cell ty in
    ([], exp)
  in
  let argument_gen tag = function
    | Given { domain; range; carries } ->
        let domain = if carries then Tuple [ carried; domain ] else domain in
        given_gen cx depth ~level ~tag ~cell ~parameters ~kind domain range
    | Carried -> passed tag carried
    | Count -> Gen.map (fun count -> ([], int_literal count)) count_gen
    | Passed ty -> passed tag ty
  in
  let+ groups =
    Gen.flatten_list
      (List.mapi
         (fun group arguments ->
           Gen.flatten_list
             (List.mapi
                (fun index ->
                  let place = (most_arguments * group) + index in
                  argument_gen (tag + (argument_stride * place)))
                arguments))
         loop.groups)
  in
  let region =
    match cx.region with
    | Some region when loop.in_region -> [ name_exp region ]
    | Some _ | None -> []
  in
  let groups =
    match groups with
    | first :: rest -> (List.map (fun exp -> ([], exp)) region @ first) :: rest
    | [] -> []
  in
  ( List.concat_map fst (List.concat groups),
    List.fold_left
      (fun func group -> apply_exp func (List.map snd group))
      loop.head groups )

(* A loop that can be called: one of the program's own, or of the Basis. *)
and any_loop_gen (cx : cx) =
  let own =
    List.filter
      (fun loop -> (not loop.in_region) || Option.is_some cx.region)
      cx.loops
  in
  Gen.oneof_weighted
    ((2, basis_loop_gen cx)
    :: (match own with [] -> [] | _ :: _ -> [ (4, Gen.oneof_list own) ]))

(* How many leaves each function given to [loop] holds, if that is chosen: as
   many as the figure, or one more.  It is, half the time, where the figure's
   leaves of every function, of a word each, fit in the calls of the loop,
   and those of one in the calls of the function. *)
and leaves_held_gen loop =
  let arguments = List.concat loop.groups in
  let applied_words =
    List.filter_map
      (function
        | Given { domain; carries; range = _ } ->
            Some (width domain + if carries then argument_words Carried else 0)
        | Carried | Count | Passed _ -> None)
      arguments
  in
  let fits words functions =
    words + (functions * figures.leaves) <= max_call_words
  in
  if
    not
      (fits loop.own_words (List.length applied_words)
      && List.for_all (fun words -> fits words 1) applied_words)
  then Gen.return None
  else
    Gen.oneof_list_weighted
      [ (3, None); (2, Some figures.leaves); (1, Some (figures.leaves + 1)) ]

(* Calls of one loop, mostly one or two and now and then one more than gets a
   version of it: the declarations that make them, among values and a ref for
   the functions given to use; what is in scope after them; and what they
   leave, the names of the results and of the ref, with their types. *)
and loop_calls_gen cx depth =
  let level = depth in
  let cx = unfixed cx in
  let* loop = any_loop_gen cx in
  let* leaves_held = leaves_held_gen loop in
  let* cell_drawn = Gen.oneof_list_weighted [ (3, true); (1, false) ] in
  let comparable_types = ordered_types cx @ equality_types cx in
  let ty =
    match leaves_held with
    | None -> Gen.oneof_list comparable_types
    | Some _ ->
        Gen.oneof_list (List.filter (fun ty -> width ty = 1) comparable_types)
  in
  let* common = ty in
  let* tys =
    Gen.list_size
      (match leaves_held with
      | None -> Gen.int_range 0 5
      | Some leaves -> Gen.return (if cell_drawn then leaves - 1 else leaves))
      (Gen.oneof_weighted [ (2, Gen.return common); (1, ty) ])
  in
  let* values = Gen.flatten_list (List.map (constant_gen cx) tys) in
  let fresh = List.mapi (fun index ty -> (binder_name level index, ty)) tys in
  let passed =
    List.filter_map
      (function
        | Passed ty
          when allowed No_objects ty
               && (Option.is_none leaves_held || comparable cx ty) ->
            Some ty
        | Passed _ | Given _ | Carried | Count -> None)
      (List.concat loop.groups)
  in
  let* cell_ty = Gen.oneof_list (common :: passed) in
  let cell =
    if cell_drawn then
      Some { cell_name = binder_name level cell_number; cell_ty }
    else None
  in
  let* initial = constant_gen cx cell_ty in
  let bind (name, _) definition = val_dec (name_pat name) definition in
  let cell_binding =
    List.map
      (fun { cell_name; cell_ty } -> (cell_name, Ref cell_ty))
      (Option.to_list cell)
  in
  let after = add_values cx (cell_binding @ fresh) in
  let calls_cx = { after with loops_left = cx.loops_left - 1 } in
  let past_versions = figures.versions + 1 in
  let* count =
    Gen.oneof_list_weighted
      ([ (12, 1); (4, 2) ]
      @
      if cx.loops_left = max_loops_left && Option.is_none leaves_held then
        [ (2, past_versions) ]
      else [])
  in
  let kind =
    match leaves_held with
    | Some _ -> Code_holding fresh
    | None -> if count = past_versions then Any_code else Any_function
  in
  (* The versions are counted at one type of what the loop carries. *)
  let* carried =
    if count = past_versions then Gen.map Gen.return (carried_ty_gen cx)
    else Gen.return (carried_ty_gen cx)
  in
  let+ calls =
    Gen.flatten_list
      (List.init count (fun index ->
           let depth = if count > 2 then 1 else depth in
           let+ decs, call =
             loop_call_gen calls_cx depth ~level
               ~tag:(call_stride * (index + 1))
               ~cell
               ~parameters:[] ~kind ~carried loop
           in
           match loop.gives with
           | None -> (decs @ [ val_dec (node (Ast.Pat_tuple [])) call ], None)
           | Some ty ->
               let result = (binder_name level (result_number + index), ty) in
               (decs @ [ bind result call ], Some result)))
  in
  let results = List.filter_map snd calls in
  ( List.map2 bind fresh values
    @ List.map
        (fun binding -> bind binding (apply "ref" [ initial ]))
        cell_binding
    @ List.concat_map fst calls,
    add_values after results,
    results @ cell_binding )

(* An iteration over [iterated] that carries a value of type [state] from
   [initial]: [step], given what is in scope in it, is the next value.  Now
   and then the step is an iteration of its own.  What is in scope of the
   loop takes [captured] words at most.  Its binders are numbered from
   [tag] on. *)
and iteration_gen (cx : cx) ~tag ~nested ~captured ~state ~initial iterated
    step =
  let value = binder_name top_level (tag + 1) in
  let own = 1 + width state in
  let step cx =
    let inner () =
      let element =
        match iterated with Counted _ -> 0 | Walked (_, ty) -> width ty
      in
      iteration_gen cx ~tag:(tag + nested_number) ~nested:true
        ~captured:(captured + own + 1 + element)
        ~state ~initial:(name_exp value)
        (Counted (int_literal 2))
        step
    in
    if nested then step cx
    else weighted_choice [ (4, fun () -> step cx); (1, inner) ]
  in
  let by_function () =
    calling_itself_gen cx ~tag
      ~only_in_tail:(captured + own > max_call_words)
      ~state ~initial iterated step
  in
  match iterated with
  | Counted bound ->
      let by_while () = counting_gen cx ~tag ~state ~initial bound step in
      (* A nested function would not see a region. *)
      if Option.is_some cx.region then by_while ()
      else weighted_choice [ (3, by_function); (1, by_while) ]
  | Walked _ -> by_function ()

(* The iteration as a nested function that calls itself, in tail position or
   not: out of it, the function is passed what it uses of what is in scope
   beside its own arguments, which may be more than a call passes, and then
   it is [only_in_tail]. *)
and calling_itself_gen cx ~tag ~only_in_tail ~state ~initial iterated step =
  let numbered index = binder_name top_level (tag + index) in
  let over = numbered 0
  and value = numbered 1
  and element = numbered 2
  and rest = numbered 3 in
  let function_name = Printf.sprintf "l%d" tag in
  let cx = closure_cx ~placed:false cx in
  let again next value = apply function_name [ next; value ] in
  let* in_tail = if only_in_tail then Gen.return true else Gen.bool in
  let stepped bindings next =
    let+ step = step (add_values cx ((value, state) :: bindings)) in
    if in_tail then again next step
    else
      (* The value comes back from the rest of the iteration. *)
      let_exp [ val_dec (name_pat value) (again next (name_exp value)) ] step
  in
  let* first, over_ty, body =
    match iterated with
    | Counted bound ->
        let next = infix Infix.Plus (name_exp over) (int_literal 1) in
        let+ stepped = stepped [ (over, int_ty) ] next in
        ( int_literal 0, int_ty,
          if_exp
            (infix Infix.Greater_equal (name_exp over) bound)
            (name_exp value) stepped )
    | Walked (list, ty) ->
        let+ stepped = stepped [ (element, ty) ] (name_exp rest) in
        let cons =
          Ast.Pat_cons { head = name_pat element; tail = name_pat rest }
        in
        ( list, List ty,
          case_exp (name_exp over)
            [ (node (Ast.Pat_list []), name_exp value);
              (node cons, stepped) ] )
  in
  let+ pat = parameter_pattern_gen [ (over, over_ty); (value, state) ]
  and+ result_ty = ast_ty_gen state in
  let_exp
    [ function_dec ~function_name ~params:[ pat ] ~result_ty ~guarded:None
        body ]
    (again first initial)

(* The iteration that counts up to [bound] as a [while], its counter and its
   value each in a ref. *)
and counting_gen cx ~tag ~state ~initial bound step =
  let numbered index = binder_name top_level (tag + index) in
  let index = numbered 0
  and value = numbered 1
  and counter = numbered 2
  and held = numbered 3 in
  let contents name = apply "!" [ name_exp name ] in
  let write name exp = infix Infix.Assign (name_exp name) exp in
  let+ step = step (add_values cx [ (index, int_ty); (value, state) ]) in
  let next = infix Infix.Plus (name_exp index) (int_literal 1) in
  let body =
    let_exp
      [ val_dec (name_pat index) (contents counter);
        val_dec (name_pat value) (contents held) ]
      (node (Ast.Sequence [ write held step; write counter next ]))
  in
  let condition = infix Infix.Less (contents counter) bound in
  let_exp
    [ val_dec (name_pat counter) (apply "ref" [ int_literal 0 ]);
      val_dec (name_pat held) (apply "ref" [ initial ]) ]
    (node
       (Ast.Sequence [ node (Ast.While { condition; body }); contents held ]))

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
    else { cx with objects = No_objects; functions = []; loops_left = 0 }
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

let argument_ty_gen = function
  | Given { domain; range; carries } ->
      let+ domain = ast_ty_gen domain and+ range = result_ty_gen range in
      let domain =
        if carries then node (Ast.Ty_tuple [ node (Ast.Ty_var "a"); domain ])
        else domain
      in
      node (Ast.Ty_arrow { domain; range })
  | Carried -> Gen.return (node (Ast.Ty_var "a"))
  | Count -> ast_ty_gen int_ty
  | Passed ty -> ast_ty_gen ty

(* The function types of the functions in scope that a call can name with
   arguments missing, or alone. *)
let function_types cx =
  List.concat_map
    (fun signature ->
      if signature.fueled || signature.region then []
      else
        List.filter_map arrow [ value_ty signature; signature.result ])
    cx.functions

(* What a loop of the program's own is drawn as: its parameters, named, in
   their order; the values of type [state] it carries; the type of the
   elements where it [walks] a list, and it counts otherwise; whether it
   takes a region; and whether it keeps the functions it is given. *)
type loop_shape = {
  arguments : (string * argument) list;
  state : ty;
  element : ty;
  walks : bool;
  in_region : bool;
  kept : bool;
}

let now_and_then weight =
  Gen.oneof_list_weighted [ (weight, false); (1, true) ]

(* A shape whose parameters are no more words than a call passes: what is
   beside the first function, the iteration and its first value is left out
   where it does not fit. *)
let loop_shape_gen cx =
  let drawn objects = ty_gen ~floats:cx.floats ~objects cx.datatypes in
  let data = drawn No_objects in
  let function_type =
    let+ domain = Gen.oneof [ drawn Without_functions 0; data 1 ]
    and+ range = Gen.option ~ratio:0.7 (data 0) in
    (domain, range)
  in
  let* domain, range =
    match function_types cx with
    | [] -> function_type
    | _ :: _ as named ->
        Gen.oneof
          [ function_type;
            Gen.map
              (fun (domain, range) -> (domain, Some range))
              (Gen.oneof_list named) ]
  in
  let* state =
    let* drawn =
      match range with
      | Some ty when allowed Without_functions ty ->
          Gen.oneof [ Gen.return ty; data 1 ]
      | Some _ | None -> data 1
    in
    if width drawn <= max_call_words / 2 then Gen.return drawn
    else Gen.oneof_list (ordered_types cx)
  in
  let* element =
    if allowed Without_functions domain then
      Gen.oneof [ Gen.return domain; data 1 ]
    else data 1
  in
  let* carries = now_and_then 4
  and* walks = Gen.bool
  and* in_region = now_and_then 6
  and* kept = now_and_then 6
  and* second =
    Gen.option ~ratio:0.35
      (Gen.oneof [ Gen.return (domain, range); function_type ])
  and* extra = Gen.option (data 1) in
  let given (domain, range) = Given { domain; range; carries } in
  let needed =
    [ given (domain, range);
      (if walks then Passed (List element) else Count); Passed state ]
    @ if carries then [ Carried ] else []
  in
  let beside =
    List.map given (Option.to_list second)
    @ List.map (fun ty -> Passed ty) (Option.to_list extra)
  in
  let fitting =
    List.fold_left
      (fun arguments argument ->
        if words (argument :: arguments) <= max_call_words then
          argument :: arguments
        else arguments)
      needed beside
  in
  let+ arguments = Gen.shuffle_list fitting in
  { arguments =
      List.mapi
        (fun index argument -> (binder_name top_level index, argument))
        arguments;
    state; element; walks;
    (* A function that walks a list would not see the region. *)
    in_region = in_region && not walks;
    kept }

(* The name of the parameter that is [argument]. *)
let named_as { arguments; _ } argument =
  List.find_map
    (fun (name, other) -> if other = argument then Some name else None)
    arguments

(* The parameters of a loop that are given functions. *)
let given_parameters shape =
  List.filter_map
    (function
      | name, Given { domain; range; carries = _ } ->
          Some
            { name; domain; range; carried = named_as shape Carried;
              kept = shape.kept }
      | _, (Carried | Count | Passed _) -> None)
    shape.arguments

(* What is in scope in the body of a loop declared where [cx] is: its
   parameters, a function it is given among the functions, which an
   expression may apply at will, unless it takes a value of any type
   first. *)
let loop_body_cx (cx : cx) shape parameters =
  let values =
    List.filter_map
      (function
        | name, Passed ty -> Some (name, ty)
        | name, Count -> Some (name, int_ty)
        | _, (Given _ | Carried) -> None)
      shape.arguments
  in
  let applied =
    List.filter_map
      (fun { name; domain; range; carried; kept } ->
        match (range, carried) with
        | Some result, None ->
            Some
              { function_name = name; region = false; at_top_level = false;
                params = [ domain ]; result; fueled = false;
                applied_only = not kept }
        | _, Some _ | None, _ -> None)
      parameters
  in
  let cx = closure_cx ~placed:false cx in
  let region = if shape.in_region then Some (region_name top_level) else None in
  let functions = applied @ cx.functions in
  unfixed
    (add_values
       { cx with region; functions; loops_left = cx.loops_left - 1 }
       values)

(* What a loop that calls itself gives the call for its functions: each its
   own, in its place; its two of one type, exchanged; or, for each, its own or
   a new function that applies it. *)
type passing = Passes_on | Exchanges | Gives_new

let passing_gen parameters =
  let exchanges =
    match parameters with
    | [ (first : given_parameter); second ]
      when first.domain = second.domain && first.range = second.range ->
        [ (4, Exchanges) ]
    | _ -> []
  in
  Gen.oneof_list_weighted ([ (3, Passes_on); (3, Gives_new) ] @ exchanges)

(* The body of the loop [function_name] as a call of itself, given what
   [passing] says, until its count or its list ends, when it applies its
   functions.  Half the time the call is not in tail position: the functions
   are applied after it too, where what it gave is in scope.  The loop takes
   no region and carries nothing. *)
let loop_calling_itself_gen cx ~function_name ~groups ~passing shape
    (parameters : given_parameter list) =
  let level = top_level in
  let numbered index = binder_name level (iteration_number + index) in
  let element = numbered 0 and rest = numbered 1 and given_back = numbered 2 in
  let over =
    Option.get
      (named_as shape
         (if shape.walks then Passed (List shape.element) else Count))
  in
  let applying cx =
    applying_gen cx 1 ~level ~tag:applied_number parameters (fun cx ->
        exp_gen cx 1 shape.state)
  in
  let own (parameter : given_parameter) =
    Gen.return ([], name_exp parameter.name)
  in
  let function_gen cx index name =
    let mine, others =
      List.partition
        (fun (parameter : given_parameter) -> parameter.name = name)
        parameters
    in
    let parameter = List.hd mine in
    match (passing, others) with
    | Passes_on, _ | Exchanges, [] -> own parameter
    | Exchanges, other :: _ -> own other
    | Gives_new, _ ->
        let given () =
          given_gen cx 1 ~level
            ~tag:(call_stride + (argument_stride * index))
            ~cell:None ~parameters:mine ~kind:Any_function parameter.domain
            parameter.range
        in
        weighted_choice [ (3, given); (1, fun () -> own parameter) ]
  in
  let argument_gen cx index (name, argument) =
    let exp gen = Gen.map (fun exp -> ([], exp)) gen in
    match argument with
    | (Count | Passed _) when name = over ->
        Gen.return
          ( [],
            if shape.walks then name_exp rest
            else infix Infix.Minus (name_exp over) (int_literal 1) )
    | Given _ -> function_gen cx index name
    | Passed ty -> exp (exp_gen cx 1 ty)
    | Carried | Count ->
        invalid_arg "Program_gen: a loop that calls itself carries a value"
  in
  let again cx =
    let* arguments =
      Gen.flatten_list
        (List.mapi
           (fun index (name, argument) ->
             let+ decs, exp = argument_gen cx index (name, argument) in
             (name, (decs, exp)))
           shape.arguments)
    and* in_tail = Gen.bool in
    let given (name, _) = snd (List.assoc name arguments) in
    let call =
      let_exp
        (List.concat_map (fun (_, (decs, _)) -> decs) arguments)
        (List.fold_left
           (fun func group -> apply_exp func (List.map given group))
           (name_exp function_name) groups)
    in
    if in_tail then Gen.return call
    else
      let+ body = applying (add_values cx [ (given_back, shape.state) ]) in
      let_exp [ val_dec (name_pat given_back) call ] body
  in
  let* ended = applying cx in
  if shape.walks then
    let+ again = again (add_values cx [ (element, shape.element) ]) in
    let cons = Ast.Pat_cons { head = name_pat element; tail = name_pat rest } in
    case_exp (name_exp over)
      [ (node (Ast.Pat_list []), ended); (node cons, again) ]
  else
    let+ again = again cx in
    if_exp
      (infix Infix.Less_equal (name_exp over) (int_literal 0))
      ended again

(* The body of a loop that does not call itself, and the type it gives: an
   iteration that applies the functions, or a call of another loop, given a
   function that does. *)
let loop_body_gen cx shape parameters =
  let level = top_level in
  let named argument = name_exp (Option.get (named_as shape argument)) in
  let iterating () =
    let iterated =
      if shape.walks then
        Walked (named (Passed (List shape.element)), shape.element)
      else Counted (named Count)
    in
    let+ body =
      iteration_gen cx ~tag:iteration_number ~nested:false
        ~captured:(words (List.map snd shape.arguments))
        ~state:shape.state
        ~initial:(named (Passed shape.state))
        iterated
        (fun cx ->
          applying_gen cx 1 ~level ~tag:applied_number parameters (fun cx ->
              exp_gen cx 1 shape.state))
    in
    (body, Some shape.state)
  in
  let adapting () =
    let* loop = any_loop_gen cx in
    let+ decs, call =
      loop_call_gen cx 1 ~level ~tag:call_stride ~cell:None ~parameters
        ~kind:Any_function ~carried:(carried_ty_gen cx) loop
    in
    (let_exp decs call, loop.gives)
  in
  weighted_choice [ (3, iterating); (1, adapting) ]

let passing_on_prefix = "p"

(* A loop of the program's own: [fun h params = e], which applies the one or
   two functions it is given in an iteration, in a function it gives to
   another loop, or between calls of itself; one that passes them on to itself
   has a name of its own kind ([passing_on_prefix]). Its parameters come in
   any order, as one tuple, in two groups, or the last ones as those of a [fn]
   it gives, which would not see a region it takes. Now and then it keeps the
   functions, which are then values. *)
let loop_item_gen cx index =
  let* shape = loop_shape_gen cx in
  let parameters = given_parameters shape in
  let* passing =
    let carries = Option.is_some (named_as shape Carried) in
    if shape.in_region || shape.kept || carries then Gen.return None
    else Gen.option ~ratio:0.3 (passing_gen parameters)
  in
  let function_name =
    (if passing = Some Passes_on then passing_on_prefix else "h")
    ^ string_of_int index
  in
  let* first = Gen.int_range 1 (List.length shape.arguments) in
  let groups =
    List.filter
      (fun group -> group <> [])
      [ List.take first shape.arguments; List.drop first shape.arguments ]
  in
  let* body, gives =
    let cx = loop_body_cx cx shape parameters in
    match passing with
    | None -> loop_body_gen cx shape parameters
    | Some passing ->
        let+ body =
          loop_calling_itself_gen cx ~function_name ~groups ~passing shape
            parameters
        in
        (body, Some shape.state)
  in
  let pattern_gen index group =
    let+ pats =
      Gen.flatten_list
        (List.map
           (fun (name, argument) ->
             let+ ty = argument_ty_gen argument in
             node (Ast.Pat_constraint { pat = name_pat name; ty }))
           group)
    in
    if index = 0 && shape.in_region then
      tupled_pattern ~region:(region_name top_level) pats
    else tupled_pattern pats
  in
  let+ pats = Gen.flatten_list (List.mapi pattern_gen groups)
  and+ result_ty = result_ty_gen gives
  and+ gives_fn = Gen.bool in
  let params, result_ty, body =
    match pats with
    | [ first; last ] when gives_fn && not shape.in_region ->
        let body = node (Ast.Constraint { exp = body; ty = result_ty }) in
        ([ first ], None, node (Ast.Fn [ { pat = last; guard = None; body } ]))
    | _ -> (pats, Some result_ty, body)
  in
  let loop =
    { head = name_exp function_name; in_region = shape.in_region;
      groups = List.map (List.map snd) groups; gives;
      own_words =
        1 + width shape.state + passed_words (List.map snd shape.arguments) }
  in
  { dec = clauses_dec ~function_name ~params ~result_ty [ (None, body) ];
    binder = { binder_name = function_name; binder_ty = Loop_ty };
    after = { cx with loops = loop :: cx.loops } }

(* [fun main () = e]. *)
let main_item cx ty ~result_ty clause_body =
  { dec =
      clauses_dec ~function_name:"main"
        ~params:[ node (Ast.Pat_tuple []) ]
        ~result_ty:(Some result_ty)
        [ (None, clause_body) ];
    binder =
      { binder_name = "main";
        binder_ty = Function_ty { region = false; params = []; result = ty } };
    after = cx }

(* What a result of [main] shows of the variable [name] of type [ty], if a
   type of no object holds it: its value, what its ref holds, or its first
   element or a constant. *)
let shown_gen cx (name, ty) =
  let exp = name_exp name in
  let or_constant element read =
    Some
      (Gen.map
         (fun constant -> (read constant, element))
         (constant_gen cx element))
  in
  let first_of structure element =
    or_constant element (fun constant ->
        if_exp
          (infix Infix.Equal
             (apply_basis structure "length" [ exp ])
             (int_literal 0))
          constant
          (apply_basis structure "sub" [ exp; int_literal 0 ]))
  in
  match ty with
  | Integer _ | Float _ | Bool | Tuple _ | Data _ when allowed No_objects ty ->
      Some (Gen.return (exp, ty))
  | Text ->
      (* Its size, below zero where it orders after a constant. *)
      let size = apply "size" [ exp ] in
      Some
        (Gen.map
           (fun literal ->
             ( if_exp
                 (infix Infix.Less exp (node (Ast.Literal literal)))
                 size (apply "~" [ size ]),
               int_ty ))
           text_literal_gen)
  | Ref element when allowed No_objects element ->
      Some (Gen.return (apply "!" [ exp ], element))
  | List element when allowed No_objects element ->
      or_constant element (fun constant ->
          let first = binder_name top_level 0 in
          let tail = node Ast.Pat_wildcard in
          case_exp exp
            [ ( node (Ast.Pat_cons { head = name_pat first; tail }),
                name_exp first );
              (node Ast.Pat_wildcard, constant) ])
  | Array element when allowed No_objects element -> first_of "Array" element
  | Vector element when allowed No_objects element -> first_of "Vector" element
  | Integer _ | Float _ | Bool | Tuple _ | Data _ | Ref _ | List _ | Array _
  | Vector _ | Arrow _ ->
      None

(* [fun main () = let calls of a loop in e end], [e] mostly up to three of
   the values the calls left, so that what they computed shows; in a region
   now and then, so that a loop that takes one is called. *)
let looping_main_gen cx =
  let level = 5 in
  let* region =
    Gen.oneof_list_weighted [ (4, None); (1, Some (region_name level)) ]
  in
  let* depth = Gen.int_range 1 3 in
  let* decs, after, left = loop_calls_gen { cx with region } depth in
  let* shown = Gen.flatten_list (List.filter_map (shown_gen after) left) in
  let* shown = Gen.shuffle_list shown in
  let fits, _ =
    List.fold_left
      (fun (fits, words) (exp, ty) ->
        let words' = words + width ty in
        if List.length fits < 3 && words' <= max_call_words then
          ((exp, ty) :: fits, words')
        else (fits, words))
      ([], 0) shown
  in
  let drawn =
    let* ty = ty_gen ~floats:cx.floats ~objects:No_objects cx.datatypes 1 in
    let+ body = exp_gen after (depth - 1) ty in
    (body, ty)
  in
  let results =
    match fits with
    | [] -> drawn
    | [ one ] -> Gen.return one
    | several ->
        Gen.return
          (tuple_exp (List.map fst several), Tuple (List.map snd several))
  in
  let* body, ty = Gen.oneof_weighted [ (4, results); (1, drawn) ] in
  let+ result_ty = ast_ty_gen ty in
  let body = let_exp decs body in
  main_item cx ty ~result_ty
    (match region with
    | None -> body
    | Some region ->
        node (Ast.Region { region; limit = int_literal 4_096; body }))

(* [fun main () = e], [e] any expression. *)
let drawn_main_gen cx =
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
  main_item cx ty ~result_ty clause_body

(* The app's entry, [fun main () = e]: what [e] computes runs on the VM,
   not at build time as a top-level value does. *)
let main_item_gen cx =
  if cx.loops_left > 0 then
    weighted_choice
      [ (4, fun () -> looping_main_gen cx); (1, fun () -> drawn_main_gen cx) ]
  else drawn_main_gen cx

(* [count] declarations, then the entry [main]; [items] are the earlier
   ones, newest first. *)
let rec items_gen cx items count =
  let index = List.length items in
  if count = 0 then
    let+ last = main_item_gen cx in
    List.rev (last :: items)
  else
    let* item =
      Gen.oneof
        ([ function_item_gen cx index; value_item_gen cx index ]
        @
        if cx.loops_left > 0 then
          [ loop_item_gen cx index; loop_item_gen cx index ]
        else [])
    in
    items_gen item.after (item :: items) (count - 1)

(* A program whose expressions call loops [loops_left] deep. *)
let program_gen ~floats ~objects:object_kinds ~loops_left =
  let* datatype_count = Gen.int_range 0 3 in
  let* datatypes =
    datatypes_gen ~floats ~objects:object_kinds [] datatype_count
  in
  let* item_count = Gen.int_range (if loops_left > 0 then 1 else 0) 3 in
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
        locals = [];
        loops = [];
        loops_left }
      []
      item_count
  in
  { program = datatype_decs @ List.map (fun item -> item.dec) items;
    binders = List.map (fun item -> item.binder) items }

let generate ~floats ~objects =
  if objects then
    let* loops_left = Gen.oneof_list [ 0; max_loops_left; max_loops_left ] in
    program_gen ~floats ~objects:With_functions ~loops_left
  else program_gen ~floats ~objects:No_objects ~loops_left:0
