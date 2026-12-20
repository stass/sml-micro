(* The checker of the SSA form.  It first
   reads the program's declarations, then checks each function: that its
   labels name its blocks and every block is reachable from the entry,
   then, walking the dominator tree from the entry, each block with the
   values its dominators define in scope.  The walk stops at the first
   failure, raised as [Violation] and returned by [check]. *)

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

module Int_map = Map.Make (Int)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

type invariant =
  | One_definition
  | Dominance
  | Declared
  | Leaf_computation
  | Exact_edges
  | Exact_leaves
  | One_entry
  | Contents
  | Operand_type
  | Operation_type
  | Constant_range
  | Total_switch
  | Reachable

type failure = { invariant : invariant; span : Span.t; what : string }

(* A program the checker accepted is the program itself; the abstract type
   in the interface is what makes the verdict the only way to one. *)
type t = Ssa_ir.program

exception Violation of failure

let invariant_name = function
  | One_definition -> "one definition"
  | Dominance -> "dominance"
  | Declared -> "declared"
  | Leaf_computation -> "leaf computation"
  | Exact_edges -> "exact edges"
  | Exact_leaves -> "exact leaves"
  | One_entry -> "one entry"
  | Contents -> "contents"
  | Operand_type -> "operand type"
  | Operation_type -> "operation type"
  | Constant_range -> "constant range"
  | Total_switch -> "total switch"
  | Reachable -> "reachable"

let fail invariant span what = raise (Violation { invariant; span; what })

(* The walk's state: the program's declarations, the constant objects
   declared so far, and the values it has defined so far anywhere in the
   program. *)
type cx = {
  datatype_list : Core_ir.datatype_declaration list;
  datatypes : Core_ir.datatype_declaration Datatype_map.t;
  functions : Ssa_ir.func Func_map.t;
  mutable objects : Core_ir.constant_object Int_map.t;
  mutable defined : Var_set.t;
}

(* The values in scope at a point: those its dominators define, each found
   only as the very value its definition made. *)
type scope = Core_name.var Var_map.t

(* Guards on types and counts *)

let expect_type invariant span ~what ~expected found =
  if not (Core_type.equal expected found) then
    fail invariant span
      (Printf.sprintf "%s: a leaf of type %s where %s is expected" what
         (Core_type.text found)
         (Core_type.text expected))

let expect_count invariant span ~what ~expected found =
  if not (Int.equal expected found) then
    fail invariant span
      (Printf.sprintf "%s: %d leaves where its place takes %d" what found
         expected)

(* Declarations *)

let declaration cx span datatype =
  match Datatype_map.find_opt datatype cx.datatypes with
  | Some (declaration : Core_ir.datatype_declaration)
    when Core_type.same_datatype declaration.declared datatype ->
      declaration
  | Some _ | None ->
      fail Declared span
        (Printf.sprintf "datatype %s is not declared"
           (Core_type.datatype_text datatype))

let rec check_leaf cx span (leaf : Core_type.leaf) =
  match leaf with
  | Integer _ | Float _ | Bool | Char -> ()
  | Datatype datatype -> ignore (declaration cx span datatype)
  | Function { parameters; results; _ } ->
      List.iter (check_leaf cx span) parameters;
      List.iter (check_leaf cx span) results
  | Ref held | Array held | Vector held -> List.iter (check_leaf cx span) held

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

(* The entry block of a function, whose parameters are the function's. *)
let entry span (func : Ssa_ir.func) =
  match func.blocks with
  | entry :: _ -> entry
  | [] ->
      fail Declared span
        (Printf.sprintf "function %s has no entry block"
           (Core_name.func_text func.name))

let callee cx span func =
  match Func_map.find_opt func cx.functions with
  | Some (declaration : Ssa_ir.func)
    when Core_name.same_func declaration.name func ->
      declaration
  | Some _ | None ->
      fail Declared span
        (Printf.sprintf "function %s is not declared"
           (Core_name.func_text func))

let parameter_types span func =
  List.map Core_name.var_type (entry span func).parameters

(* [expect_role span ~closure func]: a call that names [func] passes a
   closure of it ([closure]) exactly where [func] is closure code. *)
let expect_role span ~closure (func : Ssa_ir.func) =
  match (func.role, closure) with
  | Direct, false | Closure _, true -> ()
  | Direct, true ->
      fail One_entry span
        (Printf.sprintf "a call passes a closure to %s, which is direct code"
           (Core_name.func_text func.name))
  | Closure _, false ->
      fail One_entry span
        (Printf.sprintf "a plain call of %s, which is closure code, passes no closure"
           (Core_name.func_text func.name))

(* The type of a closure of [func]: a function value of its own
   parameters' types and its results, with their marks. *)
let closure_type span (func : Ssa_ir.func) : Core_type.leaf =
  let pair what leaves marks =
    if List.compare_lengths leaves marks <> 0 then
      fail Operand_type span
        (Printf.sprintf "%d marks for %d %s of %s" (List.length marks)
           (List.length leaves) what
           (Core_name.func_text func.name))
    else List.combine leaves marks
  in
  (* A function of the SSA program takes no region: conversion to SSA
     refuses one. *)
  Function
    (Core_type.function_type ~passes_region:false
       ~parameters:
         (pair "own parameters" (parameter_types span func)
            func.marks.parameter_marks)
       ~results:(pair "results" func.results func.marks.result_marks))

(* Definitions and uses *)

let define cx span scope var =
  if Var_set.mem var cx.defined then
    fail One_definition span
      (Printf.sprintf "%s is defined twice" (Core_name.var_text var));
  check_leaf cx span (Core_name.var_type var);
  cx.defined <- Var_set.add var cx.defined;
  Var_map.add var var scope

let rec constant_type cx span (constant : Core_ir.constant) : Core_type.leaf
    =
  match constant with
  | Bool _ -> Bool
  | Char _ -> Char
  | Float pattern -> Float (Float_pattern.format pattern)
  | Integer { integer; value } ->
      if not (Integer_arithmetic.fits integer value) then
        fail Constant_range span
          (Printf.sprintf "%s is not a value of %s" (Exact.to_string value)
             (Types.integer_name integer));
      Integer integer
  | Constructed { constructor; payload } ->
      let payload_types = constructor_payload cx span constructor in
      expect_count Exact_leaves span ~what:"the constant's payload"
        ~expected:(List.length payload_types)
        (List.length payload);
      List.iter2
        (fun expected constant ->
          expect_type Operand_type span ~what:"the constant's payload"
            ~expected
            (constant_type cx span constant))
        payload_types payload;
      Datatype constructor.datatype
  | Object { object_id; object_type } ->
      (match Int_map.find_opt object_id cx.objects with
      | Some (declared : Core_ir.constant_object) ->
          expect_type Operand_type span ~what:"the constant object" ~expected:declared.object_type
            object_type
      | None ->
          fail Declared span
            (Printf.sprintf "constant object %d is not declared before this use" object_id));
      object_type

let operand_type cx (scope : scope) span (operand : Core_ir.operand) =
  match operand with
  | Constant constant -> constant_type cx span constant
  | Var var ->
      (match Var_map.find_opt var scope with
      | Some defined when Core_name.same_var defined var -> ()
      | Some _ | None ->
          fail Dominance span
            (Printf.sprintf "%s is used where its definition does not dominate"
               (Core_name.var_text var)));
      Core_name.var_type var

(* [check_operands ~count ~types cx scope span ~what expected operands]:
   the operands are exactly the leaves [expected] gives the types of; a
   wrong count fails [count], and a leaf at another type fails [types]. *)
let check_operands ~count ~types cx scope span ~what expected operands =
  expect_count count span ~what
    ~expected:(List.length expected)
    (List.length operands);
  List.iter2
    (fun expected operand ->
      expect_type types span ~what ~expected
        (operand_type cx scope span operand))
    expected operands

let check_gives span ~defined gives =
  let defined_types = List.map Core_name.var_type defined in
  expect_count Exact_leaves span ~what:"the leaves defined"
    ~expected:(List.length gives)
    (List.length defined_types);
  List.iter2
    (fun expected found ->
      expect_type Operand_type span ~what:"a leaf defined" ~expected found)
    gives defined_types

(* Instructions *)

let scalar_operands (computation : Core_ir.computation) =
  match computation with
  | Operation { left; right; _ } | Integer_operation { left; right; _ } ->
      [ left; right ]
  | Convert { operand; _ } -> [ operand ]
  | Fault _ | Call _ | Fn _ | Call_value _ | Call_with_environment _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _ | Match _
  | Decide _ | Region_block _ ->
      []

(* An operation, an integer operation or a conversion, judged by the one
   statement of its types the core IR's checker judges it by. *)
let check_scalar cx scope span (instruction : Ssa_ir.instruction) =
  let computation = instruction.computation in
  match Core_check.operand_and_result_types cx.datatype_list computation with
  | Some (Ok (operand_types, gives)) ->
      check_operands ~count:Exact_leaves ~types:Operand_type cx scope span
        ~what:"the operands" operand_types
        (scalar_operands computation);
      check_gives span ~defined:instruction.defined [ gives ]
  | Some (Error what) -> fail Operation_type span what
  | None -> fail Leaf_computation span "not a scalar computation"

(* The type of the leaf at [leaf] of what the ref [ref] holds, judged by
   the core IR checker's one statement of it. *)
let held cx scope span ref leaf =
  match Core_check.held_leaf (operand_type cx scope span ref) leaf with
  | Ok held -> held
  | Error what -> fail Operand_type span what

(* The element leaves of the array (or, unless [writable], vector)
   [indexed], judged by the core IR checker's one statement of them. *)
let elements cx scope span ~writable indexed =
  match Core_check.element_leaves ~writable (operand_type cx scope span indexed) with
  | Ok element -> element
  | Error what -> fail Operand_type span what

(* The parameter and result types of the function value [operand]. *)
let value_type cx scope span operand =
  match operand_type cx scope span operand with
  | Function { parameters; results; _ } -> (parameters, results)
  | (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _) as found
    ->
      fail Operand_type span
        (Printf.sprintf "a call through a leaf of type %s, which is no function"
           (Core_type.text found))

(* [direct_call cx scope span func ~environment arguments]: a call that
   names [func], passing the closure [environment] where it has one, and
   [arguments]; its results are [func]'s. *)
let direct_call cx scope span func ~environment arguments =
  let declaration = callee cx span func in
  expect_role span ~closure:(Option.is_some environment) declaration;
  Option.iter
    (fun environment ->
      expect_type Operand_type span ~what:"the environment"
        ~expected:(closure_type span declaration)
        (operand_type cx scope span environment))
    environment;
  check_operands ~count:Exact_leaves ~types:Operand_type cx scope span
    ~what:"the arguments"
    (parameter_types span declaration)
    arguments;
  declaration.results

(* A call through the function value [callee], passing [arguments]; its
   results are the value's. *)
let value_call cx scope span callee arguments =
  let parameters, results = value_type cx scope span callee in
  check_operands ~count:Exact_leaves ~types:Operand_type cx scope span
    ~what:"the arguments" parameters arguments;
  results

(* [closure cx scope span code captures]: a closure allocation of [code]
   gives one operand for each capture of it, at the capture's type
   ([Contents]); its value is a closure of [code]. *)
let closure cx scope span code captures : Core_type.leaf =
  let declaration = callee cx span code in
  match declaration.role with
  | Direct ->
      fail Contents span
        (Printf.sprintf "a closure of %s, which is direct code"
           (Core_name.func_text code))
  | Closure { captures = expected } ->
      check_operands ~count:Contents ~types:Contents cx scope span
        ~what:("the captures of " ^ Core_name.func_text code)
        (List.map Core_name.var_type expected)
        captures;
      closure_type span declaration

let check_instruction cx scope (instruction : Ssa_ir.instruction) =
  let span = instruction.span in
  let leaves = check_operands ~count:Exact_leaves ~types:Operand_type in
  let gives = check_gives span ~defined:instruction.defined in
  (match instruction.computation with
  | Operation { at; _ } ->
      check_leaf cx span at;
      check_scalar cx scope span instruction
  | Integer_operation _ | Convert _ -> check_scalar cx scope span instruction
  | Call { callee; region = _; arguments; contract = _ } ->
      gives (direct_call cx scope span callee ~environment:None arguments)
  | Call_with_environment { callee; region = _; environment; arguments } ->
      gives
        (direct_call cx scope span callee ~environment:(Some environment)
           arguments)
  | Call_value { callee; applied = _; region = _; arguments } ->
      gives (value_call cx scope span callee arguments)
  | Fn { code; placement = _; captures } -> gives [ closure cx scope span code captures ]
  | Construct { constructor; placement = _; payload } ->
      leaves cx scope span ~what:"the payload"
        (constructor_payload cx span constructor)
        payload;
      check_gives span ~defined:instruction.defined
        [ Datatype constructor.datatype ]
  | New_ref { placement = _; contents } ->
      check_gives span ~defined:instruction.defined
        [ Ref (List.map (operand_type cx scope span) contents) ]
  | Read_ref { ref; leaf } ->
      check_gives span ~defined:instruction.defined [ held cx scope span ref leaf ]
  | Write_ref { ref; leaf; value } ->
      leaves cx scope span ~what:"the written value" [ held cx scope span ref leaf ] [ value ];
      check_gives span ~defined:instruction.defined []
  | New_array { length; initial } ->
      leaves cx scope span ~what:"the length" [ Core_check.index_type ] [ length ];
      check_gives span ~defined:instruction.defined
        [ Array (List.map (operand_type cx scope span) initial) ]
  | New_zeroed_array { length; element } ->
      leaves cx scope span ~what:"the length" [ Core_check.index_type ] [ length ];
      check_gives span ~defined:instruction.defined [ Array element ]
  | Freeze array ->
      let element = elements cx scope span ~writable:true array in
      check_gives span ~defined:instruction.defined [ Vector element ]
  | Read_element { indexed; index } ->
      let element = elements cx scope span ~writable:false indexed in
      leaves cx scope span ~what:"the index" [ Core_check.index_type ] [ index ];
      check_gives span ~defined:instruction.defined element
  | Write_element { array; index; value } ->
      let element = elements cx scope span ~writable:true array in
      leaves cx scope span ~what:"the index" [ Core_check.index_type ] [ index ];
      leaves cx scope span ~what:"the written element" element value;
      check_gives span ~defined:instruction.defined []
  | Length indexed ->
      ignore (elements cx scope span ~writable:false indexed);
      check_gives span ~defined:instruction.defined [ Core_check.index_type ]
  | Match _ | Decide _ | Fault _ | Region_block _ ->
      fail Leaf_computation span
        "a match, a decision, a fault or a region block is not an instruction");
  List.fold_left (define cx span) scope instruction.defined

(* Terminators *)

let target_block span blocks label =
  if label < 0 || label >= Array.length blocks then
    fail Declared span (Printf.sprintf "block %d is not declared" label);
  (blocks.(label) : Ssa_ir.block)

let successors (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; _ } -> [ target ]
  | Switch { cases; default; _ } ->
      List.map
        (fun (case : Ssa_ir.case) ->
          match case with
          | Value_case { target; _ } | Constructor_case { target; _ } ->
              target)
        cases
      @ Option.to_list default
  | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _
  | Fault _ ->
      []

(* [check_edge span ~what passed target]: the edge passes exactly the
   target's parameters, [passed] giving the type of each. *)
let check_edge span ~what passed (target : Ssa_ir.block) =
  let parameters = List.map Core_name.var_type target.parameters in
  expect_count Exact_edges span ~what ~expected:(List.length parameters)
    (List.length passed);
  List.iter2
    (fun expected found -> expect_type Exact_edges span ~what ~expected found)
    parameters passed

(* [case_key case] is the value a case names as text: the constructor's
   index, or the scalar constant.  Two cases whose types the walk has
   checked to be the subject's name one value exactly when their keys are
   equal. *)
let case_key (case : Ssa_ir.case) =
  match case with
  | Constructor_case { constructor; _ }
  | Value_case { value = Constructed { constructor; _ }; _ } ->
      Int.to_string constructor.index
  | Value_case { value = Integer { value; _ }; _ } -> Exact.to_string value
  | Value_case { value = Bool b; _ } -> Bool.to_string b
  | Value_case { value = Char c; _ } -> Source_text.escaped_character c
  | Value_case { value = Float pattern; _ } -> Int64.to_string (Float_pattern.bits pattern)
  | Value_case { value = Object { object_id; _ }; _ } -> "object " ^ Int.to_string object_id

let check_total cx span ~(subject : Core_type.leaf) cases default =
  let keys = List.sort_uniq String.compare (List.map case_key cases) in
  if List.compare_length_with keys (List.length cases) <> 0 then
    fail Total_switch span "the switch names a value twice";
  let count =
    match subject with
    | Bool -> Some 2
    | Datatype datatype ->
        Some (List.length (declaration cx span datatype).constructors)
    | Integer _ | Float _ | Char | Ref _ | Array _ | Vector _ | Function _ -> None
  in
  match (default, count) with
  | Some _, _ -> ()
  | None, Some count when List.compare_length_with keys count = 0 -> ()
  | None, (Some _ | None) ->
      fail Total_switch span
        "the switch has no default and its cases do not name every value"

(* [read_fields span payload_types fields] is the types of the payload
   leaves at [fields], which ascend and lie in the payload. *)
let read_fields span payload_types fields =
  let rec ascending = function
    | a :: (b :: _ as rest) -> a < b && ascending rest
    | [ _ ] | [] -> true
  in
  let count = List.length payload_types in
  if
    (not (ascending fields))
    || List.exists (fun field -> field < 0 || field >= count) fields
  then fail Exact_edges span "the case's fields are not ascending payload leaves";
  List.map (List.nth payload_types) fields

let check_case cx span blocks ~subject (case : Ssa_ir.case) =
  match case with
  | Value_case { value = Constructed _; _ } ->
      fail Operand_type span "a constant case on a datatype leaf"
  | Value_case { value = Float _; _ } ->
      fail Operand_type span "a constant case on a float leaf"
  | Value_case { value = Object _; _ } ->
      fail Operand_type span "a constant case on an object leaf"
  | Value_case { value = (Integer _ | Bool _ | Char _) as value; target } ->
      expect_type Operand_type span ~what:"the case" ~expected:subject
        (constant_type cx span value);
      check_edge span ~what:"a value case" [] (target_block span blocks target)
  | Constructor_case { constructor; fields; target } ->
      let payload_types = constructor_payload cx span constructor in
      expect_type Operand_type span ~what:"the case" ~expected:subject
        (Datatype constructor.datatype);
      check_edge span ~what:"a constructor case"
        (read_fields span payload_types fields)
        (target_block span blocks target)

let check_terminator cx scope blocks (func : Ssa_ir.func) (block : Ssa_ir.block)
    =
  let span = block.span in
  let leaves = check_operands ~count:Exact_leaves ~types:Operand_type in
  (* a tail call's callee returns exactly the function's result types *)
  let tail_results results =
    expect_count Exact_leaves span ~what:"the tail call's results"
      ~expected:(List.length func.results)
      (List.length results);
    List.iter2
      (fun expected found ->
        expect_type Exact_leaves span ~what:"the tail call's results"
          ~expected found)
      func.results results
  in
  (* an edge into closure code's entry block would skip the reads of its
     captures *)
  (match func.role with
  | Closure _ when List.mem 0 (successors block.terminator) ->
      fail One_entry span
        (Printf.sprintf "an edge into the entry block of %s, which is closure code"
           (Core_name.func_text func.name))
  | Closure _ | Direct -> ());
  match block.terminator with
  | Jump { target; arguments } ->
      let passed = List.map (operand_type cx scope span) arguments in
      check_edge span ~what:"the jump" passed (target_block span blocks target)
  | Switch { subject; cases; default } ->
      let subject = operand_type cx scope span subject in
      List.iter (check_case cx span blocks ~subject) cases;
      Option.iter
        (fun target ->
          check_edge span ~what:"the default" []
            (target_block span blocks target))
        default;
      check_total cx span ~subject cases default
  | Return results -> leaves cx scope span ~what:"the result" func.results results
  | Tail_call { callee; arguments } ->
      tail_results (direct_call cx scope span callee ~environment:None arguments)
  | Tail_call_with_environment { callee; environment; arguments } ->
      tail_results
        (direct_call cx scope span callee ~environment:(Some environment)
           arguments)
  | Tail_call_value { callee; arguments } ->
      tail_results (value_call cx scope span callee arguments)
  | Fault _ -> ()

(* The graph *)

(* [dominators blocks] are the dominators of the blocks, once every label
   a terminator names is a block and every block is reachable from the
   entry; anything else is a failure. *)
let dominators (blocks : Ssa_ir.block array) =
  let successors =
    Array.map
      (fun (block : Ssa_ir.block) ->
        let targets = successors block.terminator in
        List.iter (fun target -> ignore (target_block block.span blocks target)) targets;
        targets)
      blocks
  in
  let dominators = Dominators.of_successors successors in
  Array.iteri
    (fun label dominator ->
      if dominator < 0 then
        fail Reachable (blocks.(label) : Ssa_ir.block).span
          (Printf.sprintf "block %d is not reachable from the entry" label))
    dominators.idom;
  dominators

let check_function cx (func : Ssa_ir.func) =
  let span = Core_name.func_span func.name in
  ignore (entry span func);
  List.iter (check_leaf cx span) func.results;
  let blocks = Array.of_list func.blocks in
  let { Dominators.order; idom } = dominators blocks in
  let children = Array.make (Array.length blocks) [] in
  List.iter
    (fun label ->
      if label <> 0 then children.(idom.(label)) <- label :: children.(idom.(label)))
    (List.rev order);
  let rec walk scope label =
    let block : Ssa_ir.block = blocks.(label) in
    let scope = List.fold_left (define cx block.span) scope block.parameters in
    let scope = List.fold_left (check_instruction cx) scope block.instructions in
    check_terminator cx scope blocks func block;
    List.iter (walk scope) children.(label)
  in
  (* closure code's captures are read from its closure on entry, before its
     entry block, which only a call enters (One_entry); so they are defined
     in every block *)
  let captures =
    match func.role with Direct -> [] | Closure { captures } -> captures
  in
  walk (List.fold_left (define cx span) Var_map.empty captures) 0

(* The program *)

let declare_datatype datatypes (declaration : Core_ir.datatype_declaration) =
  let datatype = declaration.declared in
  if Datatype_map.mem datatype datatypes then
    fail One_definition
      (Core_type.datatype_span datatype)
      (Printf.sprintf "datatype %s is declared twice"
         (Core_type.datatype_text datatype));
  Datatype_map.add datatype declaration datatypes

let declare_function functions (func : Ssa_ir.func) =
  if Func_map.mem func.name functions then
    fail One_definition
      (Core_name.func_span func.name)
      (Printf.sprintf "function %s is defined twice"
         (Core_name.func_text func.name));
  Func_map.add func.name func functions

(* [declare_object cx position constant] declares the program's constant
   object at [position] once it is numbered by that position and holds a
   value of its type: elements each of exactly a vector's element leaves,
   at their types, or a construction or singleton of its datatype.  Its
   contents are checked while only the objects before it are declared, so
   an object references only earlier ones and no reference runs in a
   cycle. *)
let declare_object cx position (constant : Core_ir.constant_object) =
  let span = constant.span in
  if constant.object_id <> position then
    fail Declared span
      (Printf.sprintf "constant object %d is declared at position %d"
         constant.object_id position);
  check_leaf cx span constant.object_type;
  (match (constant.object_type, constant.contents) with
  | Vector element_leaves, Elements elements ->
      List.iter
        (fun element ->
          expect_count Exact_leaves span ~what:"the constant object's element"
            ~expected:(List.length element_leaves) (List.length element);
          List.iter2
            (fun expected leaf ->
              expect_type Operand_type span ~what:"the constant object's element" ~expected
                (constant_type cx span leaf))
            element_leaves element)
        elements
  | Datatype _, Construction { constructor; payload } ->
      (* Its payload is checked as the constant the constructor applied
         to it would be. *)
      expect_type Operand_type span ~what:"the constant object"
        ~expected:constant.object_type
        (constant_type cx span (Constructed { constructor; payload }))
  | Datatype _, Singleton constructor ->
      (* The constructor alone is its value, so only that its datatype
         declares it is checked; that its payload has no word is layout's
         to say, and emission refuses a shape that gives the payload
         words. *)
      ignore (constructor_payload cx span constructor);
      expect_type Operand_type span ~what:"the constant object"
        ~expected:constant.object_type (Datatype constructor.datatype)
  | Function _, Closure code -> (
      (* Closure code whose closure captures nothing: the header is the
         whole closure. *)
      let declaration = callee cx span code in
      match declaration.role with
      | Closure { captures = [] } ->
          expect_type Operand_type span ~what:"the constant closure"
            ~expected:(closure_type span declaration) constant.object_type
      | Direct | Closure { captures = _ :: _ } ->
          fail Contents span
            (Printf.sprintf
               "constant object %d is a closure of %s, which is direct code or captures"
               constant.object_id (Core_name.func_text code)))
  | ( (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
      | Vector _ | Function _) as other ),
      (Elements _ | Construction _ | Singleton _ | Closure _) ->
      fail Operand_type span
        (Printf.sprintf "constant object %d of type %s holds no value of it"
           constant.object_id (Core_type.text other)));
  cx.objects <- Int_map.add constant.object_id constant cx.objects

let check_program (program : Ssa_ir.program) =
  let datatypes =
    List.fold_left declare_datatype Datatype_map.empty program.datatypes
  in
  let functions =
    List.fold_left declare_function Func_map.empty program.functions
  in
  let cx =
    {
      datatype_list = program.datatypes;
      datatypes;
      functions;
      objects = Int_map.empty;
      defined = Var_set.empty;
    }
  in
  List.iter
    (fun (declaration : Core_ir.datatype_declaration) ->
      List.iter
        (fun (constructor : Core_ir.constructor_declaration) ->
          List.iter
            (check_leaf cx (Core_type.datatype_span declaration.declared))
            constructor.payload_types)
        declaration.constructors)
    program.datatypes;
  List.iteri (declare_object cx) program.objects;
  List.iter (check_function cx) program.functions

let check program =
  match check_program program with
  | () -> Ok program
  | exception Violation failure -> Error failure

let program validated = validated
