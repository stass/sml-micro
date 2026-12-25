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
  | Whole_build
  | Open_build
  | Exact_edges
  | Exact_leaves
  | One_entry
  | Contents
  | Operand_type
  | Operation_type
  | Constant_range
  | Total_switch
  | Reachable
  | Region_stack
  | Exits
  | Built

type failure = { invariant : invariant; span : Span.t; what : string }

(* The types of the captured parameter leaves, in order, of each function
   that is closure code in the core program the locality verdict read.
   Direct code is left out: a lifted local function has captured
   parameters too, but the verdict never read a closure of it, so a
   closure of it is one no core program built. *)
type captures = Core_type.leaf list Func_map.t

(* A validated core program's functions all have their captured
   parameters, so a split that fails is the core checker's bug. *)
let captures accepted =
  let checked = Locality_check.program accepted in
  List.fold_left
    (fun captures (func : Core_ir.func) ->
      match
        ( Core_check.role checked func.name,
          Core_check.split_by_capture func func.parameters )
      with
      | Direct, _ -> captures
      | Closure, Some (_own, captured) ->
          Func_map.add func.name
            (List.map Core_name.var_type (List.concat captured))
            captures
      | Closure, None ->
          Internal_error.at
            (Core_name.func_span func.name)
            "a function with fewer parameters than its captures' leaves")
    Func_map.empty (Core_check.program checked).functions

let no_captures = Func_map.empty

(* A program the checker accepted, with the captures it held its closures
   to; the abstract type in the interface is what makes the verdict the
   only way to one. *)
type t = { checked : Ssa_ir.program; held : captures }

exception Violation of failure

let invariant_name = function
  | One_definition -> "one definition"
  | Dominance -> "dominance"
  | Declared -> "declared"
  | Leaf_computation -> "leaf computation"
  | Whole_build -> "whole build"
  | Open_build -> "open build"
  | Exact_edges -> "exact edges"
  | Exact_leaves -> "exact leaves"
  | One_entry -> "one entry"
  | Contents -> "contents"
  | Operand_type -> "operand type"
  | Operation_type -> "operation type"
  | Constant_range -> "constant range"
  | Total_switch -> "total switch"
  | Reachable -> "reachable"
  | Region_stack -> "region stack"
  | Exits -> "exits"
  | Built -> "built"

let fail invariant span what = raise (Violation { invariant; span; what })

(* The walk's state: the program's declarations, the constant objects
   declared so far, and the values it has defined so far anywhere in the
   program. *)
type cx = {
  datatype_list : Core_ir.datatype_declaration list;
  datatypes : Core_ir.datatype_declaration Datatype_map.t;
  functions : Ssa_ir.func Func_map.t;
  verdict : captures;
  flat_refs : Ssa_ir.flat_ref list;
  mutable objects : Core_ir.constant_object Int_map.t;
  mutable defined : Var_set.t;
}

(* What a point of a function sees: the values in scope, those its
   dominators define, each found only as the very value its definition made
   and with the regions open at its definition; the regions open at the
   point, innermost first, the function's region parameter at the bottom
   where it takes one; and the constructors that dominating
   constructions made each value with or cases tested it for, all of which built it: of two that differ,
   one case is never taken, and nothing it dominates runs. *)
type scope = {
  values : (Core_name.var * Core_name.region list) Var_map.t;
  regions : Core_name.region list;
  built : Core_ir.constructor list Var_map.t;
}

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
  | Integer _ | Float _ | Bool | Char | Owner | Writer -> ()
  | Datatype datatype -> ignore (declaration cx span datatype)
  | Function { parameters; results; _ } ->
      List.iter (check_leaf cx span) parameters;
      List.iter (check_leaf cx span) results
  | Ref held | Array held | Vector held -> List.iter (check_leaf cx span) held

(* Whether the payload leaf [field] of [constructor] is a flat ref. *)
let is_flat cx (constructor : Core_ir.constructor) field =
  List.exists
    (fun (flat : Ssa_ir.flat_ref) ->
      flat.field = field
      && flat.constructor.index = constructor.index
      && Core_type.same_datatype flat.constructor.datatype constructor.datatype)
    cx.flat_refs

let constructor_payload cx span ({ datatype; index } as named : Core_ir.constructor) =
  let constructors = (declaration cx span datatype).constructors in
  let found = if index < 0 then None else List.nth_opt constructors index in
  match found with
  | Some (constructor : Core_ir.constructor_declaration) when cx.flat_refs = [] ->
      constructor.payload_types
  | Some constructor ->
      List.mapi
        (fun field (leaf : Core_type.leaf) ->
          match leaf with
          | _ when not (is_flat cx named field) -> leaf
          | Ref [ contents ] -> contents
          | Ref ([] | _ :: _ :: _)
          | Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _ | Owner
          | Writer | Function _ ->
              fail Declared span
                (Printf.sprintf "a flat ref of type %s in datatype %s" (Core_type.text leaf)
                   (Core_type.datatype_text datatype)))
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
  Function
    (Core_type.function_type ~passes_region:(Option.is_some func.region)
       ~parameters:
         (pair "own parameters" (parameter_types span func)
            func.marks.parameter_marks)
       ~results:(pair "results" func.results func.marks.result_marks))

(* Regions *)

(* [still_open regions ~at]: every region of the stack [regions] is open
   at the stack [at], which is then [regions] with others pushed on it. *)
let still_open regions ~at =
  let pushed = List.length at - List.length regions in
  pushed >= 0
  && List.equal Core_name.same_region
       (List.filteri (fun index _ -> index >= pushed) at)
       regions

(* [expect_innermost scope span ~what region]: [region], which [what]
   names, is the innermost open region. *)
let expect_innermost scope span ~what region =
  let named = Core_name.region_text region in
  match scope.regions with
  | top :: _ when Core_name.same_region top region -> ()
  | top :: _ ->
      fail Region_stack span
        (Printf.sprintf "%s %s where the innermost open region is %s" what
           named (Core_name.region_text top))
  | [] ->
      fail Region_stack span
        (Printf.sprintf "%s %s where no region is open" what named)

let check_placement scope span (placement : Core_ir.placement) =
  match placement with
  | Heap -> ()
  | In region ->
      expect_innermost scope span ~what:"an allocation placed in" region

(* [check_passed scope span ~callee ~takes region]: a call of [callee]
   passes [region] exactly where the callee [takes] one, and that region
   is the innermost open. *)
let check_passed scope span ~callee ~takes region =
  match (takes, region) with
  | true, Some region ->
      expect_innermost scope span ~what:"a call passing" region
  | false, None -> ()
  | true, None ->
      fail Region_stack span
        (Printf.sprintf "a call of %s, which takes a region, passing none"
           callee)
  | false, Some _ ->
      fail Region_stack span
        (Printf.sprintf "a call of %s, which takes no region, passing one"
           callee)

(* [tail_passes scope ~takes]: the region a tail call passes where its
   callee [takes] one: the innermost open, which is the function's own,
   since a tail call stands where the function has left every region it
   entered ([region_stacks]). *)
let tail_passes scope ~takes =
  match scope.regions with
  | innermost :: _ when takes -> Some innermost
  | _ :: _ | [] -> None

(* [region_step ~base regions instruction]: the regions open after
   [instruction], where [regions] are open before it: an entry pushes its
   region, and a leave pops its own, which must be the innermost and one
   the function entered, not its region parameter [base]. *)
let region_step ~base regions (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute _ | Load_field _ | Read_flat _ | Write_flat _ -> regions
  | Enter_region { region; limit = _ } -> region :: regions
  | Leave_region { region } -> (
      let named = Core_name.region_text region in
      match regions with
      | top :: outer
        when List.length regions > List.length base
             && Core_name.same_region top region ->
          outer
      | top :: _ when List.length regions > List.length base ->
          fail Region_stack (Place.span instruction.place)
            (Printf.sprintf
               "a leave of %s where the innermost open region is %s" named
               (Core_name.region_text top))
      | _ :: _ | [] ->
          fail Region_stack (Place.span instruction.place)
            (Printf.sprintf
               "a leave of %s where the function has entered no region" named))

(* Definitions and uses *)

let define cx span scope var =
  if Var_set.mem var cx.defined then
    fail One_definition span
      (Printf.sprintf "%s is defined twice" (Core_name.var_text var));
  check_leaf cx span (Core_name.var_type var);
  cx.defined <- Var_set.add var cx.defined;
  { scope with values = Var_map.add var (var, scope.regions) scope.values }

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
      let leaf = Core_name.var_type var in
      (match Var_map.find_opt var scope.values with
      | Some (defined, regions) when Core_name.same_var defined var ->
          (* the objects of the regions left since its definition are
             released, and a reference into one would dangle *)
          if
            Core_type.borrows leaf
            && not (still_open regions ~at:scope.regions)
          then
            fail Region_stack span
              (Printf.sprintf
                 "%s, which can borrow, is used after a region open \
                  at its definition is left"
                 (Core_name.var_text var))
      | Some _ | None ->
          fail Dominance span
            (Printf.sprintf "%s is used where its definition does not dominate"
               (Core_name.var_text var)));
      leaf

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

(* A checked new array defines one leaf of a datatype of option's shape
   around [array] (Core_check.is_array_option). *)
let check_array_option cx span ~defined (array : Core_type.leaf) =
  let found = List.map Core_name.var_type defined in
  let fits =
    match found with
    | [ Core_type.Datatype datatype ] ->
        Core_check.is_array_option (declaration cx span datatype) array
    | []
    | [ (Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner
         | Writer | Function _) ]
    | _ :: _ :: _ ->
        false
  in
  if not fits then
    fail Operand_type span
      (Printf.sprintf "a checked new array defines %s, not an option of %s"
         (String.concat ", " (List.map Core_type.text found))
         (Core_type.text array))

(* Instructions *)

let scalar_operands (computation : Core_ir.computation) =
  match computation with
  | Operation { left; right; _ } | Integer_operation { left; right; _ } ->
      [ left; right ]
  | Convert { operand; _ } | Reverse_bytes { operand; _ } | Check_field { operand; _ } ->
      [ operand ]
  | Load_window { owner; offset; _ } -> [ owner; offset ]
  | Fault _ | Call _ | Fn _ | Call_value _ | Call_with_environment _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      []

(* An operation, an integer operation, a conversion, a window load, a
   byte reversal or a field's check, judged by the one statement of its types the core IR's
   checker judges it by. *)
let check_scalar cx scope span (instruction : Ssa_ir.instruction) computation =
  match Core_check.operand_and_result_types cx.datatype_list computation with
  | Some (Ok (operand_types, gives)) ->
      check_operands ~count:Exact_leaves ~types:Operand_type cx scope span
        ~what:"the operands" operand_types
        (scalar_operands computation);
      check_gives span ~defined:instruction.defined gives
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

(* The function type of the function value [operand]. *)
let value_type cx scope span operand : Core_type.function_type =
  match operand_type cx scope span operand with
  | Function function_type -> function_type
  | (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
     | Owner | Writer) as
    found ->
      fail Operand_type span
        (Printf.sprintf "a call through a leaf of type %s, which is no function"
           (Core_type.text found))

(* [direct_call cx scope span func ~environment arguments]: a call that
   names [func], passing the closure [environment] where it has one, the
   region [passes] gives for whether [func] takes one, and [arguments];
   its results are [func]'s. *)
let direct_call cx scope span func ~passes ~environment arguments =
  let declaration = callee cx span func in
  expect_role span ~closure:(Option.is_some environment) declaration;
  let takes = Option.is_some declaration.region in
  check_passed scope span ~callee:(Core_name.func_text func) ~takes
    (passes ~takes);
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

(* A call through the function value [callee], passing the region
   [passes] gives for whether the value's type passes one, and
   [arguments]; its results are the value's. *)
let value_call cx scope span callee ~passes arguments =
  let { Core_type.passes_region = takes; parameters; results; marks = _ } =
    value_type cx scope span callee
  in
  check_passed scope span ~callee:"a function value" ~takes (passes ~takes);
  check_operands ~count:Exact_leaves ~types:Operand_type cx scope span
    ~what:"the arguments" parameters arguments;
  results

(* [closure_code cx span code]: the declaration of [code], the closure code
   a closure at [span] names, and the types of its captures, which are
   those the verdict read of it as closure code, in number and type
   ([Contents]). *)
let closure_code cx span code =
  let declaration = callee cx span code in
  let text = Core_name.func_text code in
  match (declaration.role, Func_map.find_opt code cx.verdict) with
  | Direct, _ ->
      fail Contents span (Printf.sprintf "a closure of %s, which is direct code" text)
  | Closure _, None ->
      fail Contents span
        (Printf.sprintf "a closure of %s, which the locality verdict did not read" text)
  | Closure { captures }, Some read ->
      let found = List.map Core_name.var_type captures in
      let what = "the captures of " ^ text ^ " against those the verdict read" in
      expect_count Contents span ~what ~expected:(List.length read) (List.length found);
      List.iter2 (fun expected -> expect_type Contents span ~what ~expected) read found;
      (declaration, found)

(* [closure cx scope span code captures]: a closure allocation of [code]
   gives one operand for each capture of it, at the capture's type
   ([Contents]); its value is a closure of [code]. *)
let closure cx scope span code captures : Core_type.leaf =
  let declaration, expected = closure_code cx span code in
  check_operands ~count:Contents ~types:Contents cx scope span
    ~what:("the captures of " ^ Core_name.func_text code)
    expected captures;
  closure_type span declaration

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
  then fail Exact_edges span "the fields read are not ascending payload leaves";
  List.map (List.nth payload_types) fields

(* [expect_built cx scope span subject constructor]: [constructor] built
   [subject] wherever [scope] is seen, because its datatype has no other
   constructor or a dominating case tested it ([Built]). *)
let expect_built cx scope span subject (constructor : Core_ir.constructor) =
  let only =
    match (declaration cx span constructor.datatype).constructors with
    | [ _ ] -> true
    | [] | _ :: _ :: _ -> false
  in
  let tested =
    List.exists
      (fun (built : Core_ir.constructor) -> built.index = constructor.index)
      (Option.value (Var_map.find_opt subject scope.built) ~default:[])
  in
  if not (only || tested) then
    fail Built span
      (Printf.sprintf "a field load from %s where constructor %d is not known to have built it"
         (Core_name.var_text subject) constructor.index)

(* [subject], whose payload is read or written, is an object that
   [constructor] built. *)
let check_holder cx scope span subject (constructor : Core_ir.constructor) =
  check_operands ~count:Exact_leaves ~types:Operand_type cx scope span
    ~what:"the object of a payload leaf"
    [ Datatype constructor.datatype ]
    [ Var subject ];
  expect_built cx scope span subject constructor

(* The type of what the flat ref at payload leaf [field] of [constructor]
   holds. *)
let flat_contents cx span constructor field =
  if not (is_flat cx constructor field) then
    fail Exact_edges span "a read or a write of a payload leaf that is no flat ref";
  List.nth (constructor_payload cx span constructor) field

(* The constructor that [operation] builds a value with, if it is a
   construction. *)
let constructed (operation : Ssa_ir.operation) =
  match operation with
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> None
  | Compute computation -> (
      match computation with
      | Construct { constructor; _ } -> Some constructor
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | New_ref _ | Read_ref _ | Write_ref _
      | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
      | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
      | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
          None)

(* A constant in the index of an element: none, or one that a signed byte
   holds and an element of two bytes, whose steps add it. *)
let check_addend span (element : Core_type.leaf list) addend =
  let of_two_bytes =
    match element with
    | [ Integer (I16 | U16) ] -> true
    | [ ( Integer (I8 | I32 | I64 | U8 | U32 | U64)
        | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
        | Function _ ) ]
    | [] | _ :: _ :: _ ->
        false
  in
  if addend <> 0 && not (of_two_bytes && Core_check.signed_byte addend) then
    fail Declared span (Printf.sprintf "%d added to the index of an element" addend)

(* [check_instruction cx ~base ~parameters scope instruction]:
   [instruction] is checked where [scope] is seen, and the scope after it
   is returned; [base] is the function's region parameter and
   [parameters] those of the instruction's block, which a leave gives. *)
let check_instruction cx ~base ~parameters scope (instruction : Ssa_ir.instruction) =
  let span = (Place.span instruction.place) in
  let leaves = check_operands ~count:Exact_leaves ~types:Operand_type in
  let gives = check_gives span ~defined:instruction.defined in
  (match instruction.operation with
  | Enter_region { region = _; limit } ->
      (match limit with
      | Stated _ -> ()
      | Computed count ->
          leaves cx scope span ~what:"a region limit" [ Integer U32 ] [ count ]);
      gives []
  | Leave_region { region = _ } -> gives (List.map Core_name.var_type parameters)
  | Load_field { subject; constructor; field } ->
      check_holder cx scope span subject constructor;
      if is_flat cx constructor field then fail Exact_edges span "a field load of a flat ref";
      gives (read_fields span (constructor_payload cx span constructor) [ field ])
  | Read_flat { subject; constructor; field } ->
      check_holder cx scope span subject constructor;
      gives [ flat_contents cx span constructor field ]
  | Write_flat { subject; constructor; field; value } ->
      check_holder cx scope span subject constructor;
      leaves cx scope span ~what:"what is written to a flat ref"
        [ flat_contents cx span constructor field ]
        [ value ];
      gives []
  | Compute computation -> (
  match computation with
  | Operation { at; _ } ->
      check_leaf cx span at;
      check_scalar cx scope span instruction computation
  | Integer_operation _ | Convert _ | Load_window _ | Reverse_bytes _ | Check_field _ ->
      check_scalar cx scope span instruction computation
  | Build build ->
      (match build.place with
      | Made { placement; string = _ } -> check_placement scope span placement
      | Appended_to _ -> ());
      (match Core_check.build_fault ~type_of:(operand_type cx scope span) build with
      | Some what -> fail Whole_build span what
      | None -> check_gives span ~defined:instruction.defined (Core_ir.build_leaves build.place))
  | Build_step step -> (
      let operands = leaves cx scope span ~what:"the build step's operands" in
      match step with
      | Reserve { placement; length } ->
          check_placement scope span placement;
          operands [ Core_check.index_type ] [ length ];
          gives []
      | Copy { owner; offset; length } ->
          operands Core_ir.view_leaves [ owner; offset; length ];
          gives []
      | Put { value; width } -> (
          match
            Core_check.put_fault ~type_of:(operand_type cx scope span) ~value ~width
          with
          | Some what -> fail Whole_build span what
          | None -> gives [])
      | Seal { placement } ->
          check_placement scope span placement;
          gives Core_ir.view_leaves)
  | Message_step step -> (
      (match step with
      | Receive { placement; message = _; origin = _ } -> check_placement scope span placement
      | Send _ | Receive_by _ | Instant_after _ | Sleep _ | Timer _ | Device_call _ | Watch _ | Cancel _ | Expect | Reply _
      | Own_address
      | Service_address _ ->
          ());
      let operands, defined = Core_check.message_step_types step in
      leaves cx scope span ~what:"the message step's operands" operands
        (Core_ir.message_step_operands step);
      match defined with
      | Leaves leaves -> gives leaves
      | Option_then _ ->
          let found = List.map Core_name.var_type instruction.defined in
          if not (Core_check.defines (declaration cx span) defined found) then
            fail Operand_type span "the message step defines no option of what it finds")
  | Call { callee; region; arguments; contract = _ } ->
      gives
        (direct_call cx scope span callee
           ~passes:(fun ~takes:_ -> region)
           ~environment:None arguments)
  | Call_with_environment { callee; region; environment; arguments } ->
      gives
        (direct_call cx scope span callee
           ~passes:(fun ~takes:_ -> region)
           ~environment:(Some environment) arguments)
  | Call_value { callee; applied = _; region; arguments } ->
      gives
        (value_call cx scope span callee ~passes:(fun ~takes:_ -> region)
           arguments)
  | Fn { code; placement; captures } ->
      check_placement scope span placement;
      gives [ closure cx scope span code captures ]
  | Construct { constructor; placement; payload } ->
      check_placement scope span placement;
      leaves cx scope span ~what:"the payload"
        (constructor_payload cx span constructor)
        payload;
      check_gives span ~defined:instruction.defined
        [ Datatype constructor.datatype ]
  | New_ref { placement; contents } ->
      check_placement scope span placement;
      check_gives span ~defined:instruction.defined
        [ Ref (List.map (operand_type cx scope span) contents) ]
  | Read_ref { ref; leaf } ->
      check_gives span ~defined:instruction.defined [ held cx scope span ref leaf ]
  | Write_ref { ref; leaf; value } ->
      leaves cx scope span ~what:"the written value" [ held cx scope span ref leaf ] [ value ];
      check_gives span ~defined:instruction.defined []
  | New_array { placement; length; initial } -> (
      leaves cx scope span ~what:"the length" [ Core_check.index_type ] [ length ];
      let array : Core_type.leaf =
        Array (List.map (operand_type cx scope span) initial)
      in
      match placement with
      | Placed placement ->
          check_placement scope span placement;
          check_gives span ~defined:instruction.defined [ array ]
      | Checked region ->
          expect_innermost scope span ~what:"a checked array placed in" region;
          check_array_option cx span ~defined:instruction.defined array)
  | New_zeroed_array { placement; length; element } ->
      leaves cx scope span ~what:"the length" [ Core_check.index_type ] [ length ];
      check_placement scope span placement;
      check_gives span ~defined:instruction.defined [ Array element ]
  | Freeze array ->
      let element = elements cx scope span ~writable:true array in
      check_gives span ~defined:instruction.defined [ Vector element ]
  | Read_element { indexed; index; addend } ->
      let element = elements cx scope span ~writable:false indexed in
      check_addend span element addend;
      leaves cx scope span ~what:"the index" [ Core_check.index_type ] [ index ];
      check_gives span ~defined:instruction.defined element
  | Write_element { array; index; addend; value } ->
      let element = elements cx scope span ~writable:true array in
      check_addend span element addend;
      leaves cx scope span ~what:"the index" [ Core_check.index_type ] [ index ];
      leaves cx scope span ~what:"the written element" element value;
      check_gives span ~defined:instruction.defined []
  | Length indexed ->
      ignore (elements cx scope span ~writable:false indexed);
      check_gives span ~defined:instruction.defined [ Core_check.index_type ]
  | Match _ | Decide _ | Fault _ | Region_block _ | Scoped_call _ ->
      fail Leaf_computation span
        "a match, a decision, a fault or a region block is not an \
         instruction"));
  (* its operands are read where [scope] is seen and its definitions made
     where it has run: a leave's in the scope it returns to *)
  List.fold_left (define cx span)
    { scope with regions = region_step ~base scope.regions instruction }
    instruction.defined

(* Terminators *)

let target_block span blocks label =
  if label < 0 || label >= Array.length blocks then
    fail Declared span (Printf.sprintf "block %d is not declared" label);
  (blocks.(label) : Ssa_ir.block)

let successors (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; _ } | Exit { target; _ } -> [ target ]
  | Switch { cases; default; _ } ->
      List.map
        (fun (case : Ssa_ir.case) ->
          match case with
          | Value_case { target; _ } | Constructor_case { target; _ } ->
              target)
        cases
      @ Option.to_list default
  | Compare_branch { holds; fails; _ } -> [ holds; fails ]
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
    | Integer _ | Float _ | Char | Ref _ | Array _ | Vector _ | Owner | Writer
    | Function _ -> None
  in
  match (default, count) with
  | Some _, _ -> ()
  | None, Some count when List.compare_length_with keys count = 0 -> ()
  | None, (Some _ | None) ->
      fail Total_switch span
        "the switch has no default and its cases do not name every value"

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
      if List.exists (is_flat cx constructor) fields then
        fail Exact_edges span "an edge passes a flat ref";
      check_edge span ~what:"a constructor case"
        (read_fields span payload_types fields)
        (target_block span blocks target)

let check_terminator cx scope blocks (func : Ssa_ir.func) (block : Ssa_ir.block)
    =
  let span = (Place.span block.place) in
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
  | Exit { target; arguments } ->
      let passed = List.map (operand_type cx scope span) arguments in
      check_edge span ~what:"the exit" passed (target_block span blocks target)
  | Switch { subject; cases; default } ->
      let subject = operand_type cx scope span subject in
      List.iter (check_case cx span blocks ~subject) cases;
      Option.iter
        (fun target ->
          check_edge span ~what:"the default" []
            (target_block span blocks target))
        default;
      check_total cx span ~subject cases default
  | Compare_branch { comparison = { operation; at; left; right; place }; holds; fails } ->
      let span = Place.span place in
      (match operation with
      | Equality _ | Ordering _ -> ()
      | Arithmetic _ -> fail Operand_type span "a branch on an operation that is no comparison");
      check_leaf cx span at;
      leaves cx scope span ~what:"the comparison" [ at; at ] [ left; right ];
      List.iter
        (fun target -> check_edge span ~what:"the branch" [] (target_block span blocks target))
        [ holds; fails ]
  | Return results -> leaves cx scope span ~what:"the result" func.results results
  | Tail_call { callee; arguments } ->
      tail_results
        (direct_call cx scope span callee ~passes:(tail_passes scope)
           ~environment:None arguments)
  | Tail_call_with_environment { callee; environment; arguments } ->
      tail_results
        (direct_call cx scope span callee ~passes:(tail_passes scope)
           ~environment:(Some environment) arguments)
  | Tail_call_value { callee; arguments } ->
      tail_results
        (value_call cx scope span callee ~passes:(tail_passes scope) arguments)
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
        List.iter (fun target -> ignore (target_block (Place.span block.place) blocks target)) targets;
        targets)
      blocks
  in
  let dominators = Dominators.of_successors successors in
  Array.iteri
    (fun label dominator ->
      if dominator < 0 then
        fail Reachable (Place.span (blocks.(label) : Ssa_ir.block).place)
          (Printf.sprintf "block %d is not reachable from the entry" label))
    dominators.idom;
  dominators

(* The region stacks *)

(* [stack_text regions]: the stack [regions], innermost first, for a
   diagnostic. *)
let stack_text regions =
  match regions with
  | [] -> "no region"
  | _ :: _ -> String.concat " in " (List.map Core_name.region_text regions)

(* [entered_once func blocks]: [func] enters each region at one
   instruction, and never its own region parameter, so a region's name
   stands for one opening of it: a value placed in a region is then live
   exactly where the region's name is on the stack, which the rule on uses
   after a leave relies on. *)
let entered_once (func : Ssa_ir.func) (blocks : Ssa_ir.block array) =
  let enter entered (instruction : Ssa_ir.instruction) =
    match instruction.operation with
    | Enter_region { region; limit = _ } ->
        if List.exists (Core_name.same_region region) entered then
          fail Region_stack (Place.span instruction.place)
            (Printf.sprintf
               "an entry of %s, which the function already has open or \
                entered"
               (Core_name.region_text region))
        else region :: entered
    | Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Leave_region _ -> entered
  in
  ignore
    (Array.fold_left
       (fun entered (block : Ssa_ir.block) ->
         List.fold_left enter entered block.instructions)
       (Option.to_list func.region) blocks
      : Core_name.region list)

(* [region_stacks func blocks]: the regions open where each block of
   [func] begins, innermost first.  The entry begins with the function's
   region parameter, where it takes one; [region_step] gives the stack
   after each instruction; every edge into a block arrives with the same
   stack, and a return and a tail call stand where it is the entry's
   again.  Every target is a block and every block is reachable
   ([dominators] checked both), so each block has its stack. *)
let region_stacks (func : Ssa_ir.func) (blocks : Ssa_ir.block array) =
  entered_once func blocks;
  let base = Option.to_list func.region in
  let stacks = Array.make (Array.length blocks) None in
  let rec visit label regions =
    let block = blocks.(label) in
    match stacks.(label) with
    | Some known when List.equal Core_name.same_region known regions -> ()
    | Some known ->
        fail Region_stack (Place.span block.place)
          (Printf.sprintf "block %d is entered with %s open and with %s"
             label (stack_text known) (stack_text regions))
    | None -> (
        stacks.(label) <- Some regions;
        let regions =
          List.fold_left (region_step ~base) regions block.instructions
        in
        match block.terminator with
        | ( Return _ | Tail_call _ | Tail_call_with_environment _
          | Tail_call_value _ )
          when List.length regions <> List.length base ->
            fail Region_stack (Place.span block.place)
              (Printf.sprintf
                 "a return or a tail call with %d regions the function \
                  entered open"
                 (List.length regions - List.length base))
        | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
            List.iter
              (fun target -> visit target regions)
              (successors block.terminator))
  in
  visit 0 base;
  Array.map (Option.value ~default:base) stacks

(* The open build *)

let same_placement (a : Core_ir.placement) (b : Core_ir.placement) =
  match (a, b) with
  | Heap, Heap -> true
  | In a, In b -> Core_name.same_region a b
  | Heap, In _ | In _, Heap -> false

(* What an instruction is to an open build. *)
type build_part =
  | Opens of Core_ir.placement
  | Goes_on  (* a copy or a write, which only an open build admits *)
  | Closes of Core_ir.placement
  | Field_load
  | Elsewhere  (* any other instruction, which no open build admits *)

let build_part (operation : Ssa_ir.operation) =
  match operation with
  | Load_field _ -> Field_load
  | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> Elsewhere
  | Compute computation -> (
      match computation with
      | Build_step (Reserve { placement; length = _ }) -> Opens placement
      | Build_step (Copy _ | Put _) -> Goes_on
      | Build_step (Seal { placement }) -> Closes placement
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _
      | Build _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
          Elsewhere)

(* [open_build state instruction]: the placement of the build open after
   [instruction], where [state] is that of the one open before it.  While
   one is open only field loads, copies and writes run, so nothing there
   creates, collects, moves a frontier, calls or faults but a copy or a
   write. *)
let open_build state (instruction : Ssa_ir.instruction) =
  let refuse what = fail Open_build (Place.span instruction.place) what in
  match (state, build_part instruction.operation) with
  | None, Opens placement -> Some placement
  | None, (Goes_on | Closes _) -> refuse "a copy, a write or a seal where no build is open"
  | None, (Field_load | Elsewhere) -> None
  | Some _, (Goes_on | Field_load) -> state
  | Some opened, Closes placement ->
      if same_placement opened placement then None
      else refuse "a seal of a build that its reserve opened at another placement"
  | Some _, (Opens _ | Elsewhere) ->
      refuse "an instruction other than a field load, a copy or a write while a build is open"

(* [check_open_builds blocks] ([Open_build]): from the entry, where no
   build is open, every edge into a block arrives with the same build open
   or with none, and the function ends only where none is. *)
let check_open_builds (blocks : Ssa_ir.block array) =
  let states = Array.make (Array.length blocks) None in
  let rec visit label state =
    let block = blocks.(label) in
    match states.(label) with
    | Some known when Option.equal same_placement known state -> ()
    | Some _ ->
        fail Open_build (Place.span block.place)
          (Printf.sprintf "block %d is entered with different states of the open build" label)
    | None -> (
        states.(label) <- Some state;
        let state = List.fold_left open_build state block.instructions in
        match (state, block.terminator) with
        | ( Some _,
            ( Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _
            | Fault _ ) ) ->
            fail Open_build (Place.span block.place) "the function ends while a build is open"
        | Some _, (Jump _ | Exit _ | Switch _ | Compare_branch _) | None, _ ->
            List.iter (fun target -> visit target state) (successors block.terminator))
  in
  visit 0 None

(* [leaves_region block]: [block] leaves a region, its first instruction
   a leave. *)
let leaves_region (block : Ssa_ir.block) =
  match block.instructions with
  | { operation = Leave_region _; _ } :: _ -> true
  | { operation = Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _; _ } :: _ | [] -> false

(* [check_exits blocks] ([Exits]): a leave heads its block, which only
   exits enter, and an exit enters only such a block.  So what a leave
   gives is what its exits pass, which only SSA building makes and no
   pass changes, and no jump, switch or later instruction joins it.  An
   entry block headed by a leave, which no edge enters, is refused by
   [Region_stack]: the function has entered no region there. *)
let check_exits (blocks : Ssa_ir.block array) =
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      List.iteri
        (fun index (instruction : Ssa_ir.instruction) ->
          match instruction.operation with
          | Leave_region { region } when index > 0 ->
              fail Exits (Place.span instruction.place)
                (Printf.sprintf
                   "a leave of %s that is instruction %d of block %d, not its first"
                   (Core_name.region_text region) index label)
          | Leave_region _ | Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ -> ())
        block.instructions;
      let by_exit =
        match block.terminator with
        | Exit _ -> true
        | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _
        | Tail_call_value _ | Fault _ ->
            false
      in
      List.iter
        (fun target ->
          match (by_exit, leaves_region (target_block (Place.span block.place) blocks target)) with
          | true, true | false, false -> ()
          | false, true ->
              fail Exits (Place.span block.place)
                (Printf.sprintf
                   "block %d goes to block %d, which leaves a region, by other than an exit"
                   label target)
          | true, false ->
              fail Exits (Place.span block.place)
                (Printf.sprintf
                   "block %d exits to block %d, which leaves no region" label target))
        (successors block.terminator))
    blocks

(* [tested_cases blocks]: for each block that one edge alone enters, a
   constructor case of a switch on a variable, that variable and the
   constructor: the case's constructor built the variable's object in the
   block and wherever the block dominates.  The entry is entered by a
   call too. *)
let tested_cases (blocks : Ssa_ir.block array) =
  let entered = Array.make (Array.length blocks) 0 in
  let tested = Array.make (Array.length blocks) None in
  entered.(0) <- 1;
  Array.iter
    (fun (block : Ssa_ir.block) ->
      List.iter
        (fun target -> entered.(target) <- entered.(target) + 1)
        (successors block.terminator);
      match block.terminator with
      | Switch { subject = Var subject; cases; default = _ } ->
          List.iter
            (fun (case : Ssa_ir.case) ->
              match case with
              | Constructor_case { constructor; fields = _; target } ->
                  tested.(target) <- Some (subject, constructor)
              | Value_case _ -> ())
            cases
      | Switch { subject = Constant _; _ }
      | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          ())
    blocks;
  Array.map2 (fun edges tested -> if edges = 1 then tested else None) entered tested

let check_function cx (func : Ssa_ir.func) =
  let span = Core_name.func_span func.name in
  ignore (entry span func);
  List.iter (check_leaf cx span) func.results;
  let blocks = Array.of_list func.blocks in
  let { Dominators.order; idom } = dominators blocks in
  check_exits blocks;
  let stacks = region_stacks func blocks in
  check_open_builds blocks;
  let tested = tested_cases blocks in
  let base = Option.to_list func.region in
  let children = Array.make (Array.length blocks) [] in
  List.iter
    (fun label ->
      if label <> 0 then children.(idom.(label)) <- label :: children.(idom.(label)))
    (List.rev order);
  let rec walk scope label =
    let block : Ssa_ir.block = blocks.(label) in
    let scope =
      List.fold_left (define cx (Place.span block.place))
        {
          scope with
          regions = stacks.(label);
          built =
            (match tested.(label) with
            | Some (subject, constructor) -> Var_map.add_to_list subject constructor scope.built
            | None -> scope.built);
        }
        block.parameters
    in
    let scope =
      List.fold_left
        (fun scope (instruction : Ssa_ir.instruction) ->
          let scope = check_instruction cx ~base ~parameters:block.parameters scope instruction in
          match (constructed instruction.operation, instruction.defined) with
          | Some constructor, [ made ] ->
              { scope with built = Var_map.add_to_list made constructor scope.built }
          | Some _, ([] | _ :: _ :: _) | None, _ -> scope)
        scope block.instructions
    in
    check_terminator cx scope blocks func block;
    List.iter (walk scope) children.(label)
  in
  (* closure code's captures are read from its closure on entry, before its
     entry block, which only a call enters (One_entry); so they are defined
     in every block *)
  let captures =
    match func.role with Direct -> [] | Closure { captures } -> captures
  in
  walk
    (List.fold_left (define cx span)
       { values = Var_map.empty; regions = base; built = Var_map.empty }
       captures)
    0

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
   at their types, a construction or singleton of its datatype, a
   closure of its function type, or a byte string a view's owner refers
   to.  Its contents are checked while only the objects before it are
   declared, so an object references only earlier ones and no reference
   runs in a cycle. *)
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
      match closure_code cx span code with
      | declaration, [] ->
          expect_type Operand_type span ~what:"the constant closure"
            ~expected:(closure_type span declaration) constant.object_type
      | _, _ :: _ ->
          fail Contents span
            (Printf.sprintf "constant object %d is a closure of %s, which captures"
               constant.object_id (Core_name.func_text code)))
  | Owner, Byte_string _ ->
      (* Any bytes: the byte string holds no reference and no constant of
         its own. *)
      ()
  | ( (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
      | Vector _ | Owner | Writer | Function _) as other ),
      (Elements _ | Construction _ | Singleton _ | Closure _ | Byte_string _) ->
      fail Operand_type span
        (Printf.sprintf "constant object %d of type %s holds no value of it"
           constant.object_id (Core_type.text other)));
  cx.objects <- Int_map.add constant.object_id constant cx.objects

let check_program verdict (program : Ssa_ir.program) =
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
      verdict;
      flat_refs = program.flat_refs;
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

let check captures program =
  match check_program captures program with
  | () -> Ok { checked = program; held = captures }
  | exception Violation failure -> Error failure

let program validated = validated.checked
let closure_type (func : Ssa_ir.func) = closure_type (Core_name.func_span func.name) func
let captures_held validated = validated.held
