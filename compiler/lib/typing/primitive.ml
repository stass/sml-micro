(* Primitive: the closed set of primitives, their order and their names.
   Callers: Initial (the structure [Primitive]), Typed_tree, Eval,
   Lower. *)

type bitwise = And | Or | Xor

type shift = Left | Right_logical | Right_arithmetic

type misfit = Fault_overflow | None_option | Keep_low_bits

type receive_form = Waiting | Into_region | Until_instant | Closing_target

type named =
  | Quotient of Types.integer
  | Remainder of Types.integer
  | Bitwise of { operation : bitwise; at : Types.integer }
  | Complement of Types.integer
  | Shift of { shift : shift; at : Types.integer }
  | Convert of { from : Types.integer; into : Types.integer; misfit : misfit }
  | Char_to_u8
  | U8_to_char
  | Bounds_fault
  | Overflow_fault
  | Unreachable_fault
  | Deref
  | Assign
  | Array_make
  | Array_new_in
  | Array_try_new_in
  | Array_from_list
  | Array_tabulate
  | Array_sub
  | Array_update
  | Array_length
  | Array_zeroed
  | Array_zeroed_in
  | Freeze
  | Vector_from_list
  | Vector_from_list_in
  | Vector_tabulate
  | Vector_tabulate_in
  | Vector_concat
  | Vector_sub
  | Vector_length
  | String_to_bytes
  | String_of_bytes
  | Strings_to_bytes
  | String_same_place
  | Bytes_length
  | Bytes_read of Types.integer
  | Bytes_slice
  | Bytes_to_bits
  | Bits_length
  | Bits_sub
  | Bits_read of Types.integer
  | Bits_slice
  | String_append
  | Bytes_limit
  | Object_too_large_fault
  | Bytes_concat
  | Bytes_concat_in
  | Bytes_concat_with
  | Bytes_from_list
  | Bytes_from_chars
  | Bytes_from_words
  | Bytes_copy_heap
  | Bytes_copy_in
  | Bytes_reserve
  | Bytes_reserve_in
  | Bytes_copy
  | Bytes_put_u8
  | Bytes_put_char
  | Bytes_put_last of int
  | Bytes_seal
  | Bytes_seal_in
  | Process_send
  | Process_receive of { form : receive_form; origin : bool }
  | Process_self
  | Time_due
  | Process_sleep
  | Process_send_after
  | Process_send_every
  | Process_watch
  | Device_operation of Device_kind.call
  | Process_cancel
  | Reply_expect
  | Reply_send
  | Reply_cancel
  | Service_send
  | Service_whereis
  | Float_equal of Types.float_format
  | Float_to_bits of Types.float_format
  | Float_of_bits of Types.float_format
  | Float_convert of { from : Types.float_format; into : Types.float_format }
  | Integer_to_float of { from : Types.integer; into : Types.float_format }
  | Float_to_integer of {
      from : Types.float_format;
      into : Types.integer;
      rounding : Float_rounding.rounding;
    }

type reference =
  | Overload_reference of Overload.t
  | Named_reference of named
  | Service_reference of { class_name : string }

type number =
  | Integer_number of Types.integer
  | Float_number of Types.float_format

type ordered = Ordered_number of number | Ordered_char | Ordered_string

type equality_type =
  | Equal_integer of Types.integer
  | Equal_char
  | Equal_string
  | Equal_unit
  | Equal_constructor
  | Equal_address

type ring = Add | Subtract | Multiply

type division = Floor_divide | Floor_modulo

type operator =
  | Ring of { operation : ring; at : number }
  | Float_divide of Types.float_format
  | Integer_division of { operation : division; at : Types.integer }
  | Ordering of { ordering : Infix.ordering; at : ordered }
  | Equality of { equality : Infix.equality; at : equality_type }

type overload =
  | Operator of operator
  | Negate of number
  | Absolute of number

type t =
  | Overloaded of overload
  | Named of named
  | Service of { class_name : string }

(* Resolution reads the operand type of a use whose declaration has
   closed.  Typing admitted the use only at a type the overload policy
   (Types) allows, so each refusal below is a typing mistake. *)
let refused ty =
  Internal_error.unlocated
    ("an overload at a type its policy refuses: "
    ^ String.concat " " (Types.describe [ ty ]))

(* What an operand type is, as far as any overload can be at it. *)
type kind =
  | Integer_kind of Types.integer
  | Float_kind of Types.float_format
  | Char_kind
  | String_kind
  | Unit_kind
  | Enumeration_kind  (* [bool], a nullary enum *)
  | Address_kind  (* [pid] *)
  | Token_kind  (* the name of a registration, a [u32] *)
  | Other_kind

(* The operation is chosen on the type the program builds, so an abstract
   type is read as its representation: typing admitted the use on the
   abstract type itself.  Only its head decides the kind, and Decide
   asks during typing, so the representation is never built. *)
let kind ty =
  match Types.revealed_head ty with
  | Constructed { tycon = Builtin builtin; _ } -> (
      match builtin with
      | Integer integer -> Integer_kind integer
      | Float format -> Float_kind format
      | Char -> Char_kind
      | String -> String_kind
      | Bool -> Enumeration_kind
      | Pid -> Address_kind
      | List | Option | Result | Ref | Array | Vector | Bytes | Bits | Mailbox | Service
      | Reply_to | Device | Kind _ ->
          Other_kind)
  | Constructed { tycon = Datatype datatype; _ } ->
      if Types.nullary_enum datatype then Enumeration_kind
      else if Types.names_registration datatype then Token_kind
      else Other_kind
  | Constructed { tycon = Abstract _; _ } ->
      Internal_error.unlocated "an abstract type left in a revealed view"
  | Tuple [] -> Unit_kind
  | Tuple (_ :: _) | Variable _ | Function _ | Record _ -> Other_kind

let number ty =
  match kind ty with
  | Integer_kind integer -> Integer_number integer
  | Float_kind format -> Float_number format
  | Char_kind | String_kind | Unit_kind | Enumeration_kind | Address_kind | Token_kind
  | Other_kind ->
      refused ty

let integer ty =
  match kind ty with
  | Integer_kind integer -> integer
  | Float_kind _ | Char_kind | String_kind | Unit_kind | Enumeration_kind
  | Address_kind | Token_kind | Other_kind ->
      refused ty

let float_format ty =
  match kind ty with
  | Float_kind format -> format
  | Integer_kind _ | Char_kind | String_kind | Unit_kind | Enumeration_kind
  | Address_kind | Token_kind | Other_kind ->
      refused ty

let ordered ty =
  match kind ty with
  | Char_kind -> Ordered_char
  | String_kind -> Ordered_string
  | Integer_kind _ | Float_kind _ | Unit_kind | Enumeration_kind
  | Address_kind | Token_kind | Other_kind ->
      Ordered_number (number ty)

let equality_type ty =
  match kind ty with
  | Integer_kind integer -> Equal_integer integer
  | Char_kind -> Equal_char
  | String_kind -> Equal_string
  | Unit_kind -> Equal_unit
  | Enumeration_kind -> Equal_constructor
  | Address_kind -> Equal_address
  | Token_kind -> Equal_integer U32
  | Float_kind _ | Other_kind -> refused ty


let operator (operation : Infix.operation) ~operand =
  match operation with
  | Arithmetic Add -> Ring { operation = Add; at = number operand }
  | Arithmetic Subtract -> Ring { operation = Subtract; at = number operand }
  | Arithmetic Multiply -> Ring { operation = Multiply; at = number operand }
  | Arithmetic Float_divide -> Float_divide (float_format operand)
  | Arithmetic Floor_divide ->
      Integer_division { operation = Floor_divide; at = integer operand }
  | Arithmetic Floor_modulo ->
      Integer_division { operation = Floor_modulo; at = integer operand }
  | Ordering ordering -> Ordering { ordering; at = ordered operand }
  | Equality equality -> Equality { equality; at = equality_type operand }

(* An overload at its function type: an operator takes a pair of its
   operand type, [~] and [abs] their operand. *)
let overload_at (overload : Overload.t) ty =
  match Types.view ty with
  | Function { domain; _ } -> (
      match (overload, Types.view domain) with
      | Operator operation, Tuple [ operand; _ ] ->
          Operator (operator operation ~operand)
      | Negate, _ -> Negate (number domain)
      | Absolute, _ -> Absolute (number domain)
      | ( Operator _,
          (Tuple _ | Variable _ | Constructed _ | Function _ | Record _) ) ->
          refused ty)
  | Variable _ | Constructed _ | Tuple _ | Record _ -> refused ty

let resolve reference ty =
  match reference with
  | Overload_reference overload -> Overloaded (overload_at overload ty)
  | Named_reference named -> Named named
  | Service_reference { class_name } -> Service { class_name }

let operation : operator -> Infix.operation = function
  | Ring { operation = Add; _ } -> Arithmetic Add
  | Ring { operation = Subtract; _ } -> Arithmetic Subtract
  | Ring { operation = Multiply; _ } -> Arithmetic Multiply
  | Float_divide _ -> Arithmetic Float_divide
  | Integer_division { operation = Floor_divide; _ } -> Arithmetic Floor_divide
  | Integer_division { operation = Floor_modulo; _ } -> Arithmetic Floor_modulo
  | Ordering { ordering; _ } -> Ordering ordering
  | Equality { equality; _ } -> Equality equality

let source : overload -> Overload.t = function
  | Operator operator -> Operator (operation operator)
  | Negate _ -> Negate
  | Absolute _ -> Absolute


let integers : Types.integer list = [ I8; I16; I32; I64; U8; U16; U32; U64 ]

(* An integer type in a member name, capitalized after a prefix. *)
let integer_name : Types.integer -> string = function
  | I8 -> "I8"
  | I16 -> "I16"
  | I32 -> "I32"
  | I64 -> "I64"
  | U8 -> "U8"
  | U16 -> "U16"
  | U32 -> "U32"
  | U64 -> "U64"

(* The widest type of an integer type's signedness: what [truncate] takes. *)
let large : Types.integer -> Types.integer = function
  | I8 | I16 | I32 | I64 -> I64
  | U8 | U16 | U32 | U64 -> U64

(* The conversions between two different types that keep the low bits:
   [truncate], from the widest type of the target's signedness, and a signed
   structure's [toBits] and [fromBits], between the two types of one width,
   which keep every bit. *)
let keeps_low_bits ~from ~into =
  from = large into
  || (Types.integer_form from).bits = (Types.integer_form into).bits

let conversions =
  List.concat_map
    (fun from ->
      List.concat_map
        (fun into ->
          if from = into then []
          else
            [ Convert { from; into; misfit = Fault_overflow };
              Convert { from; into; misfit = None_option } ]
            @
            if keeps_low_bits ~from ~into then
              [ Convert { from; into; misfit = Keep_low_bits } ]
            else [])
        integers)
    integers

let receives =
  List.concat_map
    (fun origin ->
      List.map
        (fun form -> Process_receive { form; origin })
        [ Waiting; Into_region; Until_instant; Closing_target ])
    [ false; true ]

let all =
  List.concat_map
    (fun at ->
      [ Quotient at;
        Remainder at;
        Bitwise { operation = And; at };
        Bitwise { operation = Or; at };
        Bitwise { operation = Xor; at };
        Complement at;
        Shift { shift = Left; at };
        Shift { shift = Right_logical; at };
        Shift { shift = Right_arithmetic; at } ])
    integers
  @ conversions
  @ [ Char_to_u8; U8_to_char; Bounds_fault; Overflow_fault; Unreachable_fault; Deref; Assign;
      Array_make; Array_new_in; Array_try_new_in; Array_from_list; Array_tabulate; Array_sub; Array_update;
      Array_length; Array_zeroed; Array_zeroed_in; Freeze; Vector_from_list;
      Vector_from_list_in; Vector_tabulate; Vector_tabulate_in; Vector_concat; Vector_sub;
      Vector_length;
      String_to_bytes; String_of_bytes; Strings_to_bytes; String_same_place; Bytes_length;
      Bytes_read U8; Bytes_read U32; Bytes_slice; Bytes_to_bits; Bits_length; Bits_sub;
      Bits_read U32; Bits_slice; String_append; Bytes_limit;
      Object_too_large_fault; Bytes_concat; Bytes_concat_in; Bytes_concat_with;
      Bytes_from_list; Bytes_from_chars;
      Bytes_from_words; Bytes_copy_heap;
      Bytes_copy_in; Bytes_put_u8; Bytes_put_char; Bytes_put_last 1;
      Bytes_put_last 2; Bytes_put_last 3; Bytes_put_last 4; Bytes_put_last 5; Bytes_put_last 6;
      Bytes_put_last 7; Bytes_put_last 8;
      Bytes_reserve; Bytes_reserve_in; Bytes_copy; Bytes_seal; Bytes_seal_in;
      Process_send; Process_self; Time_due; Process_sleep; Process_send_after; Process_send_every; Process_cancel; Process_watch;
      Reply_expect; Reply_send; Reply_cancel;
      Service_send; Service_whereis ]
  @ receives
  @ List.concat_map
      (fun (format : Types.float_format) ->
        let other : Types.float_format =
          match format with F32 -> F64 | F64 -> F32
        in
        [ Float_equal format;
          Float_to_bits format;
          Float_of_bits format;
          Float_convert { from = format; into = other };
          Integer_to_float { from = I32; into = format };
          Integer_to_float { from = I64; into = format } ]
        @ List.map
            (fun rounding ->
              Float_to_integer { from = format; into = I32; rounding })
            [ Float_rounding.Floor; Ceiling; Truncate; Nearest ])
      [ F32; F64 ]

let text_equality equality =
  Overloaded (Operator (Equality { equality; at = Equal_string }))

let text_ordering ordering =
  Overloaded (Operator (Ordering { ordering; at = Ordered_string }))

let text_comparisons =
  List.map text_equality [ Equal_to; Not_equal_to ]
  @ List.map text_ordering [ Less_than; Less_or_equal; Greater_than; Greater_or_equal ]

let body_only = function
  | Array_zeroed | Array_zeroed_in | Freeze | Bytes_reserve | Bytes_reserve_in | Bytes_copy
  | Bytes_put_u8 | Bytes_put_char | Bytes_put_last _ | Bytes_seal | Bytes_seal_in ->
      true
  | Quotient _ | Remainder _ | Bitwise _ | Complement _ | Shift _ | Convert _
  | Char_to_u8 | U8_to_char | Bounds_fault | Overflow_fault | Unreachable_fault | Deref
  | Assign | Array_make | Array_new_in | Array_try_new_in | Array_from_list | Array_tabulate | Array_sub
  | Array_update | Array_length | Vector_from_list | Vector_from_list_in | Vector_tabulate
  | Vector_tabulate_in | Vector_concat | Vector_sub | Vector_length | String_to_bytes
  | String_of_bytes | Strings_to_bytes | String_same_place | Bytes_length | Bytes_read _ | Bytes_slice
  | Bytes_to_bits | Bits_length | Bits_sub | Bits_read _ | Bits_slice
  | String_append | Bytes_limit | Object_too_large_fault
  | Bytes_concat | Bytes_concat_in | Bytes_concat_with | Bytes_from_list
  | Bytes_from_chars | Bytes_from_words | Bytes_copy_heap | Bytes_copy_in
  | Float_equal _ | Float_to_bits _
  | Float_of_bits _ | Float_convert _
  | Integer_to_float _ | Float_to_integer _ | Process_send
  | Process_receive _ | Process_self | Service_send | Service_whereis
  | Time_due | Process_sleep | Process_send_after | Process_send_every | Process_cancel
  | Reply_expect | Reply_send | Reply_cancel | Process_watch | Device_operation _ ->
      false

let registers = function
  | Named (Process_send_after | Process_send_every | Reply_expect) -> true
  | Named
      ( Array_zeroed | Array_zeroed_in | Freeze | Bytes_reserve | Bytes_reserve_in
      | Bytes_copy | Bytes_put_u8 | Bytes_put_char | Bytes_put_last _ | Bytes_seal
      | Bytes_seal_in | Quotient _ | Remainder _ | Bitwise _ | Complement _ | Shift _
      | Convert _ | Char_to_u8 | U8_to_char | Bounds_fault | Overflow_fault
      | Unreachable_fault | Deref | Assign | Array_make | Array_new_in | Array_try_new_in
      | Array_from_list | Array_tabulate | Array_sub | Array_update | Array_length
      | Vector_from_list | Vector_from_list_in | Vector_tabulate | Vector_tabulate_in
      | Vector_concat | Vector_sub | Vector_length | String_to_bytes | String_of_bytes
      | Strings_to_bytes | String_same_place | Bytes_length | Bytes_read _ | Bytes_slice | Bytes_to_bits
      | Bits_length | Bits_sub | Bits_read _ | Bits_slice | String_append | Bytes_limit
      | Object_too_large_fault | Bytes_concat | Bytes_concat_in | Bytes_concat_with
      | Bytes_from_list | Bytes_from_chars | Bytes_from_words | Bytes_copy_heap
      | Bytes_copy_in | Float_equal _ | Float_to_bits _ | Float_of_bits _ | Float_convert _
      | Integer_to_float _ | Float_to_integer _ | Process_send | Process_receive _
      | Process_self | Service_send | Service_whereis | Time_due | Process_sleep | Process_cancel | Process_watch
      | Device_operation _
      | Reply_send | Reply_cancel )
  | Overloaded _ | Service _ ->
      false

(* The parts of the type of a use of a message operation. *)

let unexpected () =
  Internal_error.unlocated "a message operation at a type its scheme does not give"

let domain ty =
  match Types.revealed_view ty with
  | Function { domain; _ } -> domain
  | Variable _ | Constructed _ | Tuple _ | Record _ -> unexpected ()

let first_component ty =
  match Types.revealed_view ty with
  | Tuple (first :: _) -> first
  | Tuple [] | Variable _ | Constructed _ | Function _ | Record _ -> unexpected ()

let second_component ty =
  match Types.revealed_view ty with
  | Tuple (_ :: second :: _) -> second
  | Tuple ([] | [ _ ]) | Variable _ | Constructed _ | Function _ | Record _ -> unexpected ()

let watched_type primitive ty =
  if primitive = Named Process_watch then Some (first_component (domain ty)) else None

let message_type primitive ty =
  let domain () = domain ty in
  let of_named builtin ty =
    match Types.revealed_view ty with
    | Constructed { tycon; args = [ message ] }
      when Types.same_tycon tycon (Builtin builtin) ->
        message
    | Constructed _ | Tuple _ | Variable _ | Function _ | Record _ -> unexpected ()
  in
  match primitive with
  | Named (Process_send | Service_send | Reply_send) -> Some (second_component (domain ()))
  | Named (Process_receive { form = Waiting; origin = _ } | Process_self | Reply_expect) ->
      Some (of_named Mailbox (domain ()))
  | Named Service_whereis -> Some (of_named Service (domain ()))
  | Named
      ( Process_receive { form = Until_instant | Closing_target; origin = _ }
      | Process_send_after | Process_send_every ) ->
      Some (of_named Mailbox (first_component (domain ())))
  | Named (Process_receive { form = Into_region; origin = _ } | Process_watch) ->
      Some (of_named Mailbox (second_component (domain ())))
  | Overloaded _
  | Named
      ( Time_due | Process_sleep | Process_cancel | Reply_cancel | Device_operation _
      | Quotient _ | Remainder _ | Bitwise _ | Complement _ | Shift _
      | Convert _ | Char_to_u8 | U8_to_char | Bounds_fault | Overflow_fault | Unreachable_fault
      | Deref | Assign | Array_make | Array_new_in | Array_try_new_in
      | Array_from_list | Array_tabulate | Array_sub | Array_update
      | Array_length | Array_zeroed | Array_zeroed_in | Freeze
      | Vector_from_list | Vector_from_list_in | Vector_tabulate
      | Vector_tabulate_in | Vector_concat | Vector_sub | Vector_length | String_to_bytes
      | String_of_bytes | Strings_to_bytes | String_same_place | Bytes_length | Bytes_read _
      | Bytes_slice | Bytes_to_bits | Bits_length | Bits_sub | Bits_read _
      | Bits_slice | String_append | Bytes_limit | Object_too_large_fault
      | Bytes_concat | Bytes_concat_in | Bytes_concat_with | Bytes_from_list
      | Bytes_from_chars | Bytes_from_words | Bytes_copy_heap | Bytes_copy_in
      | Bytes_reserve | Bytes_reserve_in | Bytes_copy | Bytes_put_u8
      | Bytes_put_char | Bytes_put_last _ | Bytes_seal | Bytes_seal_in | Float_equal _
      | Float_to_bits _ | Float_of_bits _ | Float_convert _
      | Integer_to_float _ | Float_to_integer _ )
  | Service _ ->
      None

let float_name : Types.float_format -> string = function
  | F32 -> "F32"
  | F64 -> "F64"

let rounding_name rounding = String.capitalize_ascii (Float_rounding.name rounding)

let bitwise_name = function And -> "andb" | Or -> "orb" | Xor -> "xorb"

let shift_name = function
  | Left -> "shiftLeft"
  | Right_logical -> "shiftRight"
  | Right_arithmetic -> "shiftRightArithmetic"

let name = function
  | Quotient at -> "quot" ^ integer_name at
  | Remainder at -> "rem" ^ integer_name at
  | Bitwise { operation; at } -> bitwise_name operation ^ integer_name at
  | Complement at -> "notb" ^ integer_name at
  | Shift { shift; at } -> shift_name shift ^ integer_name at
  | Convert { from; into; misfit } ->
      let suffix =
        match misfit with
        | Fault_overflow -> ""
        | None_option -> "Option"
        | Keep_low_bits -> "Truncate"
      in
      String.lowercase_ascii (integer_name from)
      ^ "To" ^ integer_name into ^ suffix
  | Char_to_u8 -> "charToU8"
  | U8_to_char -> "u8ToChar"
  | Bounds_fault -> "boundsFault"
  | Overflow_fault -> "overflowFault"
  | Unreachable_fault -> "unreachableFault"
  | Deref -> "deref"
  | Assign -> "assign"
  | Array_make -> "array"
  | Array_new_in -> "arrayNewIn"
  | Array_try_new_in -> "arrayTryNewIn"
  | Array_from_list -> "arrayFromList"
  | Array_tabulate -> "arrayTabulate"
  | Array_sub -> "arraySub"
  | Array_update -> "arrayUpdate"
  | Array_length -> "arrayLength"
  | Array_zeroed -> "arrayZeroed"
  | Array_zeroed_in -> "arrayZeroedIn"
  | Freeze -> "freeze"
  | Vector_from_list -> "vectorFromList"
  | Vector_from_list_in -> "vectorFromListIn"
  | Vector_tabulate -> "vectorTabulate"
  | Vector_tabulate_in -> "vectorTabulateIn"
  | Vector_concat -> "vectorConcat"
  | Vector_sub -> "vectorSub"
  | Vector_length -> "vectorLength"
  | String_to_bytes -> "stringToBytes"
  | String_of_bytes -> "stringOfBytes"
  | Strings_to_bytes -> "stringsToBytes"
  | String_same_place -> "stringSamePlace"
  | Bytes_length -> "bytesLength"
  | Bytes_read into -> "bytesRead" ^ integer_name into
  | Bytes_slice -> "bytesSlice"
  | Bytes_to_bits -> "bytesToBits"
  | Bits_length -> "bitsLength"
  | Bits_sub -> "bitsSub"
  | Bits_read into -> "bitsRead" ^ integer_name into
  | Bits_slice -> "bitsSlice"
  | String_append -> "stringAppend"
  | Bytes_limit -> "bytesLimit"
  | Object_too_large_fault -> "objectTooLargeFault"
  | Bytes_concat -> "bytesConcatHeap"
  | Bytes_concat_in -> "bytesConcatIn"
  | Bytes_concat_with -> "bytesConcatWith"
  | Bytes_from_list -> "bytesFromList"
  | Bytes_from_chars -> "bytesFromChars"
  | Bytes_from_words -> "bytesFromWords"
  | Bytes_copy_heap -> "bytesCopyHeap"
  | Bytes_copy_in -> "bytesCopyIn"
  | Bytes_reserve -> "bytesReserve"
  | Bytes_reserve_in -> "bytesReserveIn"
  | Bytes_copy -> "bytesCopy"
  | Bytes_put_u8 -> "bytesPutU8"
  | Bytes_put_char -> "bytesPutChar"
  | Bytes_put_last bytes -> "bytesPutLast" ^ string_of_int bytes
  | Bytes_seal -> "bytesSeal"
  | Bytes_seal_in -> "bytesSealIn"
  | Process_send -> "processSend"
  | Process_receive { form; origin } ->
      let structure, ending =
        match form with
        | Waiting -> ("process", "")
        | Into_region -> ("process", "In")
        | Until_instant -> ("process", "By")
        | Closing_target -> ("reply", "By")
      in
      structure ^ "Receive" ^ (if origin then "From" else "") ^ ending
  | Process_self -> "processSelf"
  | Time_due -> "timeDue"
  | Process_sleep -> "processSleep"
  | Process_send_after -> "processSendAfter"
  | Process_send_every -> "processSendEvery"
  | Process_cancel -> "processCancel"
  | Process_watch -> "processWatch"
  | Device_operation call -> Device_kind.spelled call
  | Reply_expect -> "replyExpect"
  | Reply_send -> "replySend"
  | Reply_cancel -> "replyCancel"
  | Service_send -> "serviceSend"
  | Service_whereis -> "serviceWhereis"
  | Float_equal format -> "equal" ^ float_name format
  | Float_to_bits format ->
      String.lowercase_ascii (float_name format) ^ "ToBits"
  | Float_of_bits format ->
      String.lowercase_ascii (float_name format) ^ "FromBits"
  | Float_convert { from; into } ->
      String.lowercase_ascii (float_name from) ^ "To" ^ float_name into
  | Integer_to_float { from; into } ->
      String.lowercase_ascii (integer_name from) ^ "To" ^ float_name into
  | Float_to_integer { from; into; rounding } ->
      String.lowercase_ascii (float_name from)
      ^ "To" ^ integer_name into ^ rounding_name rounding

let spelling = function
  | Overloaded overload -> Overload.spelling (source overload)
  | Named named -> "Primitive." ^ name named
  | Service { class_name } -> "Services." ^ class_name

let bits_type : Types.float_format -> Types.integer = function
  | F32 -> U32
  | F64 -> U64
