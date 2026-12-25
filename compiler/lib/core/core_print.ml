(* Core_print: writes a core program as indented text into one buffer,
   declarations first, then functions, each block's bindings in order.
   Constructor names come from the program's own declarations; a
   constructor the program does not declare (a program Core_check would
   refuse) is written by its datatype and index.  Entry point: [program],
   at the end.  Callers: listings and the tests of the IR's stages. *)

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

(* The printer's state: where text goes, and the program's datatype
   declarations, which name their constructors. *)
type cx = {
  out : Buffer.t;
  declarations : Core_ir.datatype_declaration Datatype_map.t;
}

let line cx depth text =
  Buffer.add_string cx.out (String.make (2 * depth) ' ');
  Buffer.add_string cx.out text;
  Buffer.add_char cx.out '\n'

let commas texts = String.concat ", " texts

let parenthesized texts = "(" ^ commas texts ^ ")"

(* Leaves *)

let constructor_text cx ({ datatype; index } : Core_ir.constructor) =
  let declared =
    match Datatype_map.find_opt datatype cx.declarations with
    | Some (declaration : Core_ir.datatype_declaration)
      when index >= 0 && Core_type.same_datatype declaration.declared datatype
      ->
        List.nth_opt declaration.constructors index
    | Some _ | None -> None
  in
  match declared with
  | Some constructor -> constructor.constructor_name
  | None -> Printf.sprintf "%s#%d" (Core_type.datatype_text datatype) index

(* [applied name arguments]: a constructor alone, or applied to its
   payload. *)
let applied name = function
  | [] -> name
  | arguments -> name ^ " " ^ parenthesized arguments

let rec constant_text cx (constant : Core_ir.constant) =
  match constant with
  | Integer { integer; value } ->
      Printf.sprintf "%s:%s" (Exact.to_string value)
        (Types.integer_name integer)
  | Float pattern ->
      Printf.sprintf "0x%Lx:%s" (Float_pattern.bits pattern)
        (Core_type.text (Float (Float_pattern.format pattern)))
  | Bool b -> Bool.to_string b
  | Char c -> "#\"" ^ Source_text.escaped_character c ^ "\""
  | Constructed { constructor; payload } ->
      applied
        (constructor_text cx constructor)
        (List.map (constant_text cx) payload)
  | Object { object_id; object_type } ->
      Printf.sprintf "object %d:%s" object_id (Core_type.text object_type)

let operand_text cx (operand : Core_ir.operand) =
  match operand with
  | Var var -> Core_name.var_text var
  | Constant constant -> constant_text cx constant

let operands_text cx operands =
  parenthesized (List.map (operand_text cx) operands)

(* A placement written after what it places, as the source writes [at]:
   nothing for the heap. *)
let placed text (placement : Core_ir.placement) =
  match placement with
  | Heap -> text
  | In region -> text ^ " at " ^ Core_name.region_text region

(* A call's passed region written after its arguments: nothing where it
   passes none. *)
let passing text (region : Core_name.region option) =
  match region with
  | None -> text
  | Some region -> text ^ " passing " ^ Core_name.region_text region

let typed_var_text var =
  Printf.sprintf "%s : %s" (Core_name.var_text var)
    (Core_type.text (Core_name.var_type var))

let operation_name (operation : Infix.operation) =
  match operation with
  | Arithmetic Add -> "add"
  | Arithmetic Subtract -> "sub"
  | Arithmetic Multiply -> "mul"
  | Arithmetic Float_divide -> "fdiv"
  | Arithmetic Floor_divide -> "div"
  | Arithmetic Floor_modulo -> "mod"
  | Equality Equal_to -> "eq"
  | Equality Not_equal_to -> "ne"
  | Ordering Less_than -> "lt"
  | Ordering Greater_than -> "gt"
  | Ordering Less_or_equal -> "le"
  | Ordering Greater_or_equal -> "ge"

let jump_text cx join arguments =
  Printf.sprintf "jump %d %s" join (operands_text cx arguments)

let integer_operation_name (operation : Core_ir.integer_operation) =
  match operation with
  | Quotient -> "quot"
  | Remainder -> "rem"
  | And -> "andb"
  | Or -> "orb"
  | Xor -> "xorb"
  | Shift_left -> "shl"
  | Shift_right_logical -> "shr"
  | Shift_right_arithmetic -> "ashr"
  | Low_product -> "mull"

(* SMLMicro spells each fault as spec/isa names it, each word capitalized
   and the underscores dropped. *)
let fault_name (fault : Core_ir.fault) =
  (Isa.fault_info fault).name
  |> String.split_on_char '_'
  |> List.map String.capitalize_ascii
  |> String.concat ""

let view_text (view : Core_ir.view_type) =
  match view with Bytes_view -> "bytes" | Bits_view -> "bits"

let rec bit_size_text (size : Bit_pattern.size) =
  match size with
  | Literal value -> Exact.to_string value
  | Name var -> Value_var.name var
  | Operation { operator; left; right } ->
      let operator =
        match operator with
        | Size_add -> "+"
        | Size_sub -> "-"
        | Size_mul -> "*"
        | Size_div -> "div"
        | Size_mod -> "mod"
      in
      Printf.sprintf "(%s %s %s)" (bit_size_text left) operator (bit_size_text right)

let integer_field_text ~signed ~width =
  Printf.sprintf "%s%d" (if signed then "i" else "u") width

(* A field as the core program names it, by the variables it binds or the
   operand it must equal, then its format as the source writes it.  A
   size names a binder of the source, so a binder that the rule does not
   read is printed by its name in the source. *)
let bit_field_text cx (field : Bit_pattern.field) (named : Core_ir.bit_field) =
  let absent = Option.fold ~none:"_" ~some:Core_name.var_text in
  let term =
    match (named, field.term) with
    | Value var, _ -> Core_name.var_text var
    | View { offset; length }, _ -> Printf.sprintf "[%s, %s]" (absent offset) (absent length)
    | Pinned pin, _ -> "^" ^ operand_text cx pin
    | No_leaf, Bit_literal { negative; magnitude } ->
        (if negative then "~" else "") ^ Printf.sprintf "%Lu" magnitude
    | No_leaf, Bit_bind { var; ty = _ } -> "_" ^ Value_var.name var
    | No_leaf, (Bit_skip | Bit_pin _) -> "_"
  in
  let format =
    match field.format with
    | Bit_integer { signed; width; endian } ->
        Printf.sprintf "%s%s"
          (integer_field_text ~signed ~width)
          (match endian with Big_endian -> "" | Little_endian -> "le")
    | Bit_run { run; size; max } ->
        let run = match run with Bytes_run -> "bytes" | Bits_run -> "bits" | Pad_run -> "pad" in
        let max = Option.fold ~none:"" ~some:(Printf.sprintf " max %d") max in
        run ^ Option.fold ~none:"" ~some:(fun size -> "(" ^ bit_size_text size ^ max ^ ")") size
  in
  term ^ ":" ^ format

let rec pattern_text cx (pattern : Core_ir.pattern) =
  match pattern with
  | Pat_wildcard -> "_"
  | Pat_constant constant -> constant_text cx constant
  | Pat_constructor { constructor; payload } ->
      applied
        (constructor_text cx constructor)
        (List.map (pattern_text cx) payload)
  | Pat_bind { var; pattern = Pat_wildcard } -> Core_name.var_text var
  | Pat_bind { var; pattern } ->
      Core_name.var_text var ^ " as " ^ pattern_text cx pattern
  | Pat_length { bound; subject } ->
      let bound =
        match bound with
        | Exactly length -> Printf.sprintf "= %d" length
        | At_least length -> Printf.sprintf ">= %d" length
      in
      Printf.sprintf "(%s length %s)" (view_text subject) bound
  | Pat_bits bits ->
      let text = operand_text cx in
      Printf.sprintf "(%s %s, %s, %s matches <<%s>>)" (view_text bits.subject) (text bits.owner)
        (text bits.offset) (text bits.length)
        (commas (List.map2 (bit_field_text cx) bits.layout.fields bits.fields))

(* A region's limit: the count a stated limit gives, or the operand that
   holds a computed one. *)
let limit_text cx (limit : Core_ir.limit) =
  match limit with
  | Stated count -> Exact.to_string count
  | Computed count -> "computed " ^ operand_text cx count

(* A region block's opening line: its region and its limit. *)
let region_opening cx region limit =
  Printf.sprintf "region %s limit %s" (Core_name.region_text region)
    (limit_text cx limit)

let with_origin origin = if Option.is_some origin then " with its origin" else ""

let addend_text addend = if addend = 0 then "" else Printf.sprintf " %+d" addend

(* [leaf_text cx computation] is a computation as text: the operation and
   its type, then its operands; a match, a decision or a region block by
   its first line alone. *)
let leaf_text cx (computation : Core_ir.computation) =
  match computation with
  | Operation { operation; at; left; right } ->
      Printf.sprintf "%s@%s %s %s" (operation_name operation)
        (Core_type.text at) (operand_text cx left) (operand_text cx right)
  | Integer_operation { operation; at; left; right } ->
      Printf.sprintf "%s@%s %s %s"
        (integer_operation_name operation)
        (Types.integer_name at) (operand_text cx left) (operand_text cx right)
  | Convert { from; into; misfit; operand } ->
      let name =
        match misfit with
        | Fault_overflow | Nearest_float -> "convert"
        | Keep_low_bits -> "truncate"
        | Always_fits -> "fit"
        | Keep_high_word -> "high"
        | Same_bits -> "bits"
        | Rounded rounding -> Float_rounding.name rounding
      in
      Printf.sprintf "%s@%s>%s %s" name (Core_type.text from)
        (Core_type.text into) (operand_text cx operand)
  | Fault fault -> "fault " ^ fault_name fault
  | Call { callee; region; arguments; contract = _ } ->
      passing
        (Printf.sprintf "call %s %s" (Core_name.func_text callee)
           (operands_text cx arguments))
        region
  | Call_with_environment { callee; region; environment; arguments } ->
      passing
        (Printf.sprintf "call %s with %s %s" (Core_name.func_text callee)
           (operand_text cx environment)
           (operands_text cx arguments))
        region
  | Fn { code; placement; captures } ->
      placed
        (Printf.sprintf "fn %s %s" (Core_name.func_text code)
           (operands_text cx captures))
        placement
  | Call_value { callee; applied; region; arguments } ->
      let through =
        match applied with Known_name -> "known" | Function_value -> "value"
      in
      passing
        (Printf.sprintf "call %s %s %s" through (operand_text cx callee)
           (operands_text cx arguments))
        region
  | Scoped_call { operation; need; device; arguments; callback } ->
      Printf.sprintf "%s of need %d on device %s"
        (applied
           ("scoped " ^ Device_kind.spelled operation)
           (List.map (operand_text cx) (arguments @ [ callback ])))
        need (operand_text cx device)
  | Construct { constructor; placement; payload } ->
      placed
        (applied
           (constructor_text cx constructor)
           (List.map (operand_text cx) payload))
        placement
  | New_ref { placement; contents } ->
      placed (applied "ref" (List.map (operand_text cx) contents)) placement
  | Read_ref { ref; leaf } -> Printf.sprintf "read %s.%d" (operand_text cx ref) leaf
  | Write_ref { ref; leaf; value } ->
      Printf.sprintf "write %s.%d %s" (operand_text cx ref) leaf (operand_text cx value)
  | New_array { placement = Placed placement; length; initial } ->
      placed (applied "array" (List.map (operand_text cx) (length :: initial))) placement
  | New_array { placement = Checked region; length; initial } ->
      applied "array" (List.map (operand_text cx) (length :: initial))
      ^ " checked at " ^ Core_name.region_text region
  | New_zeroed_array { placement; length; element = _ } ->
      placed (applied "zeroed array" [ operand_text cx length ]) placement
  | Freeze array -> applied "freeze" [ operand_text cx array ]
  | Read_element { indexed; index; addend } ->
      Printf.sprintf "element %s[%s%s]" (operand_text cx indexed) (operand_text cx index)
        (addend_text addend)
  | Write_element { array; index; addend; value } ->
      applied
        (Printf.sprintf "write %s[%s%s]" (operand_text cx array) (operand_text cx index)
           (addend_text addend))
        (List.map (operand_text cx) value)
  | Length indexed -> Printf.sprintf "length %s" (operand_text cx indexed)
  | Load_window { owner; offset; counted; width; displacement } ->
      Printf.sprintf "window %s %s%s at %d width %d" (operand_text cx owner)
        (operand_text cx offset)
        (match counted with In_bits -> "" | In_bytes -> " bytes")
        displacement width
  | Reverse_bytes { at; count; operand } ->
      Printf.sprintf "reverse@%s %d %s" (Types.integer_name at) count
        (operand_text cx operand)
  | Check_field { at; field; operand } ->
      Printf.sprintf "check@%s %s %s" (Types.integer_name at)
        (integer_field_text ~signed:field.signed ~width:field.bits)
        (operand_text cx operand)
  | Build { place; length; fields } ->
      let field : Core_ir.build_field -> string = function
        | Integer_bits { value; width } -> Printf.sprintf "%s:%d" (operand_text cx value) width
        | Copied { owner; offset; length } ->
            Printf.sprintf "view %s" (operands_text cx [ owner; offset; length ])
        | Zeros count -> "zeros " ^ operand_text cx count
      in
      let built name =
        applied (Printf.sprintf "%s of %s" name (operand_text cx length)) (List.map field fields)
      in
      (match place with
      | Made { placement; string = Bytes_view } -> placed (built "build bytes") placement
      | Made { placement; string = Bits_view } -> placed (built "build bits") placement
      | Appended_to writer -> built (Printf.sprintf "append to %s" (operand_text cx writer)))
  | Build_step (Reserve { placement; length }) ->
      placed (applied "reserve" [ operand_text cx length ]) placement
  | Build_step (Copy { owner; offset; length }) ->
      applied "copy" (List.map (operand_text cx) [ owner; offset; length ])
  | Build_step (Put { value; width }) ->
      applied "put" [ Printf.sprintf "%s:%d" (operand_text cx value) width ]
  | Build_step (Seal { placement }) -> placed "seal" placement
  | Message_step (Send { destination; message; value }) ->
      let destination =
        match destination with
        | To_process { slot; generation } ->
            "process " ^ operands_text cx [ slot; generation ]
        | To_service service -> "service " ^ operand_text cx service
      in
      applied
        (Printf.sprintf "send to %s by descriptor %d" destination message.descriptor)
        (List.map (operand_text cx) value)
  | Message_step (Receive { placement; message; origin }) ->
      placed
        (Printf.sprintf "receive%s by descriptor %d" (with_origin origin) message.descriptor)
        placement
  | Message_step (Receive_by { deadline; closes; message; origin; given }) ->
      applied
        (Printf.sprintf "receive%s %sby descriptor %d%s until" (with_origin origin)
           (match given with Whole_option -> "" | Beside_message -> "beside its arrival ")
           message.descriptor
           (match closes with
           | None -> ""
           | Some token -> " closing the target " ^ operand_text cx token))
        [ operand_text cx deadline ]
  | Message_step (Instant_after duration) ->
      applied "instant after" [ operand_text cx duration ]
  | Message_step (Sleep instant) -> applied "sleep past" [ operand_text cx instant ]
  | Message_step (Timer { duration; repeats; message; value }) ->
      applied
        (Printf.sprintf "timer %s %s by descriptor %d"
           (if repeats then "every" else "after")
           (operand_text cx duration) message.descriptor)
        (List.map (operand_text cx) value)
  | Message_step (Device_call { device; need; operation; arguments; takes = _; answers = _ }) ->
      applied
        (Printf.sprintf "operation %d of need %d on device %s" operation need
           (operand_text cx device))
        (List.map (operand_text cx) arguments)
  | Message_step (Watch { device; message; value }) ->
      applied
        (Printf.sprintf "watch device %s by descriptor %d" (operand_text cx device)
           message.descriptor)
        (List.map (operand_text cx) value)
  | Message_step (Cancel token) -> applied "cancel" [ operand_text cx token ]
  | Message_step Expect -> "open a reply target"
  | Message_step (Reply { target; serial; message; value }) ->
      applied
        (Printf.sprintf "reply to target %s of serial %s by descriptor %d"
           (operand_text cx target) (operand_text cx serial) message.descriptor)
        (List.map (operand_text cx) value)
  | Message_step Own_address -> "own address"
  | Message_step (Service_address service) -> "address of service " ^ operand_text cx service
  | Match _ -> "match"
  | Decide _ -> "decide"
  | Region_block { region; limit; body = _ } -> region_opening cx region limit

(* Blocks.  A binding's computation is on its line; a match's rules
   follow it, one level deeper, each rule's block one level deeper still. *)

let rec block cx depth (body : Core_ir.block) =
  List.iter (binding cx depth) body.bindings;
  line cx depth ("in " ^ operands_text cx body.result)

and binding cx depth (binding : Core_ir.binding) =
  let defined =
    match binding.defined with
    | [] -> "()"
    | defined -> commas (List.map typed_var_text defined)
  in
  let start = Printf.sprintf "let %s = " defined in
  match binding.computation with
  | Match { subjects; rules } ->
      line cx depth (start ^ "match " ^ operands_text cx subjects);
      List.iter (rule cx (depth + 1)) rules
  | Decide { joins; tree = decision } ->
      line cx depth (start ^ "decide");
      tree cx (depth + 1) decision;
      List.iteri (join cx (depth + 1)) joins
  | Region_block { region; limit; body } ->
      line cx depth (start ^ region_opening cx region limit);
      block cx (depth + 1) body
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
  | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _ ->
      line cx depth (start ^ leaf_text cx binding.computation)

and rule cx depth (rule : Core_ir.rule) =
  line cx depth
    ("| "
    ^ commas (List.map (pattern_text cx) rule.patterns)
    ^ if Option.is_some rule.guard then " if" else " =>");
  Option.iter
    (fun ({ test; gives } : Core_ir.guard) ->
      block cx (depth + 2) test;
      line cx (depth + 1) ("=>" ^ giving gives))
    rule.guard;
  block cx (depth + 1) rule.body

(* Decisions.  A switch's cases follow it one level deeper, the default
   last as [_]; a case whose tree is a jump is one line, any other tree
   starts on the next line, one level deeper.  The join points follow
   the tree, numbered as jumps name them. *)

and tree cx depth (decision : Core_ir.tree) =
  match decision with
  | Jump { join; arguments } -> line cx depth (jump_text cx join arguments)
  | Switch { subject; cases; default } ->
      line cx depth ("switch " ^ operand_text cx subject);
      List.iter (case cx (depth + 1)) cases;
      Option.iter (arm cx (depth + 1) "_") default
  | Guard { guard = { test; gives }; pass; fail } ->
      line cx depth "guard";
      block cx (depth + 1) test;
      arm cx depth ("true" ^ giving gives) pass;
      arm cx depth "false" fail
  | Test { test; pass; fail } ->
      line cx depth "test";
      block cx (depth + 1) test;
      arm cx depth "true" pass;
      arm cx depth "false" fail
  | Step { step; gives; next } ->
      line cx depth ("step" ^ giving gives);
      block cx (depth + 1) step;
      tree cx depth next

(* The leaves a guard or a step gives, if any, after the word "giving". *)
and giving gives =
  if List.is_empty gives then ""
  else " giving " ^ parenthesized (List.map typed_var_text gives)

and case cx depth (case : Core_ir.case) =
  match case with
  | Value_case { value; tree } -> arm cx depth (constant_text cx value) tree
  | Constructor_case { constructor; fields; tree } ->
      let field = function None -> "_" | Some var -> Core_name.var_text var in
      arm cx depth
        (applied (constructor_text cx constructor) (List.map field fields))
        tree

and arm cx depth label (decision : Core_ir.tree) =
  match decision with
  | Jump { join; arguments } ->
      line cx depth
        (Printf.sprintf "| %s => %s" label (jump_text cx join arguments))
  | Switch _ | Guard _ | Test _ | Step _ ->
      line cx depth ("| " ^ label ^ " =>");
      tree cx (depth + 1) decision

and join cx depth index (join : Core_ir.join) =
  line cx depth
    (Printf.sprintf "join %d %s =" index
       (parenthesized (List.map typed_var_text join.join_parameters)));
  block cx (depth + 1) join.join_body

(* Declarations *)

let constructor_declaration cx (declaration : Core_ir.constructor_declaration)
    =
  match declaration.payload_types with
  | [] -> line cx 1 ("| " ^ declaration.constructor_name)
  | payload ->
      line cx 1
        (Printf.sprintf "| %s of %s" declaration.constructor_name
           (commas (List.map Core_type.text payload)))

let datatype_declaration cx (declaration : Core_ir.datatype_declaration) =
  line cx 0
    (Printf.sprintf "datatype %s ="
       (Core_type.datatype_text declaration.declared));
  List.iter (constructor_declaration cx) declaration.constructors

let func cx (func : Core_ir.func) =
  let region =
    match func.region with
    | None -> ""
    | Some region -> " region " ^ Core_name.region_text region
  in
  line cx 0
    (Printf.sprintf "fun %s%s %s : %s ="
       (Core_name.func_text func.name)
       region
       (parenthesized (List.map typed_var_text func.parameters))
       (parenthesized (List.map Core_type.text func.results)));
  block cx 1 func.body

let declarations_of (datatypes : Core_ir.datatype_declaration list) =
  List.fold_left
    (fun declarations (declaration : Core_ir.datatype_declaration) ->
      Datatype_map.add declaration.declared declaration declarations)
    Datatype_map.empty datatypes

(* The texts a later IR's printer (Ssa_print) shares. *)

type names = cx

let names datatypes =
  { out = Buffer.create 0; declarations = declarations_of datatypes }

let operand = operand_text
let limit = limit_text
let constant = constant_text
let constructor = constructor_text
let typed_var = typed_var_text
let computation = leaf_text

let program (program : Core_ir.program) =
  let declarations =
    List.fold_left
      (fun declarations (declaration : Core_ir.datatype_declaration) ->
        Datatype_map.add declaration.declared declaration declarations)
      Datatype_map.empty program.datatypes
  in
  let cx = { out = Buffer.create 1024; declarations } in
  List.iter (datatype_declaration cx) program.datatypes;
  List.iter (func cx) program.functions;
  Buffer.contents cx.out
