(* Eval: the reference evaluator; eval.mli states its contract.

   The walk.  [evaluate] dispatches an expression to one function per
   construct; [apply_function] applies a function value to its argument;
   [declaration] evaluates a declaration into a scope; [matches] is the
   pattern match, a quiet query.  Every stop (a language fault, a refusal,
   the depth bound, the step bound) raises [Stop_at] at its expression,
   and [program] catches it once per top-level declaration, which it
   adds.  A state a
   checked program never reaches (an unbound variable, a match no rule
   covers, an operand of the wrong shape) stops at the typing library's
   internal-error funnel, never with a value.

   Depth.  [depth] counts the evaluations open around an expression.  An
   operand, a component, a subject, a condition and a definition are
   evaluated at [depth + 1], since the host stack holds the evaluation
   that waits for them.  An expression in tail position is evaluated at
   [depth], by an OCaml tail call through [apply_function] and the rule
   and clause choosers, so it takes no host stack either.  Nothing may be
   evaluated in tail position inside an exception handler, which would
   keep the frame.  So that the depth bounds the host stack, each open
   evaluation holds a fixed number of host frames: a walk over the parts
   of one construct that evaluates them (components, fields) is a loop
   with an accumulator, never a recursion that keeps a frame per part.

   The first-order refusal.  Every value placed in data (a component, a
   field, a list element, a constructor's argument) passes [in_data],
   which refuses a function; a new way to build data must pass it too.

   Read next: Value (values), Integer_arithmetic (integer operations). *)

(* Deep enough for any recursion a process could make on a device, whose
   frames use far less than the evaluator's; shallow enough that the
   host stack OCaml grows for it stays within its default limit. *)
let max_depth = 100_000

type unsupported = Eval_types.unsupported

type stop = Eval_types.stop

type stopped = Eval_types.stopped

type binding = Eval_types.binding

type outcome = Eval_types.outcome

exception Stop_at of { stop : Eval_types.stop; at : Span.t }

let stop_at at stop = raise (Stop_at { stop; at })

(* The build-time step bound (design 8): the steps the evaluation of all
   the program's top-level values may take together, the Basis's
   included.  Each step does at most a fixed amount of work and
   allocation, up to the logarithm of the scope's size, so the figure
   bounds the build's time and the memory the evaluator holds; test_eval's
   "steps" cases hold the allocation of a step at 400 bytes.  One
   exception: a float literal is rounded from its text at every
   evaluation (tracker float_literal_converted_per_use). *)
let step_bound = 10_000_000

(* One evaluation's state: its bound and the steps it may still take. *)
type run = { bound : int; mutable steps_left : int }

let start bound = { bound; steps_left = bound }

let steps run = run.bound - run.steps_left

(* [charge run span count] takes [count] steps, or stops at [span] when
   fewer are left. *)
let charge run span count =
  if count > run.steps_left then stop_at span (Step_bound run.bound)
  else run.steps_left <- run.steps_left - count

let not_a span what =
  Internal_error.at span ("Eval: a value that is not " ^ what)

(* Values. *)

let unit = Value.Record []

let bool b =
  Value.Constructed
    { con = (if b then Constructor.bool_true else Constructor.bool_false);
      arg = None }

(* The label of a tuple's component at [index], from 0. *)
let position_label index = string_of_int (index + 1)

let positional items =
  List.mapi
    (fun index value -> { Ast.label = position_label index; value })
    items

let tuple components = Value.Record (positional components)

let cons head tail =
  Value.Constructed
    { con = Constructor.cons; arg = Some (tuple [ head; tail ]) }

let nil = Value.Constructed { con = Constructor.nil; arg = None }

(* The list of the elements, first first, built from its end by a loop. *)
let list_value (elements : Value.t Ast.field list) =
  List.fold_left
    (fun tail (element : Value.t Ast.field) -> cons element.value tail)
    nil
    (List.rev elements)

let truth span (value : Value.t) =
  match value with
  | Constructed { con; arg = None }
    when Constructor.equal con Constructor.bool_true ->
      true
  | Constructed { con; arg = None }
    when Constructor.equal con Constructor.bool_false ->
      false
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Function _ ->
      not_a span "a bool"

let record_fields span (value : Value.t) =
  match value with
  | Record fields -> fields
  | Integer _ | Float _ | Char _ | String _ | Constructed _ | Function _ ->
      not_a span "a record"

let field_value span (fields : 'a Ast.field list) label =
  let labeled (f : 'a Ast.field) = String.equal f.label label in
  match List.find_opt labeled fields with
  | Some field -> field.value
  | None -> Internal_error.at span "Eval: a record without the field selected"

(* Fields by label, for a record or tuple of any width. *)
module Label_map = Map.Make (String)

let label_map span (value : Value.t) =
  List.fold_left
    (fun map (field : Value.t Ast.field) ->
      Label_map.add field.label field.value map)
    Label_map.empty
    (record_fields span value)

(* The steps of finding fields by label, which a selection, a record
   pattern and a record expression take: one for each field and for each
   byte of its label, which a comparison may read. *)
let label_work (fields : 'a Ast.field list) =
  List.fold_left
    (fun work (field : 'a Ast.field) -> work + 1 + String.length field.label)
    0
    fields

let field_in span map label =
  match Label_map.find_opt label map with
  | Some value -> value
  | None -> Internal_error.at span "Eval: a record without the field matched"

(* The first-order refusal: a function value may not be placed in data. *)
let in_data span (value : Value.t) =
  match value with
  | Function _ -> stop_at span (Unsupported Function_in_data)
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _ -> value

(* The cell at the head of a list value. *)
type list_cell = Nil_cell | Cons_cell of { head : Value.t; tail : Value.t }

let list_cell span (value : Value.t) =
  match value with
  | Constructed { con; arg = None }
    when Constructor.equal con Constructor.nil ->
      Nil_cell
  | Constructed { con; arg = Some (Record [ head; tail ]) }
    when Constructor.equal con Constructor.cons ->
      Cons_cell { head = head.value; tail = tail.value }
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Function _ ->
      not_a span "a list"

(* Types: what an operation or a literal is at. *)

type scalar =
  | Integer_scalar of Types.integer
  | Char_scalar
  | Float_scalar of Types.float_format
  | Not_ordered  (** a type with no arithmetic or ordering *)

let scalar ty =
  match Types.view ty with
  | Constructed { tycon = Builtin (Integer integer); _ } ->
      Integer_scalar integer
  | Constructed { tycon = Builtin Char; _ } -> Char_scalar
  | Constructed { tycon = Builtin (Float format); _ } -> Float_scalar format
  | Constructed
      {
        tycon =
          Builtin (Bool | String | List | Option | Result | Ref) | Datatype _;
        _;
      }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Not_ordered

let first_component span domain =
  match Types.view domain with
  | Tuple [ operand; _ ] -> operand
  | Variable _ | Constructed _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at span "Eval: an operation not of a pair"

(* The operand type of an operation, a function of a pair of them. *)
let operand_type span ty =
  match Types.view ty with
  | Function { domain; _ } -> first_component span domain
  | Variable _ | Constructed _ | Tuple _ | Record _ ->
      Internal_error.at span "Eval: an operation that is not a function"

(* The labels of a record type in Types' label order. *)
let type_labels span ty =
  match Types.view ty with
  | Record fields -> List.map (fun (field : Types.field) -> field.label) fields
  | Tuple components ->
      List.mapi (fun index _ -> position_label index) components
  | Variable _ | Constructed _ | Function _ ->
      Internal_error.at span "Eval: a record expression not of a record type"

(* Literals. *)

let integer_literal span ty ~negative magnitude =
  match scalar ty with
  | Integer_scalar integer -> (
      match Integer_arithmetic.literal integer ~negative magnitude with
      | Some n -> n
      | None -> Internal_error.at span "Eval: an integer literal out of range")
  | Char_scalar | Float_scalar _ | Not_ordered ->
      Internal_error.at span "Eval: an integer literal not of an integer type"

(* The compiler's own decimal conversion, which typing already ran on this
   literal to refuse one that rounds to an infinity. *)
let float_literal span ty text =
  match scalar ty with
  | Float_scalar format -> (
      match Float_literal.round format text with
      | Some pattern -> pattern
      | None -> Internal_error.at span "Eval: a float literal typing refuses")
  | Integer_scalar _ | Char_scalar | Not_ordered ->
      Internal_error.at span "Eval: a float literal not of a float type"

let literal_value span ty (literal : Ast.literal) : Value.t =
  match literal with
  | Int { negative; magnitude } ->
      Integer (integer_literal span ty ~negative magnitude)
  | Word magnitude ->
      Integer (integer_literal span ty ~negative:false magnitude)
  | Char c -> Char c
  | String s -> String s
  | Real text -> Float (float_literal span ty text)

(* Operations: design 4's [=] on scalars, arithmetic and ordering. *)

let operands span (arg : Value.t) =
  match arg with
  | Record [ a; b ] -> (a.value, b.value)
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Function _ ->
      not_a span "a pair"

let integer_of span (value : Value.t) =
  match value with
  | Integer n -> n
  | Float _ | Char _ | String _ | Record _ | Constructed _ | Function _ ->
      not_a span "an integer"

let float_of span (value : Value.t) =
  match value with
  | Float pattern -> pattern
  | Integer _ | Char _ | String _ | Record _ | Constructed _ | Function _ ->
      not_a span "a float"

(* A float that typing gave [format]; one of the other format is a typing
   or elaboration mistake.  Float_arithmetic checks its own operands, so
   only the primitives that read a pattern elsewhere check here. *)
let float_at span format value =
  let pattern = float_of span value in
  if Float_pattern.format pattern <> format then
    Internal_error.at span "Eval: a float of the other format";
  pattern

let char_of span (value : Value.t) =
  match value with
  | Char c -> c
  | Integer _ | Float _ | String _ | Record _ | Constructed _ | Function _ ->
      not_a span "a char"

let string_of span (value : Value.t) =
  match value with
  | String s -> s
  | Integer _ | Float _ | Char _ | Record _ | Constructed _ | Function _ ->
      not_a span "a string"

(* [=] compares the scalars typing admits it on: integers, characters,
   nullary constructors (bool and every nullary enum) and unit. *)
let nullary_of span (value : Value.t) =
  match value with
  | Constructed { con; arg = None } -> con
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Function _ ->
      not_a span "a constructor without an argument"

let is_unit span (value : Value.t) =
  match value with
  | Record [] -> true
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Function _ ->
      not_a span "unit"

let scalar_equal span (a : Value.t) b =
  match a with
  | Integer x -> Exact.equal x (integer_of span b)
  | Char x -> Source_text.compare_character x (char_of span b) = 0
  | Constructed { con; arg = None } -> Constructor.equal con (nullary_of span b)
  | Record [] -> is_unit span b
  | Float _ | String _ | Record _ | Constructed _
  | Function _ -> not_a span "a scalar"

let integer_result span (result : (Exact.t, Integer_arithmetic.fault) result) =
  match result with
  | Ok n -> Value.Integer n
  | Error (fault : Integer_arithmetic.fault) ->
      let fault : Eval_types.fault =
        match fault with
        | Overflow -> Overflow
        | Divide_by_zero -> Divide_by_zero
      in
      stop_at span (Fault fault)

let arithmetic span operand operation a b =
  match scalar operand with
  | Integer_scalar integer ->
      integer_result
        span
        (Integer_arithmetic.arithmetic
           integer
           operation
           (integer_of span a)
           (integer_of span b))
  | Float_scalar format ->
      Float
        (Float_arithmetic.arithmetic
           format
           operation
           (float_of span a)
           (float_of span b))
  | Char_scalar | Not_ordered ->
      Internal_error.at span "Eval: arithmetic on a type that has none"

(* [ordering] holds of two totally ordered values whose [compare] gave
   [comparison]. *)
let holds_for_comparison (ordering : Infix.ordering) comparison =
  match ordering with
  | Less_than -> comparison < 0
  | Greater_than -> comparison > 0
  | Less_or_equal -> comparison <= 0
  | Greater_or_equal -> comparison >= 0

(* Integers and characters are totally ordered; floats are not, as a NaN
   is unordered with everything (Float_arithmetic.holds). *)
let ordered span ordering operand a b =
  match scalar operand with
  | Integer_scalar _ ->
      holds_for_comparison ordering
        (Exact.compare (integer_of span a) (integer_of span b))
  | Char_scalar ->
      holds_for_comparison ordering
        (Source_text.compare_character (char_of span a) (char_of span b))
  | Float_scalar format ->
      Float_arithmetic.holds format ordering (float_of span a)
        (float_of span b)
  | Not_ordered ->
      Internal_error.at span "Eval: ordering on a type that has none"

let operation_result span (operation : Infix.operation) operand arg =
  let a, b = operands span arg in
  match operation with
  | Equality Equal_to -> bool (scalar_equal span a b)
  | Equality Not_equal_to -> bool (not (scalar_equal span a b))
  | Arithmetic arithmetic_operation ->
      arithmetic span operand arithmetic_operation a b
  | Ordering ordering -> bool (ordered span ordering operand a b)

(* Primitives (design 8, "Primitives"): the value of each, and whether
   build-time evaluation may run it, by total matches over the closed
   set. *)

(* Design 8, "What may run": every primitive here computes its result
   from its operands alone, or faults. *)
let at_build_time : Primitive.t -> bool = function
  | Overloaded (Operator _ | Negate | Absolute) -> true
  | Named
      ( Quotient _ | Remainder _ | Bitwise _ | Complement _ | Shift _
      | Convert _ | Char_to_u8 | U8_to_char | Bounds_fault | Float_equal _
      | Float_to_bits _ | Float_of_bits _ | Float_convert _
      | Integer_to_float _ | Float_to_integer _ ) ->
      true

let function_domain span ty =
  match Types.view ty with
  | Function { domain; _ } -> domain
  | Variable _ | Constructed _ | Tuple _ | Record _ ->
      Internal_error.at span "Eval: a primitive that is not a function"

(* [~] or [abs] at the type of its argument: the integer operation, which
   may fault, or the float one, a bit operation on the pattern. *)
let sign_operation span ty arg integer_operation float_operation =
  match scalar (function_domain span ty) with
  | Integer_scalar integer ->
      integer_result span (integer_operation integer (integer_of span arg))
  | Float_scalar format ->
      Value.Float (float_operation format (float_of span arg))
  | Char_scalar | Not_ordered ->
      Internal_error.at span "Eval: a sign operation on a non-number"

let overload_result span (overload : Overload.t) ty arg =
  match overload with
  | Operator operation ->
      operation_result span operation (operand_type span ty) arg
  | Negate ->
      sign_operation span ty arg Integer_arithmetic.negate
        Float_arithmetic.negate
  | Absolute ->
      sign_operation span ty arg Integer_arithmetic.absolute
        Float_arithmetic.absolute

let integer_pair span arg =
  let a, b = operands span arg in
  (integer_of span a, integer_of span b)

let option_value (content : Value.t option) : Value.t =
  match content with
  | Some value -> Constructed { con = Constructor.some; arg = Some value }
  | None -> Constructed { con = Constructor.none; arg = None }

(* Design 4's conversion naming rule: a value that does not fit the
   target type faults with [Overflow], is [NONE], or keeps its low
   bits. *)
let conversion span (into : Types.integer) (misfit : Primitive.misfit) n =
  let fits = Integer_arithmetic.fits into n in
  match misfit with
  | Fault_overflow ->
      if fits then Value.Integer n else stop_at span (Fault Overflow)
  | None_option -> option_value (if fits then Some (Integer n) else None)
  | Keep_low_bits -> Integer (Integer_arithmetic.truncate into n)

let named_result span (named : Primitive.named) arg : Value.t =
  match named with
  | Quotient at ->
      let a, b = integer_pair span arg in
      integer_result span (Integer_arithmetic.quotient at a b)
  | Remainder at ->
      let a, b = integer_pair span arg in
      integer_result span (Integer_arithmetic.remainder at a b)
  | Bitwise { operation; at } ->
      let a, b = integer_pair span arg in
      Integer (Integer_arithmetic.bitwise at operation a b)
  | Complement at ->
      Integer (Integer_arithmetic.complement at (integer_of span arg))
  | Shift { shift; at } ->
      let a, count = integer_pair span arg in
      Integer (Integer_arithmetic.shift at shift a count)
  | Convert { into; misfit; from = _ } ->
      conversion span into misfit (integer_of span arg)
  | Char_to_u8 ->
      Integer (Exact.of_int (Source_text.ordinal (char_of span arg)))
  | U8_to_char -> (
      match
        Option.bind
          (Exact.to_small_int (integer_of span arg))
          Source_text.of_ordinal
      with
      | Some c -> Char c
      | None -> Internal_error.at span "Eval: a u8 outside 0 to 255")
  | Bounds_fault -> stop_at span (Fault Bounds)
  | Float_equal format ->
      let a, b = operands span arg in
      bool
        (Float_arithmetic.equal format (float_of span a) (float_of span b))
  | Float_to_bits format ->
      let pattern = float_at span format arg in
      Integer (Exact.of_unsigned_int64 (Float_pattern.bits pattern))
  | Float_of_bits format ->
      Float
        (Float_pattern.of_bits format (Exact.low_bits (integer_of span arg)))
  | Float_convert { from; into } ->
      Float (Float_arithmetic.convert ~from ~into (float_of span arg))
  | Integer_to_float { into; from = _ } ->
      Float (Float_rounding.of_integer into (integer_of span arg))
  | Float_to_integer { from; into; rounding } -> (
      (* Design 4: a NaN, an infinity and a value that does not fit all
         fault with [Overflow]. *)
      match Float_rounding.to_integer rounding (float_at span from arg) with
      | Some n when Integer_arithmetic.fits into n -> Integer n
      | Some _ | None -> stop_at span (Fault Overflow))

let primitive_result span (primitive : Primitive.t) ty arg =
  if not (at_build_time primitive) then
    stop_at span (Unsupported (Primitive_at_build_time primitive));
  match primitive with
  | Overloaded overload -> overload_result span overload ty arg
  | Named named -> named_result span named arg

(* Patterns: [matches pat value scope] is [scope] with the binders of [pat]
   bound, when [value] matches it. *)

(* A literal pattern matches the value its literal denotes. *)
let same_literal span (denoted : Value.t) value =
  match denoted with
  | Integer n -> Exact.equal n (integer_of span value)
  | Char c -> Source_text.compare_character c (char_of span value) = 0
  | String s -> Source_text.compare s (string_of span value) = 0
  | Float _ | Record _ | Constructed _ | Function _ -> not_a span "a literal"

let literal_matches (pat : Typed_tree.pat) literal value =
  same_literal pat.span (literal_value pat.span pat.ty literal) value

(* A literal pattern counts its own step and, for a string, one more for
   each byte the comparison may read. *)
let literal_work (literal : Ast.literal) =
  match literal with
  | String s -> Source_text.length s
  | Int _ | Word _ | Char _ | Real _ -> 0

(* Each pattern node matched counts a step; a tuple or record pattern
   also the label work of the value's fields, which [label_map] reads. *)
let rec matches run (pat : Typed_tree.pat) (value : Value.t) scope =
  charge run pat.span 1;
  match pat.desc with
  | Pat_wildcard -> Some scope
  | Pat_bind var -> Some (Binder_map.add var value scope)
  | Pat_as { var; pat = inner } ->
      matches run inner value (Binder_map.add var value scope)
  | Pat_literal literal ->
      charge run pat.span (literal_work literal);
      if literal_matches pat literal value then Some scope else None
  | Pat_con { con; arg } -> constructor_matches run pat con arg value scope
  | Pat_tuple pats ->
      fields_match run pat.span (positional pats) (fields_of run pat value) scope
  | Pat_record fields ->
      fields_match run pat.span fields (fields_of run pat value) scope
  | Pat_list pats -> list_matches run pat.span pats value scope

and fields_of run (pat : Typed_tree.pat) value =
  charge run pat.span (label_work (record_fields pat.span value));
  label_map pat.span value

and constructor_matches run pat con arg value scope =
  match (value : Value.t) with
  | Constructed { con = found; arg = found_arg } ->
      if Constructor.equal con found then
        argument_matches run pat arg found_arg scope
      else None
  | Integer _ | Float _ | Char _ | String _ | Record _ | Function _ ->
      not_a pat.span "constructed"

and argument_matches run pat arg found scope =
  match (arg, found) with
  | None, None -> Some scope
  | Some arg_pat, Some value -> matches run arg_pat value scope
  | None, Some _ | Some _, None ->
      Internal_error.at pat.span "Eval: a constructor with another argument"

and fields_match run span (pats : Typed_tree.pat Ast.field list) map scope =
  match pats with
  | [] -> Some scope
  | pat :: rest ->
      Option.bind
        (matches run pat.value (field_in span map pat.label) scope)
        (fields_match run span rest map)

and list_matches run span pats value scope =
  match (pats, list_cell span value) with
  | [], Nil_cell -> Some scope
  | pat :: rest, Cons_cell { head; tail } ->
      Option.bind (matches run pat head scope) (fun scope ->
          list_matches run span rest tail scope)
  | [], Cons_cell _ | _ :: _, Nil_cell -> None

let rec params_match run span (params : Typed_tree.pat list) arguments scope =
  match (params, arguments) with
  | [], [] -> Some scope
  | pat :: params_rest, argument :: arguments_rest ->
      Option.bind (matches run pat argument scope) (fun scope ->
          params_match run span params_rest arguments_rest scope)
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at span "Eval: a clause with another number of parameters"

(* The binders of a pattern, left to right. *)
let rec pattern_binders (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_literal _ -> []
  | Pat_bind var -> [ var ]
  | Pat_as { var; pat = inner } -> var :: pattern_binders inner
  | Pat_con { arg = None; _ } -> []
  | Pat_con { arg = Some inner; _ } -> pattern_binders inner
  | Pat_tuple pats | Pat_list pats -> List.concat_map pattern_binders pats
  | Pat_record fields ->
      List.concat_map
        (fun (field : Typed_tree.pat Ast.field) -> pattern_binders field.value)
        fields

let lookup span var scope =
  match Binder_map.find_opt var scope with
  | Some value -> value
  | None -> Internal_error.at span "Eval: a variable bound nowhere"

let find_function span name (group : Typed_tree.function_binding list) =
  match
    List.find_opt
      (fun (f : Typed_tree.function_binding) -> Value_var.equal f.var name)
      group
  with
  | Some binding -> binding
  | None -> Internal_error.at span "Eval: a function missing from its group"

(* How many curried arguments a function of a group takes: its clauses'
   parameters, the same in every clause. *)
let arity span (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | clause :: _ -> List.length clause.desc.params
  | [] -> Internal_error.at span "Eval: a function without a clause"

(* A [fun] group's functions bound in the scope around it; each, when
   applied, binds the group again, which makes them recursive.  It counts
   one step for each function it binds. *)
let group_scope run span (group : Typed_tree.function_binding list) env =
  charge run span (List.length group);
  List.fold_left
    (fun scope (f : Typed_tree.function_binding) ->
      Binder_map.add
        f.var
        (Value.Function (Recursive { group; env; name = f.var; supplied = [] }))
        scope)
    env
    group

(* The walk: SML's dynamic semantics, one function per construct.  Each
   expression evaluated counts one step. *)

let rec evaluate run depth env (exp : Typed_tree.exp) : Value.t =
  if depth > max_depth then stop_at exp.span Too_deep;
  charge run exp.span 1;
  match exp.desc with
  | Literal literal -> literal_value exp.span exp.ty literal
  | Var var -> lookup exp.span var env
  | Con con -> constructor_value con
  | Operation primitive ->
      Function (Primitive_function { primitive; ty = exp.ty })
  | Tuple exps -> Record (evaluated_fields run depth env (positional exps))
  | Select { label; record } ->
      let fields =
        record_fields exp.span (evaluate run (depth + 1) env record)
      in
      charge run exp.span (label_work fields);
      field_value exp.span fields label
  | Record fields -> record_value run depth env exp fields
  | Sequence exps -> sequence run depth env exps
  | List exps -> list_value (evaluated_fields run depth env (positional exps))
  | Let { decs; body } ->
      evaluate run depth (declarations run depth env decs) body
  | Apply { func; arg } -> application run depth env exp.span func arg
  | Andalso { left; right } -> conjunction run depth env left right
  | Orelse { left; right } -> disjunction run depth env left right
  | If { condition; consequent; alternative } ->
      conditional run depth env condition consequent alternative
  | While { condition; body } -> loop run depth env condition body
  | Case { subject; rules } ->
      let value = evaluate run (depth + 1) env subject in
      choose_rule run depth env exp.span rules value
  | Fn rules -> Function (Closure { rules; env })

and constructor_value (con : Constructor.t) : Value.t =
  if con.has_argument then Function (Constructor_function con)
  else Constructed { con; arg = None }

(* Each field, left to right, by a loop; none may be a function. *)
and evaluated_fields run depth env (fields : Typed_tree.exp Ast.field list) =
  let rec gather (fields : Typed_tree.exp Ast.field list) evaluated =
    match fields with
    | [] -> List.rev evaluated
    | field :: rest ->
        let exp = field.value in
        let value = in_data exp.span (evaluate run (depth + 1) env exp) in
        gather rest ({ field with value } :: evaluated)
  in
  gather fields []

(* The fields in source order, which is the order of evaluation, then
   placed in the type's label order. *)
and record_value run depth env exp fields =
  let in_source_order = evaluated_fields run depth env fields in
  charge run exp.span (label_work in_source_order);
  let map = label_map exp.span (Value.Record in_source_order) in
  Record
    (List.map
       (fun label -> { Ast.label; value = field_in exp.span map label })
       (type_labels exp.span exp.ty))

and sequence run depth env exps =
  match exps with
  | [] -> Internal_error.unlocated "Eval: an empty sequence"
  | [ last ] -> evaluate run depth env last
  | exp :: rest ->
      let _ : Value.t = evaluate run (depth + 1) env exp in
      sequence run depth env rest

(* SML evaluates the function before its argument. *)
and application run depth env span func arg =
  let func_value = evaluate run (depth + 1) env func in
  let arg_value = evaluate run (depth + 1) env arg in
  match func_value with
  | Function func -> apply_function run depth span func arg_value
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _ ->
      not_a span "a function"

and conjunction run depth env left right =
  if truth left.span (evaluate run (depth + 1) env left) then
    evaluate run depth env right
  else bool false

and disjunction run depth env left right =
  if truth left.span (evaluate run (depth + 1) env left) then bool true
  else evaluate run depth env right

and conditional run depth env condition consequent alternative =
  if truth condition.span (evaluate run (depth + 1) env condition) then
    evaluate run depth env consequent
  else evaluate run depth env alternative

and loop run depth env condition body =
  if truth condition.span (evaluate run (depth + 1) env condition) then begin
    let _ : Value.t = evaluate run (depth + 1) env body in
    loop run depth env condition body
  end
  else unit

and apply_function run depth span (func : Value.func) arg =
  match func with
  | Closure { rules; env } -> choose_rule run depth env span rules arg
  | Recursive { group; env; name; supplied } ->
      apply_recursive run depth span ~group ~env ~name ~supplied arg
  | Constructor_function con ->
      Constructed { con; arg = Some (in_data span arg) }
  | Primitive_function { primitive; ty } ->
      primitive_result span primitive ty arg

(* A curried function collects its arguments, one step for each held and
   for each function of its group it looks through; with the last, its
   clauses are matched against all of them, in its group bound again. *)
and apply_recursive run depth span ~group ~env ~name ~supplied arg =
  charge run span (List.length supplied + List.length group);
  let binding = find_function span name group in
  let arity = arity span binding in
  charge run span arity;
  let arguments = supplied @ [ arg ] in
  if List.length arguments < arity then
    Function (Recursive { group; env; name; supplied = arguments })
  else
    choose_clause
      run
      depth
      (group_scope run span group env)
      span
      binding.clauses
      arguments

(* The first rule whose pattern matches wins. *)
and choose_rule run depth env span (rules : Typed_tree.rule list) value =
  match rules with
  | [] -> Internal_error.at span "Eval: a value no rule matches"
  | rule :: rest -> (
      match matches run rule.pat value env with
      | Some scope -> evaluate run depth scope rule.body
      | None -> choose_rule run depth env span rest value)

and choose_clause run depth env span clauses arguments =
  match clauses with
  | [] -> Internal_error.at span "Eval: arguments no clause matches"
  | (clause : Typed_tree.clause Ast.node) :: rest -> (
      match params_match run clause.span clause.desc.params arguments env with
      | Some scope -> evaluate run depth scope clause.desc.clause_body
      | None -> choose_clause run depth env span rest arguments)

and declarations run depth env decs =
  List.fold_left (declaration run depth) env decs

(* Each declaration counts one step, and a [fun] group one for each of
   its functions. *)
and declaration run depth env (dec : Typed_tree.dec) =
  charge run dec.span 1;
  match dec.desc with
  | Val bindings -> value_bindings run depth env bindings
  | Fun { functions; _ } -> group_scope run dec.span functions env
  | Datatype _ | Abbreviation | Open -> env
  | Local { hidden; visible } ->
      declarations run depth (declarations run depth env hidden) visible

(* [val p1 = e1 and p2 = e2]: each definition in the scope before the
   declaration, left to right, its pattern bound in the scope after. *)
and value_bindings run depth env bindings =
  List.fold_left (bind_value run depth env) env bindings

and bind_value run depth env scope (binding : Typed_tree.val_binding) =
  let value = evaluate run (depth + 1) env binding.definition in
  match matches run binding.pattern value scope with
  | Some bound -> bound
  | None ->
      Internal_error.at binding.pattern.span "Eval: a val pattern that fails"

(* The entry. *)

(* The binders a top-level declaration makes visible, in source order. *)
let rec visible_binders (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.concat_map
        (fun (binding : Typed_tree.val_binding) ->
          pattern_binders binding.pattern)
        bindings
  | Fun { functions; _ } ->
      List.map (fun (f : Typed_tree.function_binding) -> f.var) functions
  | Datatype _ | Abbreviation | Open -> []
  | Local { visible; _ } -> List.concat_map visible_binders visible

let visible_bindings scope dec =
  List.map
    (fun var : binding -> { var; value = lookup dec.Ast.span var scope })
    (visible_binders dec)

let rec top_level run env decs (earlier : binding list) : outcome =
  match decs with
  | [] -> { bindings = List.rev earlier; stopped = None; steps = steps run }
  | (dec : Typed_tree.dec) :: rest -> (
      match declaration run 0 env dec with
      | exception Stop_at { stop; at } ->
          { bindings = List.rev earlier;
            stopped = Some { stop; at; declaration = dec.span };
            steps = steps run }
      | scope ->
          top_level
            run
            scope
            rest
            (List.rev_append (visible_bindings scope dec) earlier))

let program ?(step_bound = step_bound) typed =
  top_level (start step_bound) Binder_map.empty typed []

(* Text. *)

let describe_unsupported (unsupported : unsupported) =
  match unsupported with
  | Function_in_data ->
      "a function value inside a tuple, record, list or constructor, which \
       the evaluator does not run yet"
  | Primitive_at_build_time primitive ->
      Printf.sprintf
        "`%s`, which build-time evaluation may not run"
        (Primitive.spelling primitive)

let describe_stop ({ stop; at; declaration } : stopped) =
  let why =
    match stop with
    | Fault Overflow -> "fault Overflow"
    | Fault Divide_by_zero -> "fault DivideByZero"
    | Fault Bounds -> "fault Bounds"
    | Unsupported unsupported ->
        "unsupported: " ^ describe_unsupported unsupported
    | Too_deep ->
        Printf.sprintf "more than %d evaluations open at once" max_depth
    | Step_bound bound ->
        Printf.sprintf
          "more than %d steps, the build-time step bound of all top-level \
           values together (do less work at build time, or compute the \
           value in the process)"
          bound
  in
  Printf.sprintf
    "%s at %s, in the declaration at %s"
    why
    (Span.describe at)
    (Span.describe declaration)
