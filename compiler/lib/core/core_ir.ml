(* Core_ir: the types of the core IR, as the interface states them, and
   every function that makes or rebuilds a placement or an operation that
   holds a region operand.  The interface makes those private, so these
   are the only ways to make or rebuild one. *)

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
  | Byte_string of string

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
  | Low_product

type fault = Isa.fault

type misfit =
  | Fault_overflow
  | Keep_low_bits
  | Always_fits
  | Keep_high_word
  | Same_bits
  | Nearest_float
  | Rounded of Float_rounding.rounding

type applied =
  | Known_name
  | Function_value

type call = {
  callee : Core_name.func;
  region : Core_name.region option;
  arguments : operand list;
  contract : Core_type.marks option;
}

type call_with_environment = {
  callee : Core_name.func;
  region : Core_name.region option;
  environment : operand;
  arguments : operand list;
}

type fn = { code : Core_name.func; placement : placement; captures : operand list }

type scoped_call = {
  operation : Device_kind.call;
  need : int;
  device : operand;
  arguments : operand list;
  callback : operand;
}

type call_value = {
  callee : operand;
  applied : applied;
  region : Core_name.region option;
  arguments : operand list;
}

type construct = { constructor : constructor; placement : placement; payload : operand list }

type new_ref = { placement : placement; contents : operand list }

type new_array = { placement : array_placement; length : operand; initial : operand list }

type new_zeroed_array = { placement : placement; length : operand; element : Core_type.leaf list }

type view_type = Bytes_view | Bits_view

type build_field =
  | Integer_bits of { value : operand; width : int }
  | Copied of { owner : operand; offset : operand; length : operand }
  | Zeros of operand

type build_place =
  | Made of { placement : placement; string : view_type }
  | Appended_to of operand

type build = {
  place : build_place;
  length : operand;
  fields : build_field list;
}

(* [body] labels both a rule's block and a region block's. *)
[@@@warning "-duplicate-definitions"]

type build_step =
  | Reserve of { placement : placement; length : operand }
  | Copy of { owner : operand; offset : operand; length : operand }
  | Put of { value : operand; width : int }
  | Seal of { placement : placement }

type message = { descriptor : int; leaves : Core_type.leaf list; words : int }
type destination = To_process of { slot : operand; generation : operand } | To_service of operand

type given = Whole_option | Beside_message

type message_step =
  | Send of { destination : destination; message : message; value : operand list }
  | Receive of { placement : placement; message : message; origin : Core_type.leaf option }
  | Receive_by of {
      deadline : operand;
      closes : operand option;
      message : message;
      origin : Core_type.leaf option;
      given : given;
    }
  | Instant_after of operand
  | Sleep of operand
  | Timer of { duration : operand; repeats : bool; message : message; value : operand list }
  | Device_call of {
      device : operand;
      need : int;
      operation : int;
      arguments : operand list;
      takes : Core_type.leaf list;
      answers : Core_type.leaf list;
    }
  | Watch of { device : operand; message : message; value : operand list }
  | Cancel of operand
  | Expect
  | Reply of { target : operand; serial : operand; message : message; value : operand list }
  | Own_address
  | Service_address of operand

type counted = In_bits | In_bytes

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
  | Call of call
  | Call_with_environment of call_with_environment
  | Fn of fn
  | Call_value of call_value
  | Scoped_call of scoped_call
  | Construct of construct
  | New_ref of new_ref
  | Read_ref of { ref : operand; leaf : int }
  | Write_ref of { ref : operand; leaf : int; value : operand }
  | New_array of new_array
  | New_zeroed_array of new_zeroed_array
  | Freeze of operand
  | Read_element of { indexed : operand; index : operand; addend : int }
  | Write_element of { array : operand; index : operand; addend : int; value : operand list }
  | Length of operand
  | Load_window of {
      owner : operand;
      offset : operand;
      counted : counted;
      width : int;
      displacement : int;
    }
  | Reverse_bytes of { at : Types.integer; count : int; operand : operand }
  | Check_field of { at : Types.integer; field : Types.integer_form; operand : operand }
  | Build of build
  | Build_step of build_step
  | Message_step of message_step
  | Match of { subjects : operand list; rules : rule list }
  | Decide of { joins : join list; tree : tree }
  | Region_block of region_block
and region_block = { region : Core_name.region; limit : limit; body : block }
and binding = {
  defined : Core_name.var list;
  computation : computation;
  span : Span.t;
}
and block = { bindings : binding list; result : operand list }
and rule = { patterns : pattern list; guard : guard option; body : block }
and guard = { test : block; gives : Core_name.var list }
and pattern =
  | Pat_wildcard
  | Pat_constant of constant
  | Pat_constructor of { constructor : constructor; payload : pattern list }
  | Pat_bind of { var : Core_name.var; pattern : pattern }
  | Pat_length of { bound : length_bound; subject : view_type }
  | Pat_bits of bit_pattern
and length_bound = Exactly of int | At_least of int
and bit_pattern = {
  subject : view_type;
  owner : operand;
  offset : operand;
  length : operand;
  layout : Bit_pattern.t;
  fields : bit_field list;
  constants : (Value_var.t * Exact.t) list;
  span : Span.t;
}
and bit_field =
  | No_leaf
  | Value of Core_name.var
  | View of { offset : Core_name.var option; length : Core_name.var option }
  | Pinned of operand
and join = { join_parameters : Core_name.var list; join_body : block }
and tree =
  | Jump of { join : int; arguments : operand list }
  | Switch of { subject : operand; cases : case list; default : tree option }
  | Guard of { guard : guard; pass : tree; fail : tree }
  | Test of { test : block; pass : tree; fail : tree }
  | Step of { step : block; gives : Core_name.var list; next : tree }
and case =
  | Value_case of { value : constant; tree : tree }
  | Constructor_case of {
      constructor : constructor;
      fields : Core_name.var option list;
      tree : tree;
    }

[@@@warning "+duplicate-definitions"]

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

type exemption = Exempt | Exempt_outside_refs | Not_exempt

type datatype_declaration = {
  declared : Core_type.datatype;
  exemption : exemption;
  constructors : constructor_declaration list;
}

type program = {
  datatypes : datatype_declaration list;
  functions : func list;
  entries : Core_name.func list;
  objects : constant_object list;
}

(* The makers take the authority as proof that lowering calls them. *)
let window_integer width : Types.integer =
  if width <= Isa.slot_bits then U32 else U64

let heap (_ : Core_name.authority) = Heap

let in_region (_ : Core_name.authority) region = In region

let placed placement = Placed placement

let checked (_ : Core_name.authority) region = Checked region

let call (_ : Core_name.authority) ~callee ~region ~arguments ~contract =
  Call { callee; region; arguments; contract }

let call_with_environment (_ : Core_name.authority) ~callee ~region ~environment ~arguments =
  Call_with_environment { callee; region; environment; arguments }

let fn (_ : Core_name.authority) ~code ~placement ~captures = Fn { code; placement; captures }

let call_value (_ : Core_name.authority) ~callee ~applied ~region ~arguments =
  Call_value { callee; applied; region; arguments }

let scoped_call (_ : Core_name.authority) ~operation ~need ~device ~arguments ~callback =
  Scoped_call { operation; need; device; arguments; callback }

let construct (_ : Core_name.authority) ~constructor ~placement ~payload =
  Construct { constructor; placement; payload }

let new_ref (_ : Core_name.authority) ~placement ~contents = New_ref { placement; contents }

let new_array (_ : Core_name.authority) ~placement ~length ~initial =
  New_array { placement; length; initial }

let new_zeroed_array (_ : Core_name.authority) ~placement ~length ~element =
  New_zeroed_array { placement; length; element }

let build (_ : Core_name.authority) ~place ~length ~fields = Build { place; length; fields }

let reserve (_ : Core_name.authority) ~placement ~length =
  Build_step (Reserve { placement; length })

let copy_view (_ : Core_name.authority) ~owner ~offset ~length =
  Build_step (Copy { owner; offset; length })

let put (_ : Core_name.authority) ~value ~width = Build_step (Put { value; width })

let seal (_ : Core_name.authority) ~placement = Build_step (Seal { placement })

let send (_ : Core_name.authority) ~destination ~message ~value =
  Message_step (Send { destination; message; value })

let receive (_ : Core_name.authority) ~placement ~message ~origin =
  Message_step (Receive { placement; message; origin })

let receive_by (_ : Core_name.authority) ~deadline ~closes ~message ~origin ~given =
  Message_step (Receive_by { deadline; closes; message; origin; given })

let instant_after (_ : Core_name.authority) ~duration = Message_step (Instant_after duration)
let sleep (_ : Core_name.authority) ~instant = Message_step (Sleep instant)

let timer (_ : Core_name.authority) ~duration ~repeats ~message ~value =
  Message_step (Timer { duration; repeats; message; value })

let watch (_ : Core_name.authority) ~device ~message ~value =
  Message_step (Watch { device; message; value })

let cancel (_ : Core_name.authority) ~token = Message_step (Cancel token)
let expect (_ : Core_name.authority) = Message_step Expect

let reply (_ : Core_name.authority) ~target ~serial ~message ~value =
  Message_step (Reply { target; serial; message; value })

let device_arguments (operation : Device_kind.operation) =
  List.map
    (fun (scalar : Device_kind.scalar) : Core_type.leaf ->
      match scalar with Bool -> Bool | Integer integer -> Integer integer)
    operation.arguments

let device_call (_ : Core_name.authority) ~device ~need ~operation ~arguments ~takes ~answers =
  Message_step (Device_call { device; need; operation; arguments; takes; answers })

let own_address (_ : Core_name.authority) = Message_step Own_address
let service_address (_ : Core_name.authority) ~service = Message_step (Service_address service)
let address_leaves : Core_type.leaf list = [ Integer U32; Integer U32 ]
let reply_address_leaves : Core_type.leaf list = [ Integer U32; Integer U64 ]

let origin_words : Core_type.leaf list =
  List.init Isa.origin_words (fun _ : Core_type.leaf -> Integer U32)

let origin_payloads : Core_type.leaf list list =
  let payload : Isa.origin_kind -> Core_type.leaf list = function
    | Origin_kind_peer -> [ Integer U16 ]
    | Origin_kind_timer -> [ Integer I32; Integer U32 ]
    | Origin_kind_reply | Origin_kind_device -> [ Integer U32 ]
  in
  List.map payload Types.origin_kinds

let message_step_operands = function
  | Send { destination = To_process { slot; generation }; message = _; value } ->
      slot :: generation :: value
  | Send { destination = To_service service; message = _; value } -> service :: value
  | Receive _ | Own_address | Expect -> []
  | Service_address service -> [ service ]
  | Receive_by { deadline; closes; message = _; origin = _; given = _ } ->
      deadline :: Option.to_list closes
  | Instant_after duration -> [ duration ]
  | Sleep instant -> [ instant ]
  | Timer { duration; repeats = _; message = _; value } -> duration :: value
  | Device_call { device; arguments; _ } -> device :: arguments
  | Watch { device; message = _; value } -> device :: value
  | Cancel token -> [ token ]
  | Reply { target; serial; message = _; value } -> target :: serial :: value

let view_leaves : Core_type.leaf list = [ Owner; Integer I32; Integer I32 ]

let append_leaves : Core_type.leaf list = [ Integer U32 ]

let build_leaves = function
  | Made _ -> view_leaves
  | Appended_to _ -> append_leaves

let build_step_operands = function
  | Reserve { length; placement = _ } -> [ length ]
  | Copy { owner; offset; length } -> [ owner; offset; length ]
  | Put { value; width = _ } -> [ value ]
  | Seal { placement = _ } -> []

let build_operands { place; length; fields } =
  let writer = match place with Appended_to writer -> [ writer ] | Made _ -> [] in
  let field = function
    | Integer_bits { value; width = _ } -> [ value ]
    | Copied { owner; offset; length } -> [ owner; offset; length ]
    | Zeros count -> [ count ]
  in
  writer @ (length :: List.concat_map field fields)

let string_bits_max = 8 * Image.element_payload_bytes

(* The payload is a count word and the bits in whole words. *)
let constant_integer = function
  | Constant (Integer { value; integer = _ }) -> Exact.to_small_int value
  | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) | Var _ -> None

let build_object_bytes (build : build) =
  let bytes bits =
    let word_bits = 8 * Image.word_bytes in
    let words = 1 + ((bits + word_bits - 1) / word_bits) in
    (Image.object_header_words + words) * Image.word_bytes
  in
  match constant_integer build.length with
  | Some bits when bits >= 0 && bits <= string_bits_max -> Some (bytes bits)
  | Some _ | None -> None

let region_block (_ : Core_name.authority) ~region ~limit ~body =
  Region_block { region; limit; body }

let func (_ : Core_name.authority) ~name ~region ~parameters ~captured ~results ~marks
    ~annotations ~body =
  { name; region; parameters; captured; results; marks; annotations; body }

let updated ?captured ?bindings (f : func) =
  let captured = Option.value captured ~default:f.captured in
  let bindings = Option.value bindings ~default:f.body.bindings in
  { f with captured; body = { bindings; result = f.body.result } }

let with_body (_ : Core_name.authority) (f : func) body = { f with body }

let call_passing_none ~callee ~arguments ~contract =
  Call { callee; region = None; arguments; contract }

let direct_call (c : call_value) ~callee ~arguments ~contract =
  Call { callee; region = c.region; arguments; contract }

let direct_call_with_environment (c : call_value) ~callee ~environment ~arguments =
  Call_with_environment { callee; region = c.region; environment; arguments }

let bound_by_bits (pattern : bit_pattern) =
  List.concat_map
    (function
      | No_leaf | Pinned _ -> []
      | Value var -> [ var ]
      | View { offset; length } -> Option.to_list offset @ Option.to_list length)
    pattern.fields

let bit_operands { subject = _; owner; offset; length; layout = _; fields; constants = _; span = _ }
    =
  owner :: offset :: length
  :: List.filter_map
       (function Pinned pin -> Some pin | No_leaf | Value _ | View _ -> None)
       fields

(* Each step is let-bound so [operand] and [binder] run in one order: the
   subject's leaves, then the fields. *)
let map_bits ~operand ~binder
    { subject; owner; offset; length; layout; fields; constants; span } =
  let field = function
    | No_leaf -> No_leaf
    | Value var -> Value (binder var)
    | View { offset; length } ->
        let offset = Option.map binder offset in
        let length = Option.map binder length in
        View { offset; length }
    | Pinned pin -> Pinned (operand pin)
  in
  let owner = operand owner in
  let offset = operand offset in
  let length = operand length in
  let fields = List.map field fields in
  { subject; owner; offset; length; layout; fields; constants; span }

(* Rebuilding a computation.  Every record is destructured with each field
   named and every variant matched with each constructor named, so a new
   place holding a block or an operand does not compile until it is
   listed here. *)

let map_case_tree f case =
  match case with
  | Value_case { value; tree } -> Value_case { value; tree = f tree }
  | Constructor_case { constructor; fields; tree } ->
      Constructor_case { constructor; fields; tree = f tree }

(* Each step is let-bound so [f] runs on the guards in tree order. *)
let rec map_tree_guards f tree =
  match tree with
  | Jump { join = _; arguments = _ } -> tree
  | Switch { subject; cases; default } ->
      let cases = List.map (map_case_tree (map_tree_guards f)) cases in
      let default = Option.map (map_tree_guards f) default in
      Switch { subject; cases; default }
  | Guard { guard = { test; gives }; pass; fail } ->
      let test = f test in
      let pass = map_tree_guards f pass in
      let fail = map_tree_guards f fail in
      Guard { guard = { test; gives }; pass; fail }
  | Test { test; pass; fail } ->
      let test = f test in
      let pass = map_tree_guards f pass in
      let fail = map_tree_guards f fail in
      Test { test; pass; fail }
  | Step { step; gives; next } ->
      let step = f step in
      let next = map_tree_guards f next in
      Step { step; gives; next }

let rec map_tree_operands f tree =
  match tree with
  | Jump { join; arguments } -> Jump { join; arguments = List.map f arguments }
  | Switch { subject; cases; default } ->
      let subject = f subject in
      let cases = List.map (map_case_tree (map_tree_operands f)) cases in
      let default = Option.map (map_tree_operands f) default in
      Switch { subject; cases; default }
  | Guard { guard; pass; fail } ->
      let pass = map_tree_operands f pass in
      let fail = map_tree_operands f fail in
      Guard { guard; pass; fail }
  | Test { test; pass; fail } ->
      let pass = map_tree_operands f pass in
      let fail = map_tree_operands f fail in
      Test { test; pass; fail }
  | Step { step; gives; next } -> Step { step; gives; next = map_tree_operands f next }

(* [rebuild_sub_blocks ~guard f computation]: [computation] with each
   block one level down replaced, its result included: the guard of a
   match's rule by [guard] of it, any other by [f] of it.  Kept to this
   file: a pass outside it rewrites bindings only (map_sub_blocks,
   map_bodies), and lowering, which writes results, holds the authority
   (rewrite_sub_blocks). *)
let rebuild_sub_blocks ~guard:in_guard f computation =
  match computation with
  | Match { subjects; rules } ->
      let rule { patterns; guard; body } =
        let body = f body in
        let guard = Option.map (fun { test; gives } -> { test = in_guard test; gives }) guard in
        { patterns; guard; body }
      in
      Match { subjects; rules = List.map rule rules }
  | Decide { joins; tree } ->
      let tree = map_tree_guards f tree in
      let join { join_parameters; join_body } = { join_parameters; join_body = f join_body } in
      Decide { joins = List.map join joins; tree }
  | Region_block { region; limit; body } -> Region_block { region; limit; body = f body }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
  | Fn _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ ->
      computation

let with_bindings f { bindings; result } = { bindings = f bindings; result }

let map_sub_blocks f computation =
  rebuild_sub_blocks ~guard:(with_bindings f) (with_bindings f) computation

let map_bodies f computation = rebuild_sub_blocks ~guard:Fun.id (with_bindings f) computation

let rewrite_sub_blocks (_ : Core_name.authority) f computation =
  rebuild_sub_blocks ~guard:f f computation

let map_limit f limit = match limit with Stated _ -> limit | Computed count -> Computed (f count)

let rec map_pattern_operands f pattern =
  match pattern with
  | Pat_wildcard | Pat_constant _ | Pat_length _ -> pattern
  | Pat_constructor { constructor; payload } ->
      Pat_constructor { constructor; payload = List.map (map_pattern_operands f) payload }
  | Pat_bind { var; pattern } -> Pat_bind { var; pattern = map_pattern_operands f pattern }
  | Pat_bits bits -> Pat_bits (map_bits ~operand:f ~binder:Fun.id bits)

let map_operands f computation =
  let fs = List.map f in
  match computation with
  | Operation { operation; at; left; right } ->
      Operation { operation; at; left = f left; right = f right }
  | Integer_operation { operation; at; left; right } ->
      Integer_operation { operation; at; left = f left; right = f right }
  | Convert { from; into; misfit; operand } -> Convert { from; into; misfit; operand = f operand }
  | Fault _ -> computation
  | Call { callee; region; arguments; contract } ->
      Call { callee; region; arguments = fs arguments; contract }
  | Call_with_environment { callee; region; environment; arguments } ->
      Call_with_environment
        { callee; region; environment = f environment; arguments = fs arguments }
  | Fn { code; placement; captures } -> Fn { code; placement; captures = fs captures }
  | Call_value { callee; applied; region; arguments } ->
      Call_value { callee = f callee; applied; region; arguments = fs arguments }
  | Scoped_call { operation; need; device; arguments; callback } ->
      Scoped_call
        { operation; need; device = f device; arguments = fs arguments; callback = f callback }
  | Construct { constructor; placement; payload } ->
      Construct { constructor; placement; payload = fs payload }
  | New_ref { placement; contents } -> New_ref { placement; contents = fs contents }
  | Read_ref { ref; leaf } -> Read_ref { ref = f ref; leaf }
  | Write_ref { ref; leaf; value } -> Write_ref { ref = f ref; leaf; value = f value }
  | New_array { placement; length; initial } ->
      New_array { placement; length = f length; initial = fs initial }
  | New_zeroed_array { placement; length; element } ->
      New_zeroed_array { placement; length = f length; element }
  | Freeze operand -> Freeze (f operand)
  | Read_element { indexed; index; addend } ->
      Read_element { indexed = f indexed; index = f index; addend }
  | Write_element { array; index; addend; value } ->
      Write_element { array = f array; index = f index; addend; value = fs value }
  | Length operand -> Length (f operand)
  | Load_window { owner; offset; counted; width; displacement } ->
      Load_window { owner = f owner; offset = f offset; counted; width; displacement }
  | Reverse_bytes { at; count; operand } ->
      Reverse_bytes { at; count; operand = f operand }
  | Check_field { at; field; operand } -> Check_field { at; field; operand = f operand }
  | Build { place; length; fields } ->
      let field = function
        | Integer_bits { value; width } -> Integer_bits { value = f value; width }
        | Copied { owner; offset; length } ->
            Copied { owner = f owner; offset = f offset; length = f length }
        | Zeros count -> Zeros (f count)
      in
      let place =
        match place with Appended_to writer -> Appended_to (f writer) | Made _ -> place
      in
      Build { place; length = f length; fields = List.map field fields }
  | Build_step step ->
      Build_step
        (match step with
        | Reserve { placement; length } -> Reserve { placement; length = f length }
        | Copy { owner; offset; length } ->
            Copy { owner = f owner; offset = f offset; length = f length }
        | Put { value; width } -> Put { value = f value; width }
        | Seal _ as step -> step)
  | Message_step step ->
      Message_step
        (match step with
        | Send { destination; message; value } ->
            let destination =
              match destination with
              | To_process { slot; generation } ->
                  To_process { slot = f slot; generation = f generation }
              | To_service service -> To_service (f service)
            in
            Send { destination; message; value = fs value }
        | (Receive _ | Own_address | Expect) as step -> step
        | Service_address service -> Service_address (f service)
        | Receive_by { deadline; closes; message; origin; given } ->
            Receive_by
              { deadline = f deadline; closes = Option.map f closes; message; origin; given }
        | Instant_after duration -> Instant_after (f duration)
        | Sleep instant -> Sleep (f instant)
        | Timer { duration; repeats; message; value } ->
            Timer { duration = f duration; repeats; message; value = fs value }
        | Reply { target; serial; message; value } ->
            Reply { target = f target; serial = f serial; message; value = fs value }
        | Device_call { device; need; operation; arguments; takes; answers } ->
            Device_call
              { device = f device; need; operation; arguments = fs arguments; takes; answers }
        | Watch { device; message; value } -> Watch { device = f device; message; value = fs value }
        | Cancel token -> Cancel (f token))
  | Match { subjects; rules } ->
      let subjects = fs subjects in
      let rule { patterns; guard; body } =
        { patterns = List.map (map_pattern_operands f) patterns; guard; body }
      in
      Match { subjects; rules = List.map rule rules }
  | Decide { joins; tree } -> Decide { joins; tree = map_tree_operands f tree }
  | Region_block { region; limit; body } -> Region_block { region; limit = map_limit f limit; body }

(* [renamed_in ~from ~into block]: [block] with every operation, at any
   depth, that places an object in [from] or passes it naming [into]
   instead.  A nested region block keeps its own region.  Each payload is
   rebuilt with every field named, so a region operand a payload gains
   does not compile until it is renamed here. *)
let rec renamed_in ~from ~into block =
  let region r = if Core_name.same_region r from then into else r in
  let passed = Option.map region in
  let placement = function Heap -> Heap | In r -> In (region r) in
  let renamed computation =
    match computation with
    | Call { callee; region; arguments; contract } ->
        Call { callee; region = passed region; arguments; contract }
    | Call_with_environment { callee; region; environment; arguments } ->
        Call_with_environment { callee; region = passed region; environment; arguments }
    | Call_value { callee; applied; region; arguments } ->
        Call_value { callee; applied; region = passed region; arguments }
    | Fn { code; placement = p; captures } -> Fn { code; placement = placement p; captures }
    | Construct { constructor; placement = p; payload } ->
        Construct { constructor; placement = placement p; payload }
    | New_ref { placement = p; contents } -> New_ref { placement = placement p; contents }
    | New_zeroed_array { placement = p; length; element } ->
        New_zeroed_array { placement = placement p; length; element }
    | New_array { placement = p; length; initial } ->
        let placement =
          match p with Placed p -> Placed (placement p) | Checked r -> Checked (region r)
        in
        New_array { placement; length; initial }
    | Build ({ place = Made { placement = p; string }; _ } as build) ->
        Build { build with place = Made { placement = placement p; string } }
    | Build_step (Reserve { placement = p; length }) ->
        Build_step (Reserve { placement = placement p; length })
    | Build_step (Seal { placement = p }) -> Build_step (Seal { placement = placement p })
    | Message_step (Receive { placement = p; message; origin }) ->
        Message_step (Receive { placement = placement p; message; origin })
    | ( Build { place = Appended_to _; _ }
      | Build_step (Copy _ | Put _)
      | Message_step
          ( Send _ | Receive_by _ | Instant_after _ | Sleep _ | Timer _ | Device_call _ | Watch _ | Cancel _ | Expect
          | Reply _ | Own_address | Service_address _ )
      | Scoped_call _ ) as computation ->
        computation
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Read_ref _ | Write_ref _
    | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Match _ | Decide _
    | Region_block _ ->
        let renamed = renamed_in ~from ~into in
        rebuild_sub_blocks ~guard:renamed renamed computation
  in
  let binding { defined; computation; span } = { defined; computation = renamed computation; span } in
  { bindings = List.map binding block.bindings; result = block.result }

(* The copy's own variables: each variable the copied block defines,
   mapped to its copy as the copy defines it. *)
module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

(* A new variable of [var]'s name, type and span. *)
let fresh_var names var =
  Core_name.var names (Core_name.var_name var) (Core_name.var_type var) (Core_name.var_span var)

(* Each step is let-bound so fresh names are drawn in one order: a
   binding's computation before the variables it defines; a rule's
   patterns, then its guard, then its body; a region block's region before
   its body; a decision's tree before its joins, a switch's default before
   its cases, a guard's fail before its test, its gives and its pass, a
   step's block before its gives and its subtree, a join's parameters before its body and a case's fields before its
   tree.  A read of a variable the copy defines names its copy; [free]
   is asked only for one the block reads from outside it. *)
let copy_block names block ~free ~step =
  let copies = ref Var_map.empty in
  let operand (o : operand) =
    step ();
    match o with
    | Constant _ -> o
    | Var var -> (
        match Var_map.find_opt var !copies with Some copy -> Var copy | None -> free var)
  in
  let binder var =
    let copy = fresh_var names var in
    copies := Var_map.add var copy !copies;
    copy
  in
  let rec copy_block { bindings; result } =
    let bindings = List.map copy_binding bindings in
    { bindings; result = List.map operand result }
  and copy_binding { defined; computation; span } =
    step ();
    let computation = copy_computation computation in
    { defined = List.map binder defined; computation; span }
  and copy_computation computation =
    match computation with
    | Match { subjects; rules } ->
        let subjects = List.map operand subjects in
        Match { subjects; rules = List.map copy_rule rules }
    | Decide { joins; tree } ->
        let tree = copy_tree tree in
        Decide { joins = List.map copy_join joins; tree }
    | Region_block { region; limit; body } ->
        let fresh = Core_name.region_copy names region in
        let limit = map_limit operand limit in
        let body = copy_block body in
        Region_block { region = fresh; limit; body = renamed_in ~from:region ~into:fresh body }
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
    | Fn _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ ->
        map_operands operand computation
  and copy_rule { patterns; guard; body } =
    let patterns = List.map copy_pattern patterns in
    let guard = Option.map copy_guard guard in
    { patterns; guard; body = copy_block body }
  and copy_guard { test; gives } =
    let test = copy_block test in
    { test; gives = List.map binder gives }
  and copy_pattern pattern =
    step ();
    match pattern with
    | Pat_wildcard | Pat_constant _ | Pat_length _ -> pattern
    | Pat_constructor { constructor; payload } ->
        Pat_constructor { constructor; payload = List.map copy_pattern payload }
    | Pat_bind { var; pattern } ->
        let var = binder var in
        Pat_bind { var; pattern = copy_pattern pattern }
    | Pat_bits bits -> Pat_bits (map_bits ~operand ~binder bits)
  and copy_join { join_parameters; join_body } =
    let join_parameters = List.map binder join_parameters in
    { join_parameters; join_body = copy_block join_body }
  and copy_tree tree =
    match tree with
    | Jump { join; arguments } -> Jump { join; arguments = List.map operand arguments }
    | Switch { subject; cases; default } ->
        let subject = operand subject in
        let default = Option.map copy_tree default in
        Switch { subject; cases = List.map copy_case cases; default }
    | Guard { guard; pass; fail } ->
        let fail = copy_tree fail in
        let guard = copy_guard guard in
        Guard { guard; pass = copy_tree pass; fail }
    | Test { test; pass; fail } ->
        let fail = copy_tree fail in
        let test = copy_block test in
        Test { test; pass = copy_tree pass; fail }
    | Step { step; gives; next } ->
        let step = copy_block step in
        let gives = List.map binder gives in
        Step { step; gives; next = copy_tree next }
  and copy_case case =
    match case with
    | Value_case { value; tree } -> Value_case { value; tree = copy_tree tree }
    | Constructor_case { constructor; fields; tree } ->
        let fields = List.map (Option.map binder) fields in
        Constructor_case { constructor; fields; tree = copy_tree tree }
  in
  copy_block block

(* A function is closed: what its body reads from outside it is one of
   its parameters, captures included, read in the clone as the parameter's
   copy.  The parameters are drawn before the body's variables. *)
let clone names (code : func) ~name =
  if Option.is_some code.region then
    invalid_arg "Core_ir.clone: a function that takes a region";
  let copies = List.map (fun var -> (var, fresh_var names var)) code.parameters in
  let free var =
    let own (parameter, _) = Core_name.same_var parameter var in
    match List.find_opt own copies with
    | Some (_, copy) -> Var copy
    | None ->
        invalid_arg "Core_ir.clone: a body that reads a variable the function does not bind"
  in
  let body = copy_block names code.body ~free ~step:ignore in
  {
    name;
    region = None;
    parameters = List.map snd copies;
    captured = code.captured;
    results = code.results;
    marks = code.marks;
    annotations = code.annotations;
    body;
  }

(* The parameters of [code] that are its own, each with its mark, and its
   captures, each with the parameters that stand for it. *)
let own_and_captures (code : func) =
  let rec split marks parameters =
    match (marks, parameters) with
    | mark :: marks, parameter :: parameters ->
        let own, captured = split marks parameters in
        ((parameter, mark) :: own, captured)
    | _, captured -> ([], captured)
  in
  let own, captured = split code.marks.parameter_marks code.parameters in
  let (_ : Core_name.var list), captures =
    List.fold_left_map
      (fun parameters (capture : capture) ->
        let within index _ = index < capture.leaves in
        ( List.filteri (fun index parameter -> not (within index parameter)) parameters,
          (capture, List.filteri within parameters) ))
      captured code.captured
  in
  (own, captures)

let arm_as_function names (code : func) block ~name ~span =
  if Option.is_some code.region then
    invalid_arg "Core_ir.arm_as_function: a function that takes a region";
  let copies = ref [] in
  let copied var = List.find_opt (fun (outside, _) -> Core_name.same_var outside var) !copies in
  let copy_of var =
    match copied var with
    | Some (_, copy) -> copy
    | None ->
        let copy = fresh_var names var in
        copies := (var, copy) :: !copies;
        copy
  in
  let body = copy_block names block ~free:(fun var -> Var (copy_of var)) ~step:ignore in
  let is_read var = Option.is_some (copied var) in
  let own, captures = own_and_captures code in
  let own = List.filter (fun (var, _) -> is_read var) own in
  let captures = List.filter (fun (_, leaves) -> List.exists is_read leaves) captures in
  let captured = List.concat_map snd captures in
  let of_code = List.map fst own @ captured in
  let others =
    List.filter
      (fun var -> not (List.exists (Core_name.same_var var) of_code))
      (List.rev_map fst !copies)
  in
  let outside = List.map fst own @ others @ captured in
  let func =
    {
      name;
      region = None;
      parameters = List.map copy_of outside;
      captured = List.map fst captures;
      results = code.results;
      marks =
        {
          code.marks with
          parameter_marks = List.map snd own @ List.map (fun _ -> Core_type.Plain) others;
        };
      annotations = [];
      body;
    }
  in
  let returned = List.map (fun leaf -> Core_name.var names "result" leaf span) code.results in
  let computation =
    Call
      {
        callee = name;
        region = None;
        arguments = List.map (fun var -> Var var) outside;
        contract = None;
      }
  in
  ( func,
    {
      bindings = [ { defined = returned; computation; span } ];
      result = List.map (fun var -> Var var) returned;
    } )

let body_in_place (callee : func) call =
  let called, passed =
    match call with
    | Call { callee; region; _ } | Call_with_environment { callee; region; _ } -> (callee, region)
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Call_value _ | Scoped_call _ | Construct _
    | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
    | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ->
        invalid_arg "Core_ir.body_in_place: not a direct call"
  in
  if not (Core_name.same_func called callee.name) then
    invalid_arg "Core_ir.body_in_place: a call of another function";
  match (callee.region, passed) with
  | Some parameter, Some passed -> renamed_in ~from:parameter ~into:passed callee.body
  | None, None -> callee.body
  | Some _, None | None, Some _ ->
      invalid_arg
        "Core_ir.body_in_place: a call that passes no region where its callee takes one, or \
         one where it takes none"
