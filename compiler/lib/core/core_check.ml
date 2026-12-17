(* Core_check: checks a core program against the invariants of design 8,
   "Core IR", in one walk: the datatype declarations, then each function's
   parameters and body, a block's bindings in order.  Every check is a
   guard that raises the module's one exception, [Violation], at the first
   failure; the entry point [check] catches it and answers a result.

   Scope is a map passed down the walk, from a variable's number to the
   variable defined with it: a function starts with its parameters, a
   binding adds what it defines for the rest of its block, after its own
   computation is checked, a rule adds what its patterns bind for its body
   only, a join point its parameters for its block only, and a case of a
   switch the payload leaves it reads for its subtree only, so a variable
   never leaves its block or its function.  A use
   must be the very variable in scope (Core_name.same_var), and a datatype
   leaf, a callee or a constructor the very instance or function declared,
   so a number that two supplies both made cannot stand for another
   value.  One definition is a set the walk keeps for the whole program.
   A variable carries its type, so a use is at its definition's type, and
   the type checks compare each operand with what its place takes.
   Entry point: [check], at the end.  Callers: the stages that produce the
   IR, and their tests. *)

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

type invariant =
  | One_definition
  | Scope
  | Declared
  | Operand_type
  | Operation_type
  | Exact_leaves
  | Constant_range
  | Total_switch
  | Loop_called_once

type failure = { invariant : invariant; span : Span.t; what : string }

type t = Core_ir.program

exception Violation of failure

let invariant_name = function
  | One_definition -> "one definition"
  | Scope -> "scope"
  | Declared -> "declared"
  | Operand_type -> "operand type"
  | Operation_type -> "operation type"
  | Exact_leaves -> "exact leaves"
  | Constant_range -> "constant range"
  | Total_switch -> "total switch"
  | Loop_called_once -> "loop called once"

let fail invariant span what = raise (Violation { invariant; span; what })

(* The walk's state: the program's declarations, and the variables it has
   defined so far anywhere in the program. *)
type cx = {
  datatypes : Core_ir.datatype_declaration Datatype_map.t;
  functions : Core_ir.func Func_map.t;
  mutable defined : Var_set.t;
}

(* Guards on types and counts *)

let expect_type span ~what ~expected found =
  if not (Core_type.equal expected found) then
    fail Operand_type span
      (Printf.sprintf "%s: a leaf of type %s where %s is expected" what
         (Core_type.text found)
         (Core_type.text expected))

let expect_count span ~what ~expected found =
  if not (Int.equal expected found) then
    fail Exact_leaves span
      (Printf.sprintf "%s: %d leaves where its place takes %d" what found
         expected)

(* Declarations the walk looks up, each found only as the very value the
   program declares. *)

let declaration cx span datatype =
  match Datatype_map.find_opt datatype cx.datatypes with
  | Some (declaration : Core_ir.datatype_declaration)
    when Core_type.same_datatype declaration.declared datatype ->
      declaration
  | Some _ | None ->
      fail Declared span
        (Printf.sprintf "datatype %s is not declared"
           (Core_type.datatype_text datatype))

let check_leaf cx span leaf =
  match (leaf : Core_type.leaf) with
  | Integer _ | Bool | Char -> ()
  | Datatype datatype -> ignore (declaration cx span datatype)

let constructor_payload cx span ({ datatype; index } : Core_ir.constructor) =
  let constructors = (declaration cx span datatype).constructors in
  let found = if index < 0 then None else List.nth_opt constructors index in
  match found with
  | Some (constructor : Core_ir.constructor_declaration) ->
      constructor.payload_types
  | None ->
      fail Declared span
        (Printf.sprintf "constructor %d of datatype %s is not declared" index
           (Core_type.datatype_text datatype))

let callee cx span func =
  match Func_map.find_opt func cx.functions with
  | Some (declaration : Core_ir.func)
    when Core_name.same_func declaration.name func ->
      declaration
  | Some _ | None ->
      fail Declared span
        (Printf.sprintf "function %s is not declared"
           (Core_name.func_text func))

(* Definitions and uses *)

let define cx var =
  let span = Core_name.var_span var in
  if Var_set.mem var cx.defined then
    fail One_definition span
      (Printf.sprintf "%s is defined twice" (Core_name.var_text var));
  check_leaf cx span (Core_name.var_type var);
  cx.defined <- Var_set.add var cx.defined

let add_scope scope vars =
  List.fold_left (fun scope var -> Var_map.add var var scope) scope vars

(* [constant_type cx span constant] is the constant's type, once it is a
   value of that type. *)
let rec constant_type cx span (constant : Core_ir.constant) : Core_type.leaf
    =
  match constant with
  | Bool _ -> Bool
  | Char _ -> Char
  | Integer { integer; value } ->
      if not (Integer_arithmetic.fits integer value) then
        fail Constant_range span
          (Printf.sprintf "%s is not a value of %s" (Exact.to_string value)
             (Types.integer_name integer));
      Integer integer
  | Constructed { constructor; payload } ->
      let payload_types = constructor_payload cx span constructor in
      expect_count span ~what:"the constant's payload"
        ~expected:(List.length payload_types)
        (List.length payload);
      List.iter2
        (fun expected constant ->
          expect_type span ~what:"the constant's payload" ~expected
            (constant_type cx span constant))
        payload_types payload;
      Datatype constructor.datatype

(* [operand_type cx scope span operand] is the operand's type, once it is
   the variable in scope or a constant of its type. *)
let operand_type cx scope span (operand : Core_ir.operand) =
  match operand with
  | Constant constant -> constant_type cx span constant
  | Var var ->
      (match Var_map.find_opt var scope with
      | Some defined when Core_name.same_var defined var -> ()
      | Some _ | None ->
          fail Scope span
            (Printf.sprintf "%s is used outside the scope of its definition"
               (Core_name.var_text var)));
      Core_name.var_type var

(* [check_operands cx scope span ~what expected operands]: the operands
   are exactly the leaves [expected] gives the types of. *)
let check_operands cx scope span ~what expected operands =
  expect_count span ~what
    ~expected:(List.length expected)
    (List.length operands);
  List.iter2
    (fun expected operand ->
      expect_type span ~what ~expected (operand_type cx scope span operand))
    expected operands

let nullary_enumeration cx span datatype =
  List.for_all
    (fun (constructor : Core_ir.constructor_declaration) ->
      List.is_empty constructor.payload_types)
    (declaration cx span datatype).constructors

(* [operation_result ~nullary operation at] is the type of the leaf the
   operation defines at [at], or [None] where design 4 does not define the
   operation at that type; [nullary datatype] tells whether the instance
   is an enumeration whose constructors carry no payload. *)
let operation_result ~nullary (operation : Infix.operation)
    (at : Core_type.leaf) : Core_type.leaf option =
  match (operation, at) with
  | ( Arithmetic (Add | Subtract | Multiply | Floor_divide | Floor_modulo),
      Integer _ ) ->
      Some at
  | Ordering _, (Integer _ | Char) -> Some Bool
  | Equality _, (Integer _ | Char | Bool) -> Some Bool
  | Equality _, Datatype datatype ->
      if nullary datatype then Some Bool else None
  | Arithmetic Float_divide, (Integer _ | Bool | Char | Datatype _)
  | ( Arithmetic (Add | Subtract | Multiply | Floor_divide | Floor_modulo),
      (Bool | Char | Datatype _) )
  | Ordering _, (Bool | Datatype _) ->
      None

(* Decisions *)

let join_point span joins index =
  let found = if index < 0 then None else List.nth_opt joins index in
  match found with
  | Some (join : Core_ir.join) -> join
  | None ->
      fail Declared span
        (Printf.sprintf "a jump to join point %d, which the decision lacks"
           index)

(* [case_key case] is the value a case names as text: the constructor's
   index, or the scalar constant written in decimal or by name.  Two
   cases of one switch, whose types the walk has checked to be the
   subject's, name one value exactly when their keys are equal. *)
let case_key (case : Core_ir.case) =
  match case with
  | Constructor_case { constructor; _ }
  | Value_case { value = Constructed { constructor; _ }; _ } ->
      Int.to_string constructor.index
  | Value_case { value = Integer { value; _ }; _ } -> Exact.to_string value
  | Value_case { value = Bool b; _ } -> Bool.to_string b
  | Value_case { value = Char c; _ } -> Source_text.escaped_character c

(* [value_count cx span subject] is how many values a switch without a
   default must name: every constructor or both booleans.  An integer or
   a character switch always has a default, so it has no such count. *)
let value_count cx span (subject : Core_type.leaf) =
  match subject with
  | Bool -> Some 2
  | Datatype datatype ->
      Some (List.length (declaration cx span datatype).constructors)
  | Integer _ | Char -> None

let check_total cx span ~subject cases default =
  let keys = List.sort_uniq String.compare (List.map case_key cases) in
  if List.compare_length_with keys (List.length cases) <> 0 then
    fail Total_switch span "the switch names a value twice";
  match (default, value_count cx span subject) with
  | Some _, _ -> ()
  | None, Some count when List.compare_length_with keys count = 0 -> ()
  | None, (Some _ | None) ->
      fail Total_switch span
        "the switch has no default and its cases do not name every value"

(* [conversion_defined ~from ~into misfit]: design 4 converts between two
   different integer types, and between [char] and [u8], where every
   value fits, so only an integer conversion keeps the low bits. *)
let conversion_defined ~(from : Core_type.leaf) ~(into : Core_type.leaf)
    (misfit : Core_ir.misfit) =
  match (from, into) with
  | Integer _, Integer _ -> not (Core_type.equal from into)
  | Char, Integer U8 | Integer U8, Char -> misfit = Fault_overflow
  | Char, Integer (I8 | I16 | I32 | I64 | U16 | U32 | U64)
  | Integer (I8 | I16 | I32 | I64 | U16 | U32 | U64), Char
  | (Bool | Char | Datatype _), (Bool | Char | Datatype _)
  | Integer _, (Bool | Datatype _)
  | (Bool | Datatype _), Integer _ ->
      false

(* The type of a shift's count, a [word], and of the other operand of
   every other integer operation, the type the operation is at. *)
let right_operand_type (operation : Core_ir.integer_operation) at :
    Core_type.leaf =
  match operation with
  | Shift_left | Shift_right_logical | Shift_right_arithmetic -> Integer U32
  | Quotient | Remainder | And | Or | Xor -> Integer at

(* [scalar_signature ~nullary computation]: for an operation, an integer
   operation or a conversion, the types of its operands and the type of
   the leaf it defines, or what is wrong where it is not defined at its
   types; [None] for any other computation. *)
let scalar_signature ~nullary (computation : Core_ir.computation) =
  match computation with
  | Operation { operation; at; left = _; right = _ } -> (
      match operation_result ~nullary operation at with
      | Some gives -> Some (Ok ([ at; at ], gives))
      | None ->
          Some
            (Error
               (Printf.sprintf "the operation is not defined at %s"
                  (Core_type.text at))))
  | Integer_operation { operation; at; left = _; right = _ } ->
      Some (Ok ([ Integer at; right_operand_type operation at ], Integer at))
  | Convert { from; into; misfit; operand = _ } ->
      if conversion_defined ~from ~into misfit then Some (Ok ([ from ], into))
      else
        Some
          (Error
             (Printf.sprintf "no conversion from %s to %s%s"
                (Core_type.text from) (Core_type.text into)
                (match misfit with
                | Fault_overflow -> ""
                | Keep_low_bits -> " that keeps the low bits")))
  | Fault _ | Call _ | Construct _ | Match _ | Decide _ -> None

let operand_and_result_types datatypes computation =
  let nullary datatype =
    List.exists
      (fun (declaration : Core_ir.datatype_declaration) ->
        Core_type.same_datatype declaration.declared datatype
        && List.for_all
             (fun (constructor : Core_ir.constructor_declaration) ->
               List.is_empty constructor.payload_types)
             declaration.constructors)
      datatypes
  in
  scalar_signature ~nullary computation

(* The walk.  [result_types] is the types of the leaves a computation or a
   block must give. *)

let rec check_block cx scope span ~result_types (block : Core_ir.block) =
  let scope = List.fold_left (check_binding cx) scope block.bindings in
  check_operands cx scope span ~what:"the block's result" result_types
    block.result

and check_binding cx scope (binding : Core_ir.binding) =
  let result_types = List.map Core_name.var_type binding.defined in
  check_computation cx scope binding.span ~result_types binding.computation;
  List.iter (define cx) binding.defined;
  add_scope scope binding.defined

and check_computation cx scope span ~result_types
    (computation : Core_ir.computation) =
  match computation with
  | Operation { at; left; right; operation = _ } ->
      check_leaf cx span at;
      check_scalar cx scope span ~result_types computation [ left; right ]
  | Integer_operation { left; right; operation = _; at = _ } ->
      check_scalar cx scope span ~result_types computation [ left; right ]
  | Convert { operand; from = _; into = _; misfit = _ } ->
      check_scalar cx scope span ~result_types computation [ operand ]
  (* It never gives its leaves, so they may be of any declared type. *)
  | Fault Bounds -> List.iter (check_leaf cx span) result_types
  | Call { callee = func; arguments } ->
      let declaration = callee cx span func in
      let parameters = List.map Core_name.var_type declaration.parameters in
      check_operands cx scope span ~what:"the arguments" parameters arguments;
      check_gives span ~result_types declaration.results
  | Construct { constructor; payload } ->
      let payload_types = constructor_payload cx span constructor in
      check_operands cx scope span ~what:"the payload" payload_types payload;
      check_gives span ~result_types [ Datatype constructor.datatype ]
  | Match { subjects = _; rules = [] } ->
      fail Exact_leaves span "the match has no rule to give its leaves"
  | Match { subjects; rules } ->
      let subjects = List.map (operand_type cx scope span) subjects in
      List.iter (check_rule cx scope span ~subjects ~result_types) rules
  | Decide { joins; tree } ->
      List.iter (check_join cx scope span ~result_types) joins;
      check_tree cx scope span ~joins tree

(* An operation, an integer operation or a conversion, judged by the one
   statement of its types, [scalar_signature]. *)
and check_scalar cx scope span ~result_types computation operands =
  match
    scalar_signature ~nullary:(nullary_enumeration cx span) computation
  with
  | Some (Ok (operand_types, gives)) ->
      check_operands cx scope span ~what:"the operands" operand_types
        operands;
      check_gives span ~result_types [ gives ]
  | Some (Error what) -> fail Operation_type span what
  | None -> invalid_arg "Core_check.check_scalar: not a scalar computation"

(* A join point sees the enclosing block's scope and its parameters,
   nothing the tree defines. *)
and check_join cx scope span ~result_types (join : Core_ir.join) =
  List.iter (define cx) join.join_parameters;
  check_block cx
    (add_scope scope join.join_parameters)
    span ~result_types join.join_body

and check_tree cx scope span ~joins (tree : Core_ir.tree) =
  match tree with
  | Jump { join; arguments } ->
      let parameters = (join_point span joins join).join_parameters in
      check_operands cx scope span ~what:"the jump's arguments"
        (List.map Core_name.var_type parameters)
        arguments
  | Switch { subject; cases; default } ->
      let subject = operand_type cx scope span subject in
      List.iter (check_case cx scope span ~joins ~subject) cases;
      check_total cx span ~subject cases default;
      Option.iter (check_tree cx scope span ~joins) default

and check_case cx scope span ~joins ~subject (case : Core_ir.case) =
  match case with
  | Value_case { value; tree } ->
      (match subject with
      | Integer _ | Bool | Char -> ()
      | Datatype _ ->
          fail Operand_type span "a constant case on a datatype leaf");
      expect_type span ~what:"the case" ~expected:subject
        (constant_type cx span value);
      check_tree cx scope span ~joins tree
  | Constructor_case { constructor; fields; tree } ->
      expect_type span ~what:"the case" ~expected:subject
        (Datatype constructor.datatype);
      let payload_types = constructor_payload cx span constructor in
      expect_count span ~what:"the case's fields"
        ~expected:(List.length payload_types)
        (List.length fields);
      let read = List.filter_map Fun.id fields in
      List.iter2 (check_field span) payload_types fields;
      List.iter (define cx) read;
      check_tree cx (add_scope scope read) span ~joins tree

and check_field span expected (field : Core_name.var option) =
  Option.iter
    (fun var ->
      expect_type span ~what:(Core_name.var_text var) ~expected
        (Core_name.var_type var))
    field

and check_rule cx scope span ~subjects ~result_types (rule : Core_ir.rule) =
  expect_count span ~what:"the rule's patterns"
    ~expected:(List.length subjects)
    (List.length rule.patterns);
  let scope =
    List.fold_left2 (check_pattern cx span) scope subjects rule.patterns
  in
  check_block cx scope span ~result_types rule.body

and check_pattern cx span scope subject (pattern : Core_ir.pattern) =
  match pattern with
  | Pat_wildcard -> scope
  | Pat_constant constant ->
      expect_type span ~what:"the pattern" ~expected:subject
        (constant_type cx span constant);
      scope
  | Pat_constructor { constructor; payload } ->
      expect_type span ~what:"the pattern" ~expected:subject
        (Datatype constructor.datatype);
      let payload_types = constructor_payload cx span constructor in
      expect_count span ~what:"the payload pattern"
        ~expected:(List.length payload_types)
        (List.length payload);
      List.fold_left2 (check_pattern cx span) scope payload_types payload
  | Pat_bind { var; pattern } ->
      expect_type span ~what:(Core_name.var_text var) ~expected:subject
        (Core_name.var_type var);
      define cx var;
      check_pattern cx span (Var_map.add var var scope) subject pattern

(* [check_gives span ~result_types gives]: the binding defines exactly the
   leaves its computation gives. *)
and check_gives span ~result_types gives =
  expect_count span ~what:"the binding"
    ~expected:(List.length gives)
    (List.length result_types);
  List.iter2
    (fun given defined ->
      expect_type span ~what:"a defined leaf" ~expected:given defined)
    gives result_types

let check_function cx (func : Core_ir.func) =
  let span = Core_name.func_span func.name in
  List.iter (check_leaf cx span) func.results;
  List.iter (define cx) func.parameters;
  let scope = add_scope Var_map.empty func.parameters in
  check_block cx scope span ~result_types:func.results func.body

(* Declarations: each instance and function once; then every type a
   payload names is declared, so instances may refer to each other. *)

let declare_datatype datatypes (declaration : Core_ir.datatype_declaration) =
  let datatype = declaration.declared in
  if Datatype_map.mem datatype datatypes then
    fail One_definition
      (Core_type.datatype_span datatype)
      (Printf.sprintf "datatype %s is declared twice"
         (Core_type.datatype_text datatype));
  Datatype_map.add datatype declaration datatypes

let declare_function functions (func : Core_ir.func) =
  if Func_map.mem func.name functions then
    fail One_definition
      (Core_name.func_span func.name)
      (Printf.sprintf "function %s is declared twice"
         (Core_name.func_text func.name));
  Func_map.add func.name func functions

let check_payload_types cx (declaration : Core_ir.datatype_declaration) =
  let span = Core_type.datatype_span declaration.declared in
  List.iter
    (fun (constructor : Core_ir.constructor_declaration) ->
      List.iter (check_leaf cx span) constructor.payload_types)
    declaration.constructors

(* A loop function is called from exactly one place outside itself.
   [outside_calls functions caller block] lists the calls in [block], and
   in the blocks inside it, of a loop function other than [caller], with
   their spans. *)
let is_loop functions callee =
  match Func_map.find_opt callee functions with
  | Some (func : Core_ir.func) -> func.loop
  | None -> false

let rec outside_calls functions caller (block : Core_ir.block) =
  List.concat_map
    (fun (binding : Core_ir.binding) ->
      match binding.computation with
      | Call { callee; arguments = _ }
        when is_loop functions callee && not (Core_name.same_func callee caller)
        ->
          [ (callee, binding.span) ]
      | Match { rules; subjects = _ } ->
          List.concat_map
            (fun (rule : Core_ir.rule) -> outside_calls functions caller rule.body)
            rules
      | Decide { joins; tree = _ } ->
          List.concat_map
            (fun (join : Core_ir.join) ->
              outside_calls functions caller join.join_body)
            joins
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Construct _ ->
          [])
    block.bindings

(* [check_called_once calls func]: a loop function [func] is among the
   [calls] of loop functions from outside themselves exactly once. *)
let check_called_once calls (func : Core_ir.func) =
  let own = List.filter (fun (callee, _) -> Core_name.same_func callee func.name) calls in
  match own with
  | [ _ ] -> ()
  | [] ->
      fail Loop_called_once
        (Core_name.func_span func.name)
        (Printf.sprintf "loop function %s is never called outside itself"
           (Core_name.func_text func.name))
  | _ :: (_, span) :: _ ->
      fail Loop_called_once span
        (Printf.sprintf
           "loop function %s is called from a second place outside itself"
           (Core_name.func_text func.name))

let check_loop_calls functions (program : Core_ir.program) =
  let calls =
    List.concat_map
      (fun (func : Core_ir.func) -> outside_calls functions func.name func.body)
      program.functions
  in
  List.iter (check_called_once calls)
    (List.filter (fun (func : Core_ir.func) -> func.loop) program.functions)

let check_program (program : Core_ir.program) =
  let datatypes =
    List.fold_left declare_datatype Datatype_map.empty program.datatypes
  in
  let functions =
    List.fold_left declare_function Func_map.empty program.functions
  in
  let cx = { datatypes; functions; defined = Var_set.empty } in
  List.iter (check_payload_types cx) program.datatypes;
  List.iter (check_function cx) program.functions;
  check_loop_calls functions program

let check program =
  match check_program program with
  | () -> Ok program
  | exception Violation failure -> Error failure

let program validated = validated
