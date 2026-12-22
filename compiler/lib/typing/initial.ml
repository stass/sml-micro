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

let pair first second = Types.tuple [ first; second ]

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
  | Builtin (Integer _ | Float _ | Char | String | Array | Vector | Bytes | Bits)
  | Declared _ ->
      Internal_error.unlocated "no initial constructor of this type"

(* A type name of the initial environment: its type constructor applied
   to its parameters. *)
let builtin_type name builtin =
  let tycon = Types.Builtin builtin in
  let definition =
    Types.generic_scheme ~arity:(Types.arity tycon) (Types.constructed tycon)
  in
  Env.Type_name { name; definition }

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
  | Bounds_fault | Unreachable_fault ->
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
  | Vector_sub ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a ->
             marked_tuple [ (vector_type a, local); (int, plain) ] (a, plain)))
  | Vector_length ->
      Types.generic_scheme ~arity:1
        (one_variable (fun a -> marked (vector_type a, local) (int, plain)))
  | String_to_bytes -> Types.monomorphic (marked (string, local) (bytes, local))
  | String_of_bytes -> Types.monomorphic (marked (bytes, local) (string, local))
  | Bytes_length -> Types.monomorphic (marked (bytes, local) (int, plain))
  | Bytes_read into ->
      Types.monomorphic
        (marked_tuple [ (bytes, local); (int, plain) ] (integer into, plain))
  | Bytes_slice ->
      Types.monomorphic
        (marked_tuple [ (bytes, local); (int, plain); (int, plain) ] (bytes, local))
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

let environment =
  let constructor (con : Constructor.t) =
    Env.Value_name
      {
        name = con.name;
        entry = Constructor { con; scheme = constructor_scheme con };
      }
  in
  (* [::] is bound to no name: the operator always means it. *)
  let named (con : Constructor.t) =
    not (Constructor.equal con Constructor.cons)
  in
  Env.extend
    Env.empty
    (List.map
       (fun (name, builtin) -> builtin_type name builtin)
       datatype_names
    @ List.map
        constructor
        (List.filter
           named
           (List.concat_map
              (fun (_, builtin) -> Constructor.of_builtin builtin)
              datatype_names))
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
        Env.Type_name
          { name = "unit"; definition = Types.monomorphic unit };
        Env.Type_name
          { name = "region"; definition = Types.monomorphic Types.region } ]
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
   [buildError] with its constructors, and [Parse] the reason of the parse
   form, [failure], with its constructors. *)
let build_structures =
  let build name destination =
    Env.Value_name { name; entry = Build destination }
  in
  let constructors datatype ty =
    List.map
      (fun (con : Constructor.t) ->
        Env.Value_name
          {
            name = con.name;
            entry = Constructor { con; scheme = Types.monomorphic ty };
          })
      (Constructor.of_datatype datatype)
  in
  let structure name bindings =
    Env.Structure_name { name; structure = Env.extend Env.empty bindings }
  in
  [ structure "Bytes"
      [ build "buildIn" (Bytes_in ()); build "buildHeap" Bytes_heap ];
    structure "Bits" [ build "buildIn" (Bits_in ()) ];
    structure "Buffer"
      ([ build "buildInto" (Writer ());
         Env.Type_name
           { name = "writer"; definition = Types.monomorphic Types.writer };
         Env.Type_name
           {
             name = "buildError";
             definition = Types.monomorphic Types.build_error;
           } ]
      @ constructors Types.build_error_datatype Types.build_error);
    structure "Parse"
      (Env.Type_name
         { name = "failure"; definition = Types.monomorphic Types.parse_failure }
      :: constructors Types.parse_failure_datatype Types.parse_failure) ]

(* The structure [Primitive]: every named primitive under its name, and
   the structures of the build functions and of the reason of `parse`. *)
let primitives =
  Env.extend Env.empty
    (List.map
       (fun named ->
         Env.Value_name
           { name = Primitive.name named; entry = Primitive (Named_reference named) })
       Primitive.all
    @ build_structures)

let basis_environment =
  Env.extend environment
    [ Env.Structure_name { name = "Primitive"; structure = primitives } ]

