(* Core_check: checks a core program against the invariants of the core
   IR in one walk: the datatype declarations, then each function's
   parameters and body, a block's bindings in order, after one pass that
   derives each function's role ([roles]).  Every check is a
   guard that raises the module's one exception, [Violation], at the first
   failure; the entry point [check] catches it and answers a result.  Its
   one piece of process state, [checks], counts the programs judged for
   the counting tests and never affects a verdict.

   Scope is passed down the walk: a map from a variable's number to the
   variable defined with it, and the regions open, innermost first.  A
   function starts with its parameters and its region parameter, a
   [Region_block] opens its region for its body only, a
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

module Int_map = Map.Make (Int)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Region_set = Set.Make (struct
  type t = Core_name.region

  let compare = Core_name.compare_region
end)

let signed_byte number = number >= -128 && number <= 127

type invariant =
  | One_definition
  | Scope
  | Declared
  | Operand_type
  | Operation_type
  | Whole_build
  | Scoped_interface
  | Exact_leaves
  | Constant_range
  | Total_switch
  | Known_closure
  | One_entry
  | Region_scope
  | Innermost_region
  | Region_passing

type failure = { invariant : invariant; span : Span.t; what : string }


exception Violation of failure

let invariant_name = function
  | One_definition -> "one definition"
  | Scope -> "scope"
  | Declared -> "declared"
  | Operand_type -> "operand type"
  | Operation_type -> "operation type"
  | Whole_build -> "whole build"
  | Scoped_interface -> "scoped interface"
  | Exact_leaves -> "exact leaves"
  | Constant_range -> "constant range"
  | Total_switch -> "total switch"
  | Known_closure -> "known closure"
  | One_entry -> "one entry"
  | Region_scope -> "region scope"
  | Innermost_region -> "innermost region"
  | Region_passing -> "region passing"

let fail invariant span what = raise (Violation { invariant; span; what })

(* Roles *)

type role = Direct | Closure

(* A validated program with what the checker derived for it, which every
   later reader takes from here: the roles of its functions, the code of
   the closure each variable known to hold one holds ([closure_vars]:
   every variable a [Fn] defines, every captured parameter whose capture
   is known), and its constant objects by number. *)
type t = {
  program : Core_ir.program;
  roles : Core_name.func -> role;
  closure_vars : Core_name.func Var_map.t;
  numbered_objects : Core_ir.constant_object Int_map.t;
}

module Func_set = Set.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

(* Closure code is every function that some reference names in a closure
   role, so one such reference anywhere in the program decides it: the
   code of a [Fn] or of a constant closure, the code a capture is known to
   hold a closure of, and the callee of a call with an environment.  A
   plain call and an entry are not such references; the checker refuses them where they name
   closure code. *)
let roles (program : Core_ir.program) : Core_name.func -> role =
  let of_binding names (binding : Core_ir.binding) =
    match binding.computation with
    | Fn { code; placement = _; captures = _ } -> Func_set.add code names
    | Call_with_environment { callee; region = _; environment = _; arguments = _ } ->
        Func_set.add callee names
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
    | Call_value _ | Scoped_call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
    | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
    | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ->
        names
  in
  let of_function names (func : Core_ir.func) =
    let names =
      List.fold_left
        (fun names (capture : Core_ir.capture) ->
          match capture.known with
          | Some code -> Func_set.add code names
          | None -> names)
        names func.captured
    in
    List.fold_left of_binding names (Core_tree.bindings func.body)
  in
  let of_object names (constant : Core_ir.constant_object) =
    match constant.contents with
    | Closure code -> Func_set.add code names
    | Elements _ | Construction _ | Singleton _ | Byte_string _ -> names
  in
  let closure_code =
    List.fold_left of_object
      (List.fold_left of_function Func_set.empty program.functions)
      program.objects
  in
  fun func -> if Func_set.mem func closure_code then Closure else Direct

(* Why a function is closure code, for the refusals of [One_entry]. *)
let why_closure_code =
  "a function value, a known capture or a call with an environment names it"

(* The walk's state: the program's declarations, the variables and
   regions it has defined so far anywhere in the program, the constant
   objects declared
   so far, and, for each of them that is a
   closure of known code on every path, that code: a variable a [Fn]
   defines, and a captured parameter whose capture is [known]. *)
type cx = {
  datatypes : Core_ir.datatype_declaration Datatype_map.t;
  functions : Core_ir.func Func_map.t;
  role : Core_name.func -> role;
  mutable objects : Core_ir.constant_object Int_map.t;
  mutable defined : Var_set.t;
  mutable defined_regions : Region_set.t;
  mutable known : Core_name.func Var_map.t;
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

let rec check_leaf cx span leaf =
  match (leaf : Core_type.leaf) with
  | Integer _ | Float _ | Bool | Char | Owner | Writer -> ()
  | Datatype datatype -> ignore (declaration cx span datatype)
  | Ref held | Array held | Vector held -> List.iter (check_leaf cx span) held
  | Function { parameters; results; _ } ->
      List.iter (check_leaf cx span) parameters;
      List.iter (check_leaf cx span) results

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

(* What a point of a function sees: its variables in scope, and the
   regions open there, innermost first. *)
type scope = { vars : Core_name.var Var_map.t; open_regions : Core_name.region list }

let add_scope scope vars =
  { scope with vars = List.fold_left (fun vars var -> Var_map.add var var vars) scope.vars vars }

(* Regions *)

let define_region cx region =
  if Region_set.mem region cx.defined_regions then
    fail One_definition (Core_name.region_span region)
      (Printf.sprintf "region %s is defined twice" (Core_name.region_text region));
  cx.defined_regions <- Region_set.add region cx.defined_regions

(* [check_region scope span ~what region]: [region], which [what] names,
   is open here, so it belongs to this function, and it is the innermost
   open region, the top of the one bump stack an allocation may use. *)
let check_region scope span ~what region =
  match scope.open_regions with
  | innermost :: _ when Core_name.same_region innermost region -> ()
  | innermost :: _ when List.exists (Core_name.same_region region) scope.open_regions ->
      fail Innermost_region span
        (Printf.sprintf "%s names %s, which is open but not the innermost open region, %s"
           what (Core_name.region_text region) (Core_name.region_text innermost))
  | _ :: _ | [] ->
      fail Region_scope span
        (Printf.sprintf "%s names %s, which is not a region of this function open here"
           what (Core_name.region_text region))

let check_placement scope span ~what (placement : Core_ir.placement) =
  match placement with
  | Heap -> ()
  | In region -> check_region scope span ~what region

(* A datatype of option's shape around [array]: two constructors, one
   with no payload, which the runtime's null stands for, and one whose
   payload is [array] alone, so Layout gives it the nullable reference
   whose null is the one without. *)
let is_array_option (declaration : Core_ir.datatype_declaration)
    (array : Core_type.leaf) =
  match
    List.map
      (fun (constructor : Core_ir.constructor_declaration) ->
        constructor.payload_types)
      declaration.constructors
  with
  | [ []; [ carried ] ] | [ [ carried ]; [] ] -> Core_type.equal carried array
  | _ -> false

(* A checked new array defines one leaf of a datatype of option's shape
   around [array]. *)
let check_array_option cx span ~result_types (array : Core_type.leaf) =
  let fits =
    match result_types with
    | [ Core_type.Datatype datatype ] ->
        is_array_option (declaration cx span datatype) array
    | []
    | [
        ( Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner | Writer
        | Function _ );
      ]
    | _ :: _ :: _ ->
        false
  in
  if not fits then
    fail Operand_type span
      (Printf.sprintf "a checked new array gives %s, not an option of %s"
         (String.concat ", " (List.map Core_type.text result_types))
         (Core_type.text array))

type defined =
  | Leaves of Core_type.leaf list
  | Option_then of { payload : Core_type.leaf list; after : Core_type.leaf list }

let defines declaration defined (found : Core_type.leaf list) =
  match (defined, found) with
  | Leaves leaves, _ -> List.equal Core_type.equal leaves found
  | Option_then { payload; after }, Datatype datatype :: rest ->
      let payload_types (constructor : Core_ir.constructor_declaration) =
        constructor.payload_types
      in
      List.equal
        (List.equal Core_type.equal)
        (List.map payload_types (declaration datatype).Core_ir.constructors)
        [ []; payload ]
      && List.equal Core_type.equal after rest
  | ( Option_then _,
      ( []
      | ( Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner | Writer
        | Function _ )
        :: _ ) ) ->
      false

(* What a receive defines of where its message came from: what the program reads
   and what it does not. *)
let origin_defined = function
  | Some origin -> ([ origin ], [])
  | None -> ([], Core_ir.origin_words)

(* Whether what the program reads of an origin is the datatype whose values the
   words of a receive are. *)
let reads_origins declaration : Core_type.leaf option -> bool = function
  | None -> true
  | Some (Datatype datatype) ->
      List.equal
        (List.equal Core_type.equal)
        (List.map
           (fun (constructor : Core_ir.constructor_declaration) -> constructor.payload_types)
           (declaration datatype).Core_ir.constructors)
        Core_ir.origin_payloads
  | Some
      ( Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner | Writer
      | Function _ ) ->
      false

let message_step_types (step : Core_ir.message_step) : Core_type.leaf list * defined =
  let words = Core_ir.address_leaves in
  let service : Core_type.leaf = Integer U32 in
  match step with
  | Send { destination = To_process _; message; value = _ } ->
      (words @ message.leaves, Leaves [ Integer U32 ])
  | Send { destination = To_service _; message; value = _ } ->
      (service :: message.leaves, Leaves [ Integer U32 ])
  | Receive { placement = _; message; origin } ->
      let read, unread = origin_defined origin in
      ([], Leaves (message.leaves @ read @ unread))
  | Own_address -> ([], Leaves words)
  | Service_address _ ->
      ([ service ], Option_then { payload = Core_ir.address_leaves; after = [] })
  | Receive_by { deadline = _; closes; message; origin; given } ->
      let read, unread = origin_defined origin in
      let payload = message.leaves @ read in
      ( Integer U64 :: List.map (fun _ : Core_type.leaf -> Integer U32) (Option.to_list closes),
        (match given with
        | Whole_option -> Option_then { payload; after = unread }
        | Beside_message -> Leaves ((Core_type.Integer U32 :: payload) @ unread)) )
  | Instant_after _ -> ([ Integer U64 ], Leaves [ Integer U64 ])
  | Sleep _ -> ([ Integer U64 ], Leaves [])
  | Device_call { takes; answers; arguments = _; device = _; need = _; operation = _ } ->
      (Integer U32 :: takes, Leaves answers)
  | Timer { duration = _; repeats = _; message; value = _ } ->
      (Integer U64 :: message.leaves, Leaves [ Integer U32 ])
  | Watch { device = _; message; value = _ } ->
      (Integer U32 :: message.leaves, Leaves [ Integer U32 ])
  | Cancel _ -> ([ Integer U32 ], Leaves [])
  | Expect -> ([], Leaves (Core_ir.reply_address_leaves @ [ Integer U32 ]))
  | Reply { target = _; serial = _; message; value = _ } ->
      (Core_ir.reply_address_leaves @ message.leaves, Leaves [ Integer U32 ])

(* [check_passed_region scope span ~callee ~takes region]: a call passes
   a region exactly when [callee], which [takes] one or not, does, and
   the region it passes is its own innermost. *)
let check_passed_region scope span ~callee ~takes (region : Core_name.region option) =
  match (takes, region) with
  | true, Some region -> check_region scope span ~what:"the call" region
  | false, None -> ()
  | true, None ->
      fail Region_passing span
        (Printf.sprintf "the call passes no region to %s, which takes one" callee)
  | false, Some region ->
      fail Region_passing span
        (Printf.sprintf "the call passes %s to %s, which takes no region"
           (Core_name.region_text region) callee)


(* [constant_type cx span constant] is the constant's type, once it is a
   value of that type. *)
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
      expect_count span ~what:"the constant's payload"
        ~expected:(List.length payload_types)
        (List.length payload);
      List.iter2
        (fun expected constant ->
          expect_type span ~what:"the constant's payload" ~expected
            (constant_type cx span constant))
        payload_types payload;
      Datatype constructor.datatype
  | Object { object_id; object_type } ->
      (match Int_map.find_opt object_id cx.objects with
      | Some (declared : Core_ir.constant_object) ->
          expect_type span ~what:"the constant object" ~expected:declared.object_type
            object_type
      | None ->
          fail Declared span
            (Printf.sprintf "constant object %d is not declared before this use" object_id));
      object_type

(* [operand_type cx scope span operand] is the operand's type, once it is
   the variable in scope or a constant of its type. *)
let operand_type cx scope span (operand : Core_ir.operand) =
  match operand with
  | Constant constant -> constant_type cx span constant
  | Var var ->
      (match Var_map.find_opt var scope.vars with
      | Some defined when Core_name.same_var defined var -> ()
      | Some _ | None ->
          fail Scope span
            (Printf.sprintf "%s is used outside the scope of its definition"
               (Core_name.var_text var)));
      Core_name.var_type var

(* A region's ceiling is a count of bytes below 2^32: a stated one in
   range, a computed one a [u32] defined before the block. *)
let check_limit cx scope span (limit : Core_ir.limit) =
  match limit with
  | Stated count ->
      if
        Exact.compare count Exact.zero < 0
        || Exact.compare count (Exact.of_unsigned_int64 0xFFFF_FFFFL) > 0
      then
        fail Constant_range span
          (Printf.sprintf "a region limit of %s bytes, not a count below 2^32"
             (Exact.to_string count))
  | Computed count ->
      expect_type span ~what:"a region limit" ~expected:(Integer U32)
        (operand_type cx scope span count)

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
   operation defines at [at], or [None] where SMLMicro does not define the
   operation at that type; [nullary datatype] tells whether the instance
   is an enumeration whose constructors carry no payload. *)
let operation_result ~nullary (operation : Infix.operation)
    (at : Core_type.leaf) : Core_type.leaf option =
  match (operation, at) with
  | ( Arithmetic (Add | Subtract | Multiply | Floor_divide | Floor_modulo),
      Integer _ ) ->
      Some at
  | Arithmetic (Add | Subtract | Multiply | Float_divide), Float _ -> Some at
  | Ordering _, (Integer _ | Float _ | Char) -> Some Bool
  | Equality _, (Integer _ | Char | Bool) -> Some Bool
  | Equality Equal_to, (Float _ | Owner) -> Some Bool
  | Equality Not_equal_to, (Float _ | Owner) -> None
  | Equality _, Datatype datatype ->
      if nullary datatype then Some Bool else None
  | Arithmetic Float_divide, (Integer _ | Bool | Char | Datatype _)
  | Arithmetic (Floor_divide | Floor_modulo), Float _
  | ( Arithmetic (Add | Subtract | Multiply | Floor_divide | Floor_modulo),
      (Bool | Char | Datatype _) )
  | Ordering _, (Bool | Datatype _)
  | (Arithmetic _ | Ordering _), Owner
  | ( (Arithmetic _ | Ordering _ | Equality _),
      (Ref _ | Array _ | Vector _ | Writer | Function _) ) ->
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
  | Value_case { value = Float pattern; _ } -> Int64.to_string (Float_pattern.bits pattern)
  | Value_case { value = Object { object_id; _ }; _ } -> "object " ^ Int.to_string object_id

(* [value_count cx span subject] is how many values a switch without a
   default must name: every constructor or both booleans.  An integer or
   a character switch always has a default, so it has no such count. *)
let value_count cx span (subject : Core_type.leaf) =
  match subject with
  | Bool -> Some 2
  | Datatype datatype ->
      Some (List.length (declaration cx span datatype).constructors)
  | Integer _ | Float _ | Char | Ref _ | Array _ | Vector _ | Owner | Writer
  | Function _ ->
      None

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

(* [conversion_defined ~from ~into misfit]: SMLMicro converts between two
   different integer types, faulting, keeping the low bits or holding every
   value, and between
   [char] and [u8], where every value fits; a float's [toBits] and
   [fromBits] keep every bit, between the float and the unsigned integer
   of its width; and the VM's float family converts between the two
   formats and from [i32], [i64] and [u64] to the nearest float, and from
   a float to [i32] or [i64] under a rounding.  Selection has an opcode
   for each conversion defined here and for no other. *)
let conversion_defined ~(from : Core_type.leaf) ~(into : Core_type.leaf)
    (misfit : Core_ir.misfit) =
  let integer_misfit =
    match misfit with
    | Fault_overflow | Keep_low_bits | Always_fits -> true
    | Keep_high_word | Same_bits | Nearest_float | Rounded _ -> false
  in
  match (from, into) with
  | Integer (I64 | U64), Integer (I32 | U32) when misfit = Keep_high_word -> true
  | Integer _, Integer _ -> integer_misfit && not (Core_type.equal from into)
  | Float format, Integer integer | Integer integer, Float format
    when misfit = Same_bits ->
      integer = Primitive.bits_type format
  | Float source, Float target -> misfit = Nearest_float && source <> target
  | Integer (I32 | I64 | U64), Float _ -> misfit = Nearest_float
  | Float _, Integer (I32 | I64) -> (
      match misfit with
      | Rounded _ -> true
      | Fault_overflow | Keep_low_bits | Always_fits | Keep_high_word | Same_bits | Nearest_float -> false)
  | Char, Integer U8 | Integer U8, Char -> misfit = Fault_overflow
  | Char, Integer (I8 | I16 | I32 | I64 | U16 | U32 | U64)
  | Integer (I8 | I16 | I32 | I64 | U16 | U32 | U64), Char
  | (Bool | Char | Datatype _), (Bool | Char | Datatype _)
  | Integer (I8 | I16 | U8 | U16 | U32), Float _
  | Float _, Integer (I8 | I16 | U8 | U16 | U32 | U64)
  | Float _, (Bool | Char | Datatype _)
  | (Bool | Char | Datatype _), Float _
  | Integer _, (Bool | Datatype _)
  | (Bool | Datatype _), Integer _
  | (Ref _ | Array _ | Vector _ | Owner | Writer | Function _), _
  | _, (Ref _ | Array _ | Vector _ | Owner | Writer | Function _) ->
      false

(* The type of a shift's count, a [word], and of the other operand of
   every other integer operation, the type the operation is at. *)
let right_operand_type (operation : Core_ir.integer_operation) at :
    Core_type.leaf =
  match operation with
  | Shift_left | Shift_right_logical | Shift_right_arithmetic -> Integer U32
  | Quotient | Remainder | And | Or | Xor | Low_product -> Integer at

let field_width_fault width =
  if width >= 1 && width <= 64 then None
  else Some (Printf.sprintf "an integer field of %d bits" width)

(* What keeps the low [width] bits of [value] from being a field. *)
let integer_bits_fault ~type_of ~value ~width =
  match (field_width_fault width, type_of value) with
  | (Some _ as fault), _ -> fault
  | None, Core_type.Integer integer ->
      let form = Types.integer_form integer in
      let held = if form.bits <= Isa.slot_bits then Isa.slot_bits else 2 * Isa.slot_bits in
      if width <= held then None
      else
        Some
          (Printf.sprintf "a field of %d bits of a value of type %s" width
             (Types.integer_name integer))
  | ( None,
      ((Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner
        | Writer | Function _) as
       found) ) ->
      Some ("a field of a value of type " ^ Core_type.text found)

(* What keeps a write to an open build from being one: it takes what a field
   does and a character's byte. *)
let put_fault ~type_of ~value ~width =
  if width = 8 && Core_type.equal (type_of value) Char then None
  else integer_bits_fault ~type_of ~value ~width

let build_fault ~type_of (build : Core_ir.build) =
  let of_type what expected operand =
    let found = type_of operand in
    if Core_type.equal found expected then None
    else
      Some
        (Printf.sprintf "%s of type %s where %s is expected" what (Core_type.text found)
           (Core_type.text expected))
  in
  let field_fault : Core_ir.build_field -> string option = function
    | Integer_bits { value; width } -> integer_bits_fault ~type_of ~value ~width
    | Copied { owner; offset; length } ->
        List.find_map Fun.id
          (List.map2 (of_type "a leaf of a copied view") Core_ir.view_leaves
             [ owner; offset; length ])
    | Zeros count -> of_type "a count of zeros" (Integer I32) count
  in
  (* The sum of the widths, where every field is an integer's.  Beside a
     copy or zeros the length may be computed, or a constant no value can
     have, where a check before the build or its reserve faults. *)
  let whole =
    List.fold_left
      (fun bits (field : Core_ir.build_field) ->
        match (bits, field) with
        | Some bits, Integer_bits { width; value = _ } -> Some (bits + width)
        | None, _ | Some _, (Copied _ | Zeros _) -> None)
      (Some 0) build.fields
  in
  let length_fault () =
    match (of_type "a length" (Integer I32) build.length, whole) with
    | (Some _ as fault), _ -> fault
    | None, None -> None
    | None, Some bits when Core_ir.constant_integer build.length <> Some bits ->
        Some (Printf.sprintf "a length that is not the constant %d of its fields" bits)
    | None, Some bits ->
        let whole_bytes, held =
          match build.place with
          | Made { string = Bytes_view; placement = _ } -> (true, true)
          | Made { string = Bits_view; placement = _ } -> (false, true)
          (* A length no block holds is an outcome of the append. *)
          | Appended_to _ -> (true, false)
        in
        if whole_bytes && bits mod 8 <> 0 then
          Some (Printf.sprintf "a bytes value of %d bits" bits)
        else if held && bits > Core_ir.string_bits_max then
          Some
            (Printf.sprintf "a value of %d bits, above the limit of %d" bits
               Core_ir.string_bits_max)
        else None
  in
  let writer_fault =
    match build.place with
    | Made _ -> None
    | Appended_to writer -> of_type "a writer" Core_type.Writer writer
  in
  match writer_fault :: List.map field_fault build.fields |> List.find_map Fun.id with
  | Some _ as fault -> fault
  | None -> length_fault ()

(* [scalar_signature ~nullary computation]: for an operation, an integer
   operation, a conversion, a window load, a byte reversal or a field's
   check, the types of its operands and those of the leaves it defines, or what is wrong
   where it is not defined at its types; [None] for any other
   computation. *)
let scalar_signature ~nullary (computation : Core_ir.computation) =
  match computation with
  | Operation { operation; at; left = _; right = _ } -> (
      match operation_result ~nullary operation at with
      | Some gives -> Some (Ok ([ at; at ], [ gives ]))
      | None ->
          Some
            (Error
               (Printf.sprintf "the operation is not defined at %s"
                  (Core_type.text at))))
  | Integer_operation { operation; at; left = _; right = _ }
    when operation = Low_product && (Types.integer_form at).bits < 32 ->
      Some
        (Error
           (Printf.sprintf "no low bits of a product at %s"
              (Core_type.text (Integer at))))
  | Integer_operation { operation; at; left = _; right = _ } ->
      Some (Ok ([ Integer at; right_operand_type operation at ], [ Integer at ]))
  | Convert { from; into; misfit; operand = _ } ->
      if conversion_defined ~from ~into misfit then Some (Ok ([ from ], [ into ]))
      else
        Some
          (Error
             (Printf.sprintf "no conversion from %s to %s%s"
                (Core_type.text from) (Core_type.text into)
                (match misfit with
                | Fault_overflow -> ""
                | Keep_low_bits -> " that keeps the low bits"
                | Always_fits -> " that holds every value"
                | Keep_high_word -> " that keeps the high word"
                | Same_bits -> " that keeps every bit"
                | Nearest_float -> " to the nearest float"
                | Rounded rounding ->
                    " by " ^ Float_rounding.name rounding)))
  | Load_window { counted = In_bytes; width; displacement; owner = _; offset = _ } ->
      if width = 8 && signed_byte displacement then
        Some (Ok ([ Owner; Integer I32 ], [ Integer (Core_ir.window_integer width) ]))
      else
        Some
          (Error
             (Printf.sprintf "a window of %d bits, %d bytes past its offset" width displacement))
  | Load_window { counted = In_bits; width; displacement; owner = _; offset = _ } ->
      (* The instruction's window holds these and no other: a wider
         window, or one farther from its base, has no encoding. *)
      if width < 1 || width > Isa.window_bits_max then
        Some (Error (Printf.sprintf "a window of %d bits" width))
      else if displacement < 0 || displacement > Isa.window_displacement_max
      then
        Some
          (Error (Printf.sprintf "a window %d bits from its base" displacement))
      else
        let gives = Core_ir.window_integer width in
        Some (Ok ([ Owner; Integer I32 ], [ Integer gives ]))
  | Reverse_bytes { at; count; operand = _ } ->
      (* The reversal leaves zeros above the bytes it reverses, a value of
         an unsigned word or pair, not of a narrower or a signed type. *)
      let bytes = (Types.integer_form at).bits / 8 in
      if (at = U32 || at = U64) && count >= 2 && count <= bytes then
        Some (Ok ([ Integer at ], [ Integer at ]))
      else
        Some
          (Error
             (Printf.sprintf "a reversal of %d bytes at %s" count
                (Types.integer_name at)))
  | Check_field { at; field; operand = _ } ->
      Some
        (match field_width_fault field.bits with
        | None -> Ok ([ Integer at ], [])
        | Some what -> Error what)
  | Fault _ | Call _ | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _
  | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
  | Length _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ->
      None

let held_leaf (ref : Core_type.leaf) leaf =
  match ref with
  | Ref held -> (
      match if leaf < 0 then None else List.nth_opt held leaf with
      | Some held -> Ok held
      | None ->
          Error
            (Printf.sprintf "the ref holds no leaf %d: it holds %d" leaf
               (List.length held)))
  | ( Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _
    | Owner | Writer | Function _ ) as
    other ->
      Error
        (Printf.sprintf "a ref's operation is applied to a %s"
           (Core_type.text other))

let index_type : Core_type.leaf = Integer I32

let element_leaves ~writable (indexed : Core_type.leaf) =
  match indexed with
  | Array element -> Ok element
  | Vector element when not writable -> Ok element
  | ( Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Vector _ | Owner | Writer
    | Function _ ) as other ->
      Error
        (Printf.sprintf "an element operation is applied to a %s, not %s"
           (Core_type.text other)
           (if writable then "an array" else "an array or a vector"))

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

(* Functions and their closures *)

(* [split_at count list] is the first [count] elements of [list] and the
   rest. *)
let rec split_at count list =
  match list with
  | first :: rest when count > 0 ->
      let taken, left = split_at (count - 1) rest in
      (first :: taken, left)
  | [] | _ :: _ -> ([], list)

(* How many of [func]'s parameters are captured: its captures' leaves. *)
let captured_leaves (func : Core_ir.func) =
  List.fold_left
    (fun sum (capture : Core_ir.capture) -> sum + capture.leaves)
    0 func.captured

let split_by_capture (func : Core_ir.func) values =
  let own = List.length values - captured_leaves func in
  if own < 0 then None
  else
    let own_values, captured = split_at own values in
    let _, by_capture =
      List.fold_left_map
        (fun rest (capture : Core_ir.capture) ->
          let leaves, rest = split_at capture.leaves rest in
          (rest, leaves))
        captured func.captured
    in
    Some (own_values, by_capture)

(* [split_parameters span func] is [func]'s own parameters and its
   captured ones, the last as many as its captures have leaves.  Each
   capture holds a leaf: one of none would make a function that records a
   capture yet captures no operand, so that whether its closure captures
   nothing would have two answers. *)
let split_parameters span (func : Core_ir.func) =
  List.iter
    (fun (capture : Core_ir.capture) ->
      if capture.leaves < 1 then
        fail Exact_leaves span
          (Printf.sprintf "function %s: capture %s holds no leaf"
             (Core_name.func_text func.name) capture.variable))
    func.captured;
  match split_by_capture func func.parameters with
  | Some (own, by_capture) -> (own, List.concat by_capture)
  | None ->
      fail Exact_leaves span
        (Printf.sprintf
           "function %s: %d captured leaves, more than its parameters (%d)"
           (Core_name.func_text func.name)
           (captured_leaves func)
           (List.length func.parameters))

(* The types of [vars], in order. *)
let leaf_types vars = List.map Core_name.var_type vars

(* The own parameters of [func] and its results, each with its mark:
   one mark for each, or the function fails. *)
let marked_positions span (func : Core_ir.func) =
  let own = leaf_types (fst (split_parameters span func)) in
  let pair what leaves marks =
    if List.compare_lengths leaves marks <> 0 then
      fail Exact_leaves span
        (Printf.sprintf "%d marks for %d %s of %s" (List.length marks)
           (List.length leaves) what
           (Core_name.func_text func.name))
    else List.combine leaves marks
  in
  ( pair "own parameters" own func.marks.parameter_marks,
    pair "results" func.results func.marks.result_marks )

(* The type of a closure of [func]: its own parameters to its results,
   passing a region where [func] takes one. *)
let closure_type span (func : Core_ir.func) : Core_type.leaf =
  let parameters, results = marked_positions span func in
  Function
    (Core_type.function_type ~passes_region:(Option.is_some func.region) ~parameters
       ~results)

(* The code each captured parameter of [func] is known to hold a closure
   of, in the order of the captured parameters, [None] where it is not
   known. *)
let known_codes (func : Core_ir.func) =
  List.concat_map
    (fun (capture : Core_ir.capture) ->
      List.init capture.leaves (fun _ -> capture.known))
    func.captured

let closures_defined (binding : Core_ir.binding) =
  match binding.computation with
  | Fn { code; placement = _; captures = _ } ->
      List.map (fun closure -> (closure, code)) binding.defined
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _
  | Region_block _ ->
      []

let closure_code ~known ~closure_object (operand : Core_ir.operand) =
  match operand with
  | Var var -> known var
  | Constant (Object { object_id; object_type = _ }) -> closure_object object_id
  | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) -> None

(* The code of the constant object [object_id] of [objects] where it is a
   closure. *)
let closure_object objects object_id =
  match Int_map.find_opt object_id objects with
  | Some ({ contents = Closure code; _ } : Core_ir.constant_object) -> Some code
  | Some { contents = Elements _ | Construction _ | Singleton _ | Byte_string _; _ }
  | None ->
      None

(* [check_known cx span ~what code operand]: [operand] is a closure of
   [code] on every path, so a direct call of [code] may take its
   environment from it.  A join, a call's result or any value but a [Fn]
   of [code], a constant closure of it or a captured parameter known to be
   one never is. *)
let check_known cx span ~what code operand =
  let known =
    match
      closure_code
        ~known:(fun var -> Var_map.find_opt var cx.known)
        ~closure_object:(closure_object cx.objects)
        operand
    with
    | Some found -> Core_name.same_func found code
    | None -> false
  in
  if not known then
    fail Known_closure span
      (Printf.sprintf "%s is not a closure of %s on every path" what
         (Core_name.func_text code))

(* [check_known_captures cx span func captured]: each of [captured], the
   values given for [func]'s captured parameters by a direct call or a
   [Fn], is a closure of the code its capture is known to hold. *)
let check_known_captures cx span (func : Core_ir.func) captured =
  List.iter2
    (fun known operand ->
      Option.iter
        (fun code ->
          check_known cx span
            ~what:
              (Printf.sprintf "a capture of %s"
                 (Core_name.func_text func.name))
            code operand)
        known)
    (known_codes func) captured

(* The walk.  [result_types] is the types of the leaves a computation or a
   block must give. *)

let is_one_datatype : Core_type.leaf list -> bool = function
  | [ Datatype _ ] -> true
  | []
  | ( Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
    | Function _ )
    :: _ ->
      false

(* The type of the callback of a scoped call of [operation], held to what the
   operation lends and closes with and to the three properties that keep what is
   lent inside the call. *)
let scoped_interface span (operation : Device_kind.call) (callback : Core_type.leaf) =
  let broken what =
    fail Scoped_interface span
      (Printf.sprintf "the callback of %s %s" (Device_kind.spelled operation) what)
  in
  let equal = List.equal Core_type.equal in
  match callback with
  | Function interface ->
      let lent, closes =
        match operation.called.form with
        | Take -> (Core_ir.view_leaves, fun _ -> true)
        | Take_prefix -> (Core_ir.view_leaves, equal [ index_type ])
        | Fill -> ([ Core_type.Writer ], is_one_datatype)
        | Call -> broken "is of an operation that lends nothing"
      in
      if not (equal interface.parameters lent) then broken "takes other leaves than are lent";
      if not (closes interface.results) then broken "gives what its close does not read";
      let marked_as mark leaf (given : Core_type.mark) = given = mark || not (Core_type.borrows leaf) in
      if not (List.for_all2 (marked_as Local) interface.parameters interface.marks.parameter_marks)
      then broken "may keep what is lent: a parameter is not local";
      if not (List.for_all2 (marked_as Plain) interface.results interface.marks.result_marks) then
        broken "may give back what is lent: a result is local";
      if interface.passes_region then broken "takes a region, and the scope's has no name";
      interface
  | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer ->
      broken "is no function value"

let rec check_block cx scope span ~result_types (block : Core_ir.block) =
  let scope = List.fold_left (check_binding cx) scope block.bindings in
  check_operands cx scope span ~what:"the block's result" result_types
    block.result

and check_binding cx scope (binding : Core_ir.binding) =
  let result_types = List.map Core_name.var_type binding.defined in
  check_computation cx scope binding.span ~result_types binding.computation;
  List.iter (define cx) binding.defined;
  List.iter
    (fun (closure, code) -> cx.known <- Var_map.add closure code cx.known)
    (closures_defined binding);
  add_scope scope binding.defined

and check_computation cx scope span ~result_types
    (computation : Core_ir.computation) =
  match computation with
  | Operation { at; left; right; operation = _ } ->
      check_leaf cx span at;
      check_scalar cx scope span ~result_types computation [ left; right ]
  | Integer_operation { operation; at = _; left = _; right = _ } when operation = Low_product ->
      fail Operation_type span "a core program multiplies with no check for overflow"
  | Integer_operation { left; right; operation = _; at = _ } ->
      check_scalar cx scope span ~result_types computation [ left; right ]
  | Convert { misfit; from = _; into = _; operand = _ }
    when misfit = Always_fits || misfit = Keep_high_word ->
      fail Operation_type span
        "a core program converts with no check of what the target holds"
  | Convert { operand; from = _; into = _; misfit = _ }
  | Reverse_bytes { operand; at = _; count = _ }
  | Check_field { operand; at = _; field = _ } ->
      check_scalar cx scope span ~result_types computation [ operand ]
  | Build build -> (
      (match build.place with
      | Made { placement; string = _ } -> check_placement scope span ~what:"the build" placement
      | Appended_to _ -> ());
      match build_fault ~type_of:(operand_type cx scope span) build with
      | Some what -> fail Whole_build span what
      | None -> check_gives span ~result_types (Core_ir.build_leaves build.place))
  | Build_step step -> (
      let operands = check_operands cx scope span ~what:"the build step's operands" in
      match step with
      | Reserve { placement; length } ->
          check_placement scope span ~what:"the reserve" placement;
          operands [ index_type ] [ length ];
          check_gives span ~result_types []
      | Copy { owner; offset; length } ->
          operands Core_ir.view_leaves [ owner; offset; length ];
          check_gives span ~result_types []
      | Put { value; width } -> (
          match put_fault ~type_of:(operand_type cx scope span) ~value ~width with
          | Some what -> fail Whole_build span what
          | None -> check_gives span ~result_types [])
      | Seal { placement } ->
          check_placement scope span ~what:"the seal" placement;
          check_gives span ~result_types Core_ir.view_leaves)
  | Message_step step -> (
      let check_origin origin =
        if not (reads_origins (declaration cx span) origin) then
          fail Operand_type span "the message step gives its origin as another type"
      in
      (match step with
      | Receive { placement; message = _; origin } ->
          check_placement scope span ~what:"the received message" placement;
          check_origin origin
      | Receive_by { origin; deadline = _; closes = _; message = _; given = _ } ->
          check_origin origin
      | Send _ | Instant_after _ | Sleep _ | Timer _ | Device_call _ | Watch _ | Cancel _ | Expect | Reply _ | Own_address
      | Service_address _ ->
          ());
      let operands, defined = message_step_types step in
      check_operands cx scope span ~what:"the message step's operands" operands
        (Core_ir.message_step_operands step);
      match defined with
      | Leaves leaves -> check_gives span ~result_types leaves
      | Option_then _ ->
          if not (defines (declaration cx span) defined result_types) then
            fail Operand_type span "the message step gives no option of what it finds")
  | Load_window { owner; offset; counted = _; width = _; displacement = _ } ->
      check_scalar cx scope span ~result_types computation [ owner; offset ]
  (* It never gives its leaves, so they may be of any declared type. *)
  | Fault _ -> List.iter (check_leaf cx span) result_types
  | Call { callee = func; region; arguments; contract } ->
      let declaration = callee cx span func in
      check_passed_region scope span ~callee:(Core_name.func_text func)
        ~takes:(Option.is_some declaration.region) region;
      (* A contract is the callee's own positions with other marks: one
         for each argument, of a callee that captures nothing, and one for
         each result. *)
      Option.iter
        (fun (marks : Core_type.marks) ->
          if
            declaration.captured <> []
            || List.compare_lengths marks.parameter_marks arguments <> 0
            || List.compare_lengths marks.result_marks declaration.results <> 0
          then
            fail Exact_leaves span
              (Printf.sprintf
                 "a call of %s through a contract that is not its positions"
                 (Core_name.func_text func)))
        contract;
      (match cx.role func with
      | Direct -> ()
      | Closure ->
          fail One_entry span
            (Printf.sprintf "a plain call of %s, which is closure code: %s"
               (Core_name.func_text func) why_closure_code));
      let parameters = List.map Core_name.var_type declaration.parameters in
      check_operands cx scope span ~what:"the arguments" parameters arguments;
      let own = List.length (fst (split_parameters span declaration)) in
      check_known_captures cx span declaration
        (List.filteri (fun i _ -> i >= own) arguments);
      check_gives span ~result_types declaration.results
  | Call_with_environment { callee = func; region; environment; arguments } ->
      let declaration = callee cx span func in
      check_passed_region scope span ~callee:(Core_name.func_text func)
        ~takes:(Option.is_some declaration.region) region;
      let own, _ = split_parameters span declaration in
      check_operands cx scope span ~what:"the arguments" (leaf_types own)
        arguments;
      check_operands cx scope span ~what:"the environment"
        [ closure_type span declaration ]
        [ environment ];
      check_known cx span ~what:"the environment" func environment;
      check_gives span ~result_types declaration.results
  | Fn { code; placement; captures } ->
      check_placement scope span ~what:"the closure" placement;
      let declaration = callee cx span code in
      let _, captured = split_parameters span declaration in
      check_operands cx scope span ~what:"the captures" (leaf_types captured)
        captures;
      check_known_captures cx span declaration captures;
      check_gives span ~result_types [ closure_type span declaration ]
  | Call_value { callee; applied = _; region; arguments } -> (
      match operand_type cx scope span callee with
      | Function { passes_region; parameters; results; _ } ->
          check_passed_region scope span ~callee:"the function value"
            ~takes:passes_region region;
          check_operands cx scope span ~what:"the arguments" parameters
            arguments;
          check_gives span ~result_types results
      | ( Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
        | Vector _ | Owner | Writer ) as other ->
          fail Operand_type span
            (Printf.sprintf "a call through a leaf of type %s"
               (Core_type.text other)))
  | Scoped_call { operation; need = _; device; arguments; callback } ->
      check_operands cx scope span ~what:"the operands of the scoped call"
        (Integer U32 :: Core_ir.device_arguments operation.called)
        (device :: arguments);
      let interface = scoped_interface span operation (operand_type cx scope span callback) in
      check_gives span ~result_types (Integer U32 :: Integer U32 :: interface.results)
  | Construct { constructor; placement; payload } ->
      check_placement scope span ~what:"the constructor" placement;
      let payload_types = constructor_payload cx span constructor in
      check_operands cx scope span ~what:"the payload" payload_types payload;
      check_gives span ~result_types [ Datatype constructor.datatype ]
  | New_ref { placement; contents } ->
      check_placement scope span ~what:"the ref" placement;
      check_gives span ~result_types
        [ Ref (List.map (operand_type cx scope span) contents) ]
  | Read_ref { ref; leaf } ->
      check_gives span ~result_types [ held_operand_leaf cx scope span ref leaf ]
  | Write_ref { ref; leaf; value } ->
      check_operands cx scope span ~what:"the written value"
        [ held_operand_leaf cx scope span ref leaf ]
        [ value ];
      check_gives span ~result_types []
  | New_array { placement; length; initial } -> (
      check_operands cx scope span ~what:"the length" [ index_type ] [ length ];
      let array : Core_type.leaf =
        Array (List.map (operand_type cx scope span) initial)
      in
      match placement with
      | Placed placement ->
          check_placement scope span ~what:"the array" placement;
          check_gives span ~result_types [ array ]
      | Checked region ->
          check_region scope span ~what:"the checked array" region;
          check_array_option cx span ~result_types array)
  | New_zeroed_array { placement; length; element } ->
      check_operands cx scope span ~what:"the length" [ index_type ] [ length ];
      check_placement scope span ~what:"the array of zeros" placement;
      check_gives span ~result_types [ Array element ]
  | Freeze array ->
      let element = operand_elements cx scope span ~writable:true array in
      check_gives span ~result_types [ Vector element ]
  | Read_element { indexed; index; addend } ->
      if addend <> 0 then fail Exact_leaves span "a constant in the index of an element";
      let element = operand_elements cx scope span ~writable:false indexed in
      check_operands cx scope span ~what:"the index" [ index_type ] [ index ];
      check_gives span ~result_types element
  | Write_element { array; index; addend; value } ->
      if addend <> 0 then fail Exact_leaves span "a constant in the index of an element";
      let element = operand_elements cx scope span ~writable:true array in
      check_operands cx scope span ~what:"the index" [ index_type ] [ index ];
      check_operands cx scope span ~what:"the written element" element value;
      check_gives span ~result_types []
  | Length indexed ->
      ignore (operand_elements cx scope span ~writable:false indexed);
      check_gives span ~result_types [ index_type ]
  | Match { subjects = _; rules = [] } ->
      fail Exact_leaves span "the match has no rule to give its leaves"
  | Match { subjects; rules } ->
      let subjects = List.map (operand_type cx scope span) subjects in
      List.iter (check_rule cx scope span ~subjects ~result_types) rules
  | Decide { joins; tree } ->
      List.iter (check_join cx scope span ~result_types) joins;
      check_tree cx scope span ~joins tree
  | Region_block { region; limit; body } ->
      check_limit cx scope span limit;
      define_region cx region;
      check_block cx
        { scope with open_regions = region :: scope.open_regions }
        span ~result_types body

(* The type of the leaf at [leaf] of what the ref [ref] holds, once [ref]
   is a ref holding that leaf. *)
and held_operand_leaf cx scope span ref leaf =
  match held_leaf (operand_type cx scope span ref) leaf with
  | Ok held -> held
  | Error what -> fail Operand_type span what

(* The element leaves of the array (or, unless [writable], vector)
   [indexed]. *)
and operand_elements cx scope span ~writable indexed =
  match element_leaves ~writable (operand_type cx scope span indexed) with
  | Ok element -> element
  | Error what -> fail Operand_type span what

(* An operation, an integer operation, a conversion, a window load or a
   byte reversal, judged by the one
   statement of its types, [scalar_signature]. *)
and check_scalar cx scope span ~result_types computation operands =
  match
    scalar_signature ~nullary:(nullary_enumeration cx span) computation
  with
  | Some (Ok (operand_types, gives)) ->
      check_operands cx scope span ~what:"the operands" operand_types
        operands;
      check_gives span ~result_types gives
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
  | Guard { guard; pass; fail } ->
      let passed = check_guard cx scope span guard in
      check_tree cx passed span ~joins pass;
      check_tree cx scope span ~joins fail
  | Test { test; pass; fail } ->
      check_block cx scope span ~result_types:[ Bool ] test;
      check_tree cx scope span ~joins pass;
      check_tree cx scope span ~joins fail
  | Step { step; gives; next } ->
      check_block cx scope span ~result_types:(given_types span gives) step;
      List.iter (define cx) gives;
      check_tree cx (add_scope scope gives) span ~joins next

(* [check_guard cx scope span guard] is the scope where [guard] gives
   [true]: [scope] with its leaves, which nothing sees where it gives
   [false]. *)
and check_guard cx scope span ({ test; gives } : Core_ir.guard) =
  check_block cx scope span
    ~result_types:(Core_type.Bool :: given_types span gives)
    test;
  List.iter (define cx) gives;
  add_scope scope gives

(* The types of the leaves a guard or a step gives, each a scalar, so no
   reference crosses from the tree into what reads them. *)
and given_types span gives =
  List.map
    (fun var ->
      match Core_name.var_type var with
      | (Integer _ | Float _ | Bool | Char) as leaf -> leaf
      | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer | Function _ ->
          fail Operand_type span
            (Printf.sprintf "%s, given by a guard or a step, is not a scalar"
               (Core_name.var_text var)))
    gives

and check_case cx scope span ~joins ~subject (case : Core_ir.case) =
  match case with
  | Value_case { value; tree } ->
      (match subject with
      | Integer _ | Bool | Char -> ()
      | Float _ ->
          fail Operand_type span "a constant case on a float leaf"
      | Datatype _ ->
          fail Operand_type span "a constant case on a datatype leaf"
      | Ref _ | Array _ | Vector _ | Owner | Writer ->
          fail Operand_type span "a constant case on an object leaf"
      | Function _ ->
          fail Operand_type span "a constant case on a function leaf");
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
    List.fold_left2 (check_pattern cx span ~leaf:None) scope subjects rule.patterns
  in
  let scope =
    Option.fold ~none:scope ~some:(check_guard cx scope span) rule.guard
  in
  check_block cx scope span ~result_types rule.body

(* [leaf]: the variable bound to the leaf the pattern stands on, the last
   of them where several are. *)
and check_pattern cx span ~leaf scope subject (pattern : Core_ir.pattern) =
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
      List.fold_left2 (check_pattern cx span ~leaf:None) scope payload_types payload
  | Pat_bind { var; pattern } ->
      expect_type span ~what:(Core_name.var_text var) ~expected:subject
        (Core_name.var_type var);
      define cx var;
      check_pattern cx span ~leaf:(Some var) (add_scope scope [ var ]) subject pattern
  | Pat_length _ -> (
      match subject with
      | Integer _ -> scope
      | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
      | Function _ ->
          fail Operand_type span "a length pattern on a leaf of other than an integer type")
  | Pat_bits bits ->
      expect_type span ~what:"a bit pattern's subject" ~expected:index_type subject;
      (match (leaf, bits.length) with
      | Some leaf, Var length when Core_name.same_var leaf length -> ()
      | (Some _ | None), (Var _ | Constant _) ->
          fail Operand_type bits.span "a bit pattern on another leaf than its subject's length");
      check_bits cx scope bits

(* A bit pattern reads the three leaves of its view, and names each field
   of its layout as that field's term and format allow: a variable of the
   integer type the field binds, or of [int] for a view's offset and
   length, and for each pin a value of that type.  Every name of a size is
   an integer field before it or a constant whose value the pattern
   holds. *)
and check_bits cx scope (bits : Core_ir.bit_pattern) =
  let span = bits.span in
  check_operands cx scope span ~what:"a bit pattern's subject"
    [ Owner; index_type; index_type ]
    [ bits.owner; bits.offset; bits.length ];
  expect_count span ~what:"a bit pattern's fields"
    ~expected:(List.length bits.layout.fields)
    (List.length bits.fields);
  let check_field sized (written : Bit_pattern.field) (named : Core_ir.bit_field) =
    let integer =
      match written.format with
      | Bit_integer { signed; width; endian = _ } ->
          Some (Core_type.Integer (Bit_layout_check.field_integer ~signed ~width))
      | Bit_run _ -> None
    in
    (match (written.term, integer, named) with
    | (Bit_skip | Bit_literal _ | Bit_bind _), _, No_leaf -> ()
    | Bit_bind _, Some expected, Value var ->
        expect_type span ~what:(Core_name.var_text var) ~expected (Core_name.var_type var)
    | Bit_bind _, None, View { offset; length } ->
        List.iter
          (fun var ->
            expect_type span ~what:(Core_name.var_text var) ~expected:index_type
              (Core_name.var_type var))
          (Option.to_list offset @ Option.to_list length)
    | Bit_pin _, Some expected, Pinned pin ->
        check_operands cx scope span ~what:"a pin" [ expected ] [ pin ]
    | (Bit_skip | Bit_literal _ | Bit_bind _ | Bit_pin _), _, (No_leaf | Value _ | View _ | Pinned _)
      ->
        fail Exact_leaves written.term_span "a bit pattern's field is named as another kind of field");
    let has_value var =
      List.exists (Value_var.equal var) sized
      || List.exists (fun (constant, _) -> Value_var.equal var constant) bits.constants
    in
    (match written.format with
    | Bit_run { size = Some size; _ } ->
        if not (List.for_all has_value (Bit_size.names size)) then
          fail Scope written.format_span "a bit pattern's size names no value"
    | Bit_run { size = None; _ } | Bit_integer _ -> ());
    match (written.term, integer) with
    | Bit_bind { var; ty = _ }, Some _ -> var :: sized
    | (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _), (Some _ | None) -> sized
  in
  ignore (List.fold_left2 check_field [] bits.layout.fields bits.fields);
  let bound = Core_ir.bound_by_bits bits in
  List.iter (define cx) bound;
  add_scope scope bound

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
  ignore (marked_positions span func);
  let _, captured = split_parameters span func in
  List.iter (define cx) func.parameters;
  (* A known capture is one closure, of the type of its code's closures. *)
  List.iter2
    (fun known parameter ->
      Option.iter
        (fun code ->
          expect_type span ~what:(Core_name.var_text parameter)
            ~expected:(closure_type span (callee cx span code))
            (Core_name.var_type parameter);
          cx.known <- Var_map.add parameter code cx.known)
        known)
    (known_codes func) captured;
  Option.iter (define_region cx) func.region;
  let scope =
    add_scope
      { vars = Var_map.empty; open_regions = Option.to_list func.region }
      func.parameters
  in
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
          expect_count span ~what:"the constant object's element"
            ~expected:(List.length element_leaves) (List.length element);
          List.iter2
            (fun expected leaf ->
              expect_type span ~what:"the constant object's element" ~expected
                (constant_type cx span leaf))
            element_leaves element)
        elements
  | Datatype _, Construction { constructor; payload } ->
      (* Its payload is checked as the constant the constructor applied
         to it would be. *)
      expect_type span ~what:"the constant object"
        ~expected:constant.object_type
        (constant_type cx span (Constructed { constructor; payload }))
  | Datatype _, Singleton constructor ->
      (* The constructor alone is its value, so only that its datatype
         declares it is checked; that its payload has no word is layout's
         to say, and emission refuses a shape that gives the payload
         words. *)
      ignore (constructor_payload cx span constructor);
      expect_type span ~what:"the constant object"
        ~expected:constant.object_type (Datatype constructor.datatype)
  | Function _, Closure code ->
      (* Closure code whose closure captures nothing: the header is the
         whole closure. *)
      let declaration = callee cx span code in
      if not (List.is_empty declaration.captured) then
        fail Operand_type span
          (Printf.sprintf "constant object %d is a closure of %s, which captures"
             constant.object_id (Core_name.func_text code));
      expect_type span ~what:"the constant closure"
        ~expected:(closure_type span declaration) constant.object_type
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

let check_program (program : Core_ir.program) =
  let datatypes =
    List.fold_left declare_datatype Datatype_map.empty program.datatypes
  in
  let functions =
    List.fold_left declare_function Func_map.empty program.functions
  in
  let cx =
    {
      datatypes;
      functions;
      role = roles program;
      objects = Int_map.empty;
      defined = Var_set.empty;
      defined_regions = Region_set.empty;
      known = Var_map.empty;
    }
  in
  List.iter (check_payload_types cx) program.datatypes;
  List.iteri (declare_object cx) program.objects;
  (* An entry starts with all its parameters from outside the program: it
     is direct code, and none of its captures is known. *)
  List.iter
    (fun entry ->
      let span = Core_name.func_span entry in
      let declaration = callee cx span entry in
      (match cx.role entry with
      | Direct -> ()
      | Closure ->
          fail One_entry span
            (Printf.sprintf "entry %s is closure code: %s"
               (Core_name.func_text entry) why_closure_code));
      if List.exists Option.is_some (known_codes declaration) then
        fail Known_closure span
          (Printf.sprintf "entry %s has a capture known to hold a closure"
             (Core_name.func_text entry));
      if Option.is_some declaration.region then
        fail Region_passing span
          (Printf.sprintf "entry %s takes a region, which nothing entering it passes"
             (Core_name.func_text entry)))
    program.entries;
  List.iter (check_function cx) program.functions;
  cx

(* How many programs [check] has judged in this process. *)
let checks = Atomic.make 0

let checks_run () = Atomic.get checks

let check program =
  Atomic.incr checks;
  match check_program program with
  | cx ->
      Ok
        {
          program;
          roles = cx.role;
          closure_vars = cx.known;
          numbered_objects = cx.objects;
        }
  | exception Violation failure -> Error failure

let program validated = validated.program

let role validated = validated.roles

let known_closure validated operand =
  closure_code
    ~known:(fun var -> Var_map.find_opt var validated.closure_vars)
    ~closure_object:(closure_object validated.numbered_objects)
    operand

(* A function of a validated program has as many marks as parameters and
   results, so [closure_type] cannot fail on it. *)
let closure_type (_ : t) (func : Core_ir.func) =
  closure_type (Core_name.func_span func.name) func
