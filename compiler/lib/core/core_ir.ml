(* Core_ir: the types of the core IR, as the interface states them, and
   the functions that make a placement or rename a region.  The interface
   makes placements private, so these are the only ways to make one. *)

type constructor = { datatype : Core_type.datatype; index : int }

type constant =
  | Integer of { integer : Types.integer; value : Exact.t }
  | Float of Float_pattern.t
  | Bool of bool
  | Char of Source_text.character
  | Constructed of { constructor : constructor; payload : constant list }
  | Object of { object_id : int; object_type : Core_type.leaf }

type contents =
  | Elements of constant list list
  | Construction of { constructor : constructor; payload : constant list }
  | Singleton of constructor
  | Closure of Core_name.func

type constant_object = {
  object_id : int;
  object_type : Core_type.leaf;
  contents : contents;
  span : Span.t;
}

type operand = Var of Core_name.var | Constant of constant

type placement = Heap | In of Core_name.region

type array_placement = Placed of placement | Checked of Core_name.region

type limit =
  | Stated of Exact.t
  | Computed of operand

type integer_operation =
  | Quotient
  | Remainder
  | And
  | Or
  | Xor
  | Shift_left
  | Shift_right_logical
  | Shift_right_arithmetic

type fault = Isa.fault

type misfit =
  | Fault_overflow
  | Keep_low_bits
  | Same_bits
  | Nearest_float
  | Rounded of Float_rounding.rounding

type applied =
  | Known_name
  | Function_value

type computation =
  | Operation of {
      operation : Infix.operation;
      at : Core_type.leaf;
      left : operand;
      right : operand;
    }
  | Integer_operation of {
      operation : integer_operation;
      at : Types.integer;
      left : operand;
      right : operand;
    }
  | Convert of {
      from : Core_type.leaf;
      into : Core_type.leaf;
      misfit : misfit;
      operand : operand;
    }
  | Fault of fault
  | Call of {
      callee : Core_name.func;
      region : Core_name.region option;
      arguments : operand list;
      contract : Core_type.marks option;
    }
  | Call_with_environment of {
      callee : Core_name.func;
      region : Core_name.region option;
      environment : operand;
      arguments : operand list;
    }
  | Fn of { code : Core_name.func; placement : placement; captures : operand list }
  | Call_value of {
      callee : operand;
      applied : applied;
      region : Core_name.region option;
      arguments : operand list;
    }
  | Construct of {
      constructor : constructor;
      placement : placement;
      payload : operand list;
    }
  | New_ref of { placement : placement; contents : operand list }
  | Read_ref of { ref : operand; leaf : int }
  | Write_ref of { ref : operand; leaf : int; value : operand }
  | New_array of {
      placement : array_placement;
      length : operand;
      initial : operand list;
    }
  | New_zeroed_array of {
      placement : placement;
      length : operand;
      element : Core_type.leaf list;
    }
  | Freeze of operand
  | Read_element of { indexed : operand; index : operand }
  | Write_element of { array : operand; index : operand; value : operand list }
  | Length of operand
  | Match of { subjects : operand list; rules : rule list }
  | Decide of { joins : join list; tree : tree }
  | Region_block of { region : Core_name.region; limit : limit; body : block }
and binding = {
  defined : Core_name.var list;
  computation : computation;
  span : Span.t;
}
and block = { bindings : binding list; result : operand list }
and rule = { patterns : pattern list; guard : block option; body : block }
and pattern =
  | Pat_wildcard
  | Pat_constant of constant
  | Pat_constructor of { constructor : constructor; payload : pattern list }
  | Pat_bind of { var : Core_name.var; pattern : pattern }
and join = { join_parameters : Core_name.var list; join_body : block }
and tree =
  | Jump of { join : int; arguments : operand list }
  | Switch of { subject : operand; cases : case list; default : tree option }
  | Guard of { guard : block; pass : tree; fail : tree }
and case =
  | Value_case of { value : constant; tree : tree }
  | Constructor_case of {
      constructor : constructor;
      fields : Core_name.var option list;
      tree : tree;
    }

type capture = {
  variable : string;
  leaves : int;
  known : Core_name.func option;
}

type effect_annotation = { annotation : Annotation.t; span : Span.t }

type func = {
  name : Core_name.func;
  region : Core_name.region option;
  parameters : Core_name.var list;
  captured : capture list;
  results : Core_type.leaf list;
  marks : Core_type.marks;
  annotations : effect_annotation list;
  body : block;
}

type constructor_declaration = {
  constructor_name : string;
  payload_types : Core_type.leaf list;
}

type datatype_declaration = {
  declared : Core_type.datatype;
  exempt : bool;
  constructors : constructor_declaration list;
}

type program = {
  datatypes : datatype_declaration list;
  functions : func list;
  entries : Core_name.func list;
  objects : constant_object list;
}

(* The makers take the authority as proof that lowering calls them. *)
let heap (_ : Core_name.authority) = Heap

let in_region (_ : Core_name.authority) region = In region

let placed placement = Placed placement

let checked (_ : Core_name.authority) region = Checked region

(* Pairs of a region and the region that stands for it, the latest first;
   a region no pair names stands for itself. *)
type region_renaming = (Core_name.region * Core_name.region) list

let no_renaming = []

let renamed_region renaming region =
  match List.find_opt (fun (from, _) -> Core_name.same_region from region) renaming with
  | Some (_, into) -> into
  | None -> region

let renamed_placement renaming = function
  | Heap -> Heap
  | In region -> In (renamed_region renaming region)

let renamed renaming computation =
  let passed = Option.map (renamed_region renaming) in
  match computation with
  | Call c -> Call { c with region = passed c.region }
  | Call_with_environment c -> Call_with_environment { c with region = passed c.region }
  | Call_value c -> Call_value { c with region = passed c.region }
  | Fn c -> Fn { c with placement = renamed_placement renaming c.placement }
  | Construct c -> Construct { c with placement = renamed_placement renaming c.placement }
  | New_ref c -> New_ref { c with placement = renamed_placement renaming c.placement }
  | New_zeroed_array c ->
      New_zeroed_array { c with placement = renamed_placement renaming c.placement }
  | New_array c ->
      let placement =
        match c.placement with
        | Placed placement -> Placed (renamed_placement renaming placement)
        | Checked region -> Checked (renamed_region renaming region)
      in
      New_array { c with placement }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Read_ref _ | Write_ref _
  | Freeze _ | Read_element _ | Write_element _ | Length _ | Match _ | Decide _
  | Region_block _ ->
      computation

let copy_region_block names renaming computation ~copy =
  match computation with
  | Region_block { region; limit; body } ->
      let fresh = Core_name.region_copy names region in
      let limit, body = copy ((region, fresh) :: renaming) limit body in
      Region_block { region = fresh; limit; body }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
  | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _ | Match _
  | Decide _ ->
      invalid_arg "Core_ir.copy_region_block: not a region block"

let substitute_parameter renaming (callee : func) call =
  let passed =
    let called, region =
      match call with
      | Call { callee; region; _ } | Call_with_environment { callee; region; _ } -> (callee, region)
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Call_value _
      | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
      | Freeze _ | Read_element _ | Write_element _ | Length _ | Match _ | Decide _
      | Region_block _ ->
          invalid_arg "Core_ir.substitute_parameter: not a direct call"
    in
    if not (Core_name.same_func called callee.name) then
      invalid_arg "Core_ir.substitute_parameter: a call of another function";
    region
  in
  match (callee.region, passed) with
  | Some parameter, Some passed -> (parameter, renamed_region renaming passed) :: renaming
  | None, None -> renaming
  | Some _, None | None, Some _ ->
      invalid_arg
        "Core_ir.substitute_parameter: a call that passes no region where its callee takes \
         one, or one where it takes none"
