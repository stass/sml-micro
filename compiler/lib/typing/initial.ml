(* Initial: the initial environment, what the compiler itself declares.
   No operation changes a generic variable, so these schemes are constants
   every inference shares.  Entry points: [environment],
   [constructor_scheme].  Callers: Infer. *)

let int = Types.constructed (Builtin (Integer I32)) []

let bool = Types.constructed (Builtin Bool) []

let char = Types.constructed (Builtin Char) []

let string = Types.constructed (Builtin String) []

let unit = Types.tuple []

let bytes = Types.constructed (Builtin Bytes) []

let bits = Types.constructed (Builtin Bits) []

let list element = Types.constructed (Builtin List) [ element ]

let option content = Types.constructed (Builtin Option) [ content ]

let result ok err = Types.constructed (Builtin Result) [ ok; err ]

let device_of kind = Types.constructed (Builtin Device) [ kind ]

let device_type kind = device_of (Types.constructed (Builtin (Kind kind)) [])

let pair first second = Types.tuple [ first; second ]

let pid message = Types.constructed (Builtin Pid) [ message ]

let mailbox message = Types.constructed (Builtin Mailbox) [ message ]

let reply_to message = Types.constructed (Builtin Reply_to) [ message ]

let service message = Types.constructed (Builtin Service) [ message ]

let ref_type contents = Types.constructed (Builtin Ref) [ contents ]

let array_type element = Types.constructed (Builtin Array) [ element ]

let vector_type element = Types.constructed (Builtin Vector) [ element ]

let arrow domain range = Types.arrow ~domain ~range

(* The marks a primitive's type states, as the locality rules read a
   native function and a use of the primitive as a value: [local] on an
   array, vector or ref the operation reads or writes an element of in
   place, and on a result that borrows from a marked argument or lives in
   the region passed; every other position unmarked.  A primitive that
   allocates in a region or has a Basis body is read through its marks
   only where it is used as a value. *)
let local = Types.written_marks Types.Local

let plain = Types.unmarked

let marked domain range = Types.marked_arrow ~domain ~range

(* A function type whose tuple parameter has one mark per component. *)
let marked_tuple components range =
  let types, marks = List.split components in
  marked (Types.tuple types, Types.component_marks marks) range

let one_variable build = function
  | [ a ] -> build a
  | _ -> Internal_error.unlocated "initial scheme of the wrong arity"

(* What an operation of a device is typed as where it is still the driver's
   answer: a call's words, or for a scope the status, the word that a case
   carries and what the callback returned.  The operation runs its callback and
   keeps nothing of it, so the closure is [local], as what is lent is to the
   callback. *)
let device_operation ({ kind; called; _ } : Device_kind.call) =
  let scalar : Device_kind.scalar -> Types.t = function
    | Bool -> bool
    | Integer integer -> Types.constructed (Builtin (Integer integer)) []
  in
  let operands = device_type kind :: List.map scalar called.arguments in
  let one_or_tuple = function [ one ] -> one | parts -> Types.tuple parts in
  let word : Types.t = Types.constructed (Builtin (Integer U32)) [] in
  let scoped ~lent ~returned =
    marked_tuple
      (List.map (fun operand -> (operand, plain)) operands
      @ [ (marked (lent, local) (returned, plain), local) ])
      (Types.tuple [ word; word; returned ], plain)
  in
  match called.form with
  | Call ->
      Types.monomorphic
        (arrow (one_or_tuple operands)
           (one_or_tuple
              (List.map
                 (fun integer -> Types.constructed (Builtin (Integer integer)) [])
                 (Device_kind.answers called))))
  | Take ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> scoped ~lent:bytes ~returned:a))
  | Take_prefix -> Types.monomorphic (scoped ~lent:bytes ~returned:int)
  | Fill ->
      Types.generic_scheme ~arity:1
        (one_variable (fun e -> scoped ~lent:Types.writer ~returned:(result unit e)))

let two_variables build = function
  | [ a; b ] -> build a b
  | _ -> Internal_error.unlocated "initial scheme of the wrong arity"

(* A constructor's scheme: a nullary one is its type, one with an
   argument a function from the argument to its type. *)
let constructor_scheme (con : Constructor.t) =
  let scheme ~arity ~argument ~result =
    Types.generic_scheme ~arity (fun parameters ->
        let result = result parameters in
        if con.has_argument then arrow (argument parameters) result
        else result)
  in
  match con.owner with
  | Builtin Bool -> Types.monomorphic bool
  | Builtin List ->
      scheme ~arity:1
        ~argument:(one_variable (fun a -> pair a (list a)))
        ~result:(one_variable list)
  | Builtin Option ->
      scheme ~arity:1 ~argument:(one_variable Fun.id)
        ~result:(one_variable option)
  | Builtin Result ->
      let carried ok err =
        if Constructor.equal con Constructor.ok then ok else err
      in
      scheme ~arity:2 ~argument:(two_variables carried)
        ~result:(two_variables result)
  | Builtin Ref ->
      scheme ~arity:1 ~argument:(one_variable Fun.id)
        ~result:(one_variable ref_type)
  | Builtin
      ( Integer _ | Float _ | Char | String | Array | Vector | Bytes | Bits
      | Pid | Mailbox | Service | Reply_to | Device | Kind _ )
  | Declared _ ->
      Internal_error.unlocated "no initial constructor of this type"

let made_constructors datatype =
  let ty = Types.constructed (Datatype datatype) [] in
  let constructors = Constructor.of_datatype datatype in
  if Types.is_origin ty then
    List.map2
      (fun con kind ->
        (con, Types.monomorphic (arrow (Types.origin_argument kind) Types.origin)))
      constructors Types.origin_kinds
  else if
    Types.is_parse_failure ty || Types.is_send_error ty || Types.is_reply_error ty
    || Types.is_build_error ty
  then
    List.map (fun con -> (con, Types.monomorphic ty)) constructors
  else []

(* The constructors of [builtin] that a name binds: not [::], which the
   operator always means. *)
let named_constructors builtin =
  List.filter_map
    (fun con ->
      if Constructor.equal con Constructor.cons then None
      else Some (con, constructor_scheme con))
    (Constructor.of_builtin builtin)

(* A type name of the initial environment: its type constructor applied
   to its parameters, with its constructors. *)
let builtin_type name builtin =
  let tycon = Types.Builtin builtin in
  let definition =
    Types.generic_scheme ~arity:(Types.arity tycon) (Types.constructed tycon)
  in
  let constructors = Env.constructor_scope (named_constructors builtin) in
  Env.Type_name { name; meaning = { definition; constructors } }

(* SMLMicro's integer and float types: [int] is [i32], [word] is [u32],
   [byte] is [u8], and [real] is [f64]. *)
let integer_names : (string * Types.integer) list =
  [ ("int", I32);
    ("i8", I8);
    ("i16", I16);
    ("i32", I32);
    ("i64", I64);
    ("u8", U8);
    ("u16", U16);
    ("u32", U32);
    ("u64", U64);
    ("word", U32);
    ("byte", U8) ]

let float_names : (string * Types.float_format) list =
  [ ("real", F64); ("f64", F64); ("f32", F32) ]

(* The datatypes the compiler declares, by name. *)
let datatype_names : (string * Types.builtin) list =
  [ ("bool", Bool);
    ("list", List);
    ("option", Option);
    ("result", Result);
    ("ref", Ref) ]

let integer integer = Types.constructed (Builtin (Integer integer)) []

let float format = Types.constructed (Builtin (Float format)) []

(* A named primitive's type.  Every one is monomorphic but [boundsFault] and
   [unreachableFault], whose result is any type, as SML's [raise] is, and
   those over refs, arrays and vectors, at any contents or element type, as
   SML's are. *)
let primitive_scheme : Primitive.named -> Types.scheme = function
  | Quotient at | Remainder at | Bitwise { at; _ } ->
      Types.monomorphic (arrow (pair (integer at) (integer at)) (integer at))
  | Complement at -> Types.monomorphic (arrow (integer at) (integer at))
  | Shift { at; _ } ->
      Types.monomorphic (arrow (pair (integer at) (integer U32)) (integer at))
  | Convert { from; into; misfit = Fault_overflow | Keep_low_bits } ->
      Types.monomorphic (arrow (integer from) (integer into))
  | Convert { from; into; misfit = None_option } ->
      Types.monomorphic (arrow (integer from) (option (integer into)))
  | Char_to_u8 -> Types.monomorphic (arrow char (integer U8))
  | U8_to_char -> Types.monomorphic (arrow (integer U8) char)
  | Bounds_fault | Overflow_fault | Unreachable_fault | Object_too_large_fault ->
      Types.generic_scheme ~arity:1 (one_variable (arrow unit))
  | Deref ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> marked (ref_type a, local) (a, plain)))
  | Assign ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (pair (ref_type a) a) unit))
  | Array_make ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (pair int a) (array_type a)))
  | Array_new_in ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked (Types.tuple [ Types.region; int; a ], plain)
               (array_type a, local)))
  | Array_try_new_in ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked (Types.tuple [ Types.region; int; a ], plain)
               (option (array_type a), local)))
  | Array_from_list ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (list a) (array_type a)))
  | Array_tabulate ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (pair int (arrow int a)) (array_type a)))
  | Array_sub ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple [ (array_type a, local); (int, plain) ] (a, plain)))
  | Array_update ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple
               [ (array_type a, local); (int, plain); (a, plain) ]
               (unit, plain)))
  | Array_length ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> marked (array_type a, local) (int, plain)))
  | Array_zeroed ->
      Types.generic_scheme ~arity:1 (one_variable (fun a -> arrow int (array_type a)))
  | Array_zeroed_in ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked (pair Types.region int, plain) (array_type a, local)))
  | Freeze ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked (array_type a, local) (vector_type a, local)))
  | Vector_from_list ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (list a) (vector_type a)))
  | Vector_from_list_in ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked (pair Types.region (list a), plain) (vector_type a, local)))
  | Vector_tabulate ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (pair int (arrow int a)) (vector_type a)))
  | Vector_tabulate_in ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked (Types.tuple [ Types.region; int; arrow int a ], plain)
               (vector_type a, local)))
  | Vector_concat ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (list (vector_type a)) (vector_type a)))
  | Vector_sub ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple [ (vector_type a, local); (int, plain) ] (a, plain)))
  | Vector_length ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> marked (vector_type a, local) (int, plain)))
  | String_to_bytes -> Types.monomorphic (marked (string, local) (bytes, local))
  | String_of_bytes -> Types.monomorphic (marked (bytes, local) (string, local))
  | Strings_to_bytes -> Types.monomorphic (marked (list string, local) (list bytes, local))
  | String_same_place ->
      Types.monomorphic (marked_tuple [ (string, local); (string, local) ] (bool, plain))
  | Bytes_length -> Types.monomorphic (marked (bytes, local) (int, plain))
  | Bytes_read into ->
      Types.monomorphic
        (marked_tuple [ (bytes, local); (int, plain) ] (integer into, plain))
  | Bytes_slice ->
      Types.monomorphic
        (marked_tuple [ (bytes, local); (int, plain); (int, plain) ] (bytes, local))
  | Bytes_to_bits -> Types.monomorphic (marked (bytes, local) (bits, local))
  | Bits_length -> Types.monomorphic (marked (bits, local) (int, plain))
  | Bits_sub ->
      Types.monomorphic (marked_tuple [ (bits, local); (int, plain) ] (bool, plain))
  | Bits_read into ->
      Types.monomorphic
        (marked_tuple [ (bits, local); (int, plain) ] (integer into, plain))
  | Bits_slice ->
      Types.monomorphic
        (marked_tuple [ (bits, local); (int, plain); (int, plain) ] (bits, local))
  | String_append ->
      Types.monomorphic
        (marked_tuple [ (string, local); (string, local) ] (string, plain))
  | Bytes_limit -> Types.monomorphic (arrow unit int)
  | Bytes_concat -> Types.monomorphic (marked (list bytes, local) (bytes, plain))
  | Bytes_concat_in ->
      Types.monomorphic
        (marked_tuple [ (Types.region, plain); (list bytes, local) ] (bytes, local))
  | Bytes_concat_with ->
      Types.monomorphic (marked_tuple [ (bytes, local); (list bytes, local) ] (bytes, plain))
  | Bytes_from_chars -> Types.monomorphic (arrow (list char) bytes)
  | Bytes_put_char -> Types.monomorphic (arrow char unit)
  | Bytes_from_words ->
      let word = integer U64 in
      Types.monomorphic (arrow (Types.tuple [ int; word; word; word ]) bytes)
  | Bytes_put_last _ -> Types.monomorphic (arrow (integer U64) unit)
  | Bytes_from_list -> Types.monomorphic (arrow (list (integer U8)) bytes)
  | Bytes_copy_heap -> Types.monomorphic (marked (bytes, local) (bytes, plain))
  | Bytes_copy_in ->
      Types.monomorphic
        (marked_tuple [ (Types.region, plain); (bytes, local) ] (bytes, local))
  | Bytes_put_u8 -> Types.monomorphic (arrow (integer U8) unit)
  | Bytes_reserve -> Types.monomorphic (arrow int unit)
  | Bytes_reserve_in -> Types.monomorphic (arrow (pair Types.region int) unit)
  | Bytes_copy -> Types.monomorphic (marked (bytes, local) (unit, plain))
  | Bytes_seal -> Types.monomorphic (arrow unit bytes)
  | Bytes_seal_in -> Types.monomorphic (marked (Types.region, plain) (bytes, local))
  | Process_send ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple
               [ (pid a, plain); (a, local) ]
               (result unit Types.send_error, plain)))
  | Process_receive { form; origin } ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             let given =
               if origin then Types.record [ ("message", a); ("origin", Types.origin) ] else a
             in
             match form with
             | Waiting -> arrow (mailbox a) given
             | Into_region -> marked (pair Types.region (mailbox a), plain) (given, local)
             | Until_instant -> arrow (pair (mailbox a) (integer U64)) (option given)
             | Closing_target ->
                 arrow
                   (Types.tuple [ mailbox a; Types.reply_token; integer U64 ])
                   (option given)))
  | Process_self ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (mailbox a) (pid a)))
  | Time_due -> Types.monomorphic (arrow (integer U64) (integer U64))
  | Process_sleep -> Types.monomorphic (arrow (integer U64) unit)
  | Process_send_after | Process_send_every ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple
               [ (mailbox a, plain); (integer U64, plain); (a, local) ]
               (Types.token, plain)))
  | Process_cancel -> Types.monomorphic (arrow Types.token unit)
  | Process_watch ->
      Types.generic_scheme ~arity:2
        (two_variables (fun k a ->
             marked_tuple
               [ (device_of k, plain); (mailbox a, plain); (a, local) ]
               (Types.token, plain)))
  | Device_operation call -> device_operation call
  | Reply_expect ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             arrow (mailbox a)
               (Types.record [ ("replyTo", reply_to a); ("token", Types.reply_token) ])))
  | Reply_send ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple
               [ (reply_to a, plain); (a, local) ]
               (result unit Types.reply_error, plain)))
  | Reply_cancel -> Types.monomorphic (arrow Types.reply_token unit)
  | Service_send ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple
               [ (service a, plain); (a, local) ]
               (result unit Types.send_error, plain)))
  | Service_whereis ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> arrow (service a) (option (pid a))))
  | Float_equal format ->
      Types.monomorphic (arrow (pair (float format) (float format)) bool)
  | Float_to_bits format ->
      Types.monomorphic (arrow (float format) (integer (Primitive.bits_type format)))
  | Float_of_bits format ->
      Types.monomorphic (arrow (integer (Primitive.bits_type format)) (float format))
  | Float_convert { from; into } ->
      Types.monomorphic (arrow (float from) (float into))
  | Integer_to_float { from; into } ->
      Types.monomorphic (arrow (integer from) (float into))
  | Float_to_integer { from; into; rounding = _ } ->
      Types.monomorphic (arrow (float from) (integer into))

let text_comparison_scheme =
  Types.monomorphic (arrow (pair string string) bool)

let environment =
  Env.extend
    Env.empty
    (List.map
       (fun (name, builtin) -> builtin_type name builtin)
       datatype_names
    @ List.map
        (fun (_, builtin) ->
          Env.Opened (Env.constructor_scope (named_constructors builtin)))
        datatype_names
    @ List.map
        (fun (name, integer) -> builtin_type name (Integer integer))
        integer_names
    @ List.map
        (fun (name, format) -> builtin_type name (Float format))
        float_names
    @ [ builtin_type "char" Char;
        builtin_type "string" String;
        builtin_type "array" Array;
        builtin_type "vector" Vector;
        builtin_type "bytes" Bytes;
        builtin_type "bits" Bits;
        Env.abbreviation "unit" (Types.monomorphic unit);
        Env.abbreviation "region" (Types.monomorphic Types.region) ]
    @ List.map
        (fun overload ->
          Env.Value_name
            {
              name = Overload.spelling overload;
              entry = Primitive (Overload_reference overload);
            })
        Overload.named)

(* The build functions and the reason of the parse form, each in the
   substructure of [Primitive] that the Basis structure of its name opens,
   so that the Basis gives them the scope of every name: [Bytes.buildIn],
   [Bits.buildIn], [Bytes.buildHeap]
   and [Buffer.buildInto].  [Buffer] also holds the writer type and
   [buildError] with its constructors, [Parse] the reason of the parse form,
   [failure], with its constructors, and [Process] the types of a process's
   address, of its mailbox and of a registration's token, and [sendError] and
   [origin] with their constructors, [Reply] the types of a reply target's
   address and token, and [replyError] with its constructors, and
   [Service] the type of a service. *)
let build_structures =
  let build name destination =
    Env.Value_name { name; entry = Build destination }
  in
  let datatype name made ty =
    let definition = Types.monomorphic ty in
    let constructors = Env.constructor_scope (made_constructors made) in
    [ Env.Type_name { name; meaning = { definition; constructors } };
      Env.Opened constructors ]
  in
  let structure name bindings =
    Env.Structure_name { name; structure = Env.extend Env.empty bindings }
  in
  [ structure "Bytes"
      [ build "buildIn" (Bytes_in ()); build "buildHeap" Bytes_heap ];
    structure "Bits" [ build "buildIn" (Bits_in ()) ];
    structure "Buffer"
      ([ build "buildInto" (Writer ());
         Env.abbreviation "writer" (Types.monomorphic Types.writer) ]
      @ datatype "buildError" Types.build_error_datatype Types.build_error);
    structure "Parse"
      (datatype "failure" Types.parse_failure_datatype Types.parse_failure);
    structure "Process"
      (builtin_type "pid" Pid :: builtin_type "mailbox" Mailbox
      :: builtin_type "device" Device
      :: Env.abbreviation "token" (Types.monomorphic Types.token)
      :: datatype "sendError" Types.send_error_datatype Types.send_error
      @ datatype "origin" Types.origin_datatype Types.origin);
    structure "Reply"
      (builtin_type "replyTo" Reply_to
      :: Env.abbreviation "token" (Types.monomorphic Types.reply_token)
      :: datatype "replyError" Types.reply_error_datatype Types.reply_error);
    structure "Service" [ builtin_type "service" Service ] ]

let primitive_binding named =
  Env.Value_name
    { name = Primitive.name named; entry = Primitive (Named_reference named) }

(* The structure [Primitive]: every named primitive under its name, and
   the structures of the build functions and of the reason of `parse`. *)
let primitives =
  Env.extend Env.empty
    (List.map
       primitive_binding Primitive.all
    @ build_structures)

let kinds_primitives structures =
  let kinds = List.concat_map (fun ({ kinds; _ } : Device_kind.structure) -> kinds) structures in
  let operations =
    List.map
      (fun call -> primitive_binding (Device_operation call))
      (List.concat_map Device_kind.calls kinds)
  in
  (* What makes a scalar of a word of a driver's answer. *)
  let truncations =
    List.map
      (fun into ->
        primitive_binding (Convert { from = U32; into; misfit = Keep_low_bits }))
      ([ I8; I16; I32; U8; U16 ] : Types.integer list)
  in
  let types =
    List.map
      (fun ({ name; _ } : Device_kind.t) ->
        Env.abbreviation name (Types.monomorphic (device_type name)))
      kinds
  in
  Env.Structure_name
    { name = Kind_structure.primitives;
      structure = Env.extend primitives (operations @ truncations @ types) }

let basis_environment =
  Env.extend environment
    [ Env.Structure_name { name = "Primitive"; structure = primitives } ]

let bindable name =
  let is_constructor =
    match Env.find environment name with
    | Some (Constructor _) -> true
    | Some (Value _ | Constructor_value _ | Primitive _ | Build _) | None -> false
  in
  Lexer.is_identifier name && not is_constructor
