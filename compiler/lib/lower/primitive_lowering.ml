type form =
  | Operation of { operation : Infix.operation; at : Core_type.leaf }
  | Unit_equality of Infix.equality
  | Constructor_equality of Infix.equality
  | Address_equality of Infix.equality
  | Integer_operation of {
      operation : Core_ir.integer_operation;
      at : Types.integer;
    }
  | Negate of Types.integer
  | Absolute of Types.integer
  | Complement of Types.integer
  | Convert of {
      from : Core_type.leaf;
      into : Core_type.leaf;
      misfit : Core_ir.misfit;
    }
  | Convert_option of { from : Types.integer; into : Types.integer }
  | Fault of Core_ir.fault
  | Float_sign of {
      format : Types.float_format;
      operation : Core_ir.integer_operation;
      mask : Exact.t;
    }
  | Deref
  | Assign
  | New_array
  | New_array_in
  | Try_new_array_in
  | Element_read
  | Element_write
  | Object_length
  | New_zeroed_array
  | New_zeroed_array_in
  | Freeze
  | Same_leaves
  | Same_place
  | View_length of Core_ir.view_type
  | View_read of { view : Core_ir.view_type; into : Types.integer }
  | View_slice of Core_ir.view_type
  | Bit_read
  | Append_views
  | Bytes_limit
  | Bytes_reserve
  | Bytes_reserve_in
  | Bytes_copy
  | Bytes_put of { width : int }
  | Bytes_seal
  | Bytes_seal_in
  | Send
  | Receive of { form : Primitive.receive_form; origin : bool }
  | Instant_after
  | Sleep
  | Device_operation of Device_kind.call
  | Device_watch
  | Timer of { repeats : bool }
  | Cancel
  | Expect
  | Reply
  | Own_address
  | Service_address
  | Service_number of { class_name : string }
  | Body of string

let bitwise : Primitive.bitwise -> Core_ir.integer_operation = function
  | And -> And
  | Or -> Or
  | Xor -> Xor

let shift : Primitive.shift -> Core_ir.integer_operation = function
  | Left -> Shift_left
  | Right_logical -> Shift_right_logical
  | Right_arithmetic -> Shift_right_arithmetic

(* An operator's operation at its decided operand type. *)
let operator (operator : Primitive.operator) =
  let operation = Primitive.operation operator in
  let at_integer at = Operation { operation; at = Integer at } in
  match operator with
  | Ring { at = Integer_number at; _ }
  | Integer_division { at; _ }
  | Ordering { at = Ordered_number (Integer_number at); _ }
  | Equality { at = Equal_integer at; _ } ->
      at_integer at
  | Ordering { at = Ordered_char; _ } | Equality { at = Equal_char; _ } ->
      Operation { operation; at = Char }
  | Equality { equality = Equal_to; at = Equal_string } -> Body "stringEqual"
  | Equality { equality = Not_equal_to; at = Equal_string } ->
      Body "stringUnequal"
  | Ordering { ordering; at = Ordered_string } ->
      Body
        (match ordering with
        | Less_than -> "stringLess"
        | Less_or_equal -> "stringAtMost"
        | Greater_than -> "stringGreater"
        | Greater_or_equal -> "stringAtLeast")
  | Equality { equality; at = Equal_unit } -> Unit_equality equality
  | Equality { equality; at = Equal_constructor } ->
      Constructor_equality equality
  | Equality { equality; at = Equal_address } -> Address_equality equality
  | Ring { at = Float_number at; _ }
  | Float_divide at
  | Ordering { at = Ordered_number (Float_number at); _ } ->
      Operation { operation; at = Float at }

(* A float's sign operation on its pattern: negation flips the sign bit, the
   highest of the format's bits; the absolute value clears it and keeps every
   other. *)
let float_sign (format : Types.float_format) ~negate =
  let sign_position = match format with F32 -> 31 | F64 -> 63 in
  let sign = Exact.shift_left (Exact.of_int 1) sign_position in
  if negate then Float_sign { format; operation = Xor; mask = sign }
  else
    Float_sign
      { format; operation = And; mask = Exact.subtract sign (Exact.of_int 1) }

let form : Primitive.t -> form = function
  | Overloaded (Operator operation) -> operator operation
  | Overloaded (Negate (Integer_number at)) -> Negate at
  | Overloaded (Absolute (Integer_number at)) -> Absolute at
  | Overloaded (Negate (Float_number format)) -> float_sign format ~negate:true
  | Overloaded (Absolute (Float_number format)) -> float_sign format ~negate:false
  | Named (Quotient at) -> Integer_operation { operation = Quotient; at }
  | Named (Remainder at) -> Integer_operation { operation = Remainder; at }
  | Named (Bitwise { operation; at }) ->
      Integer_operation { operation = bitwise operation; at }
  | Named (Complement at) -> Complement at
  | Named (Shift { shift = direction; at }) ->
      Integer_operation { operation = shift direction; at }
  (* Primitive.misfit to the core IR's: an [option] result is a match
     around a conversion that cannot fault, so the core IR has no
     [None_option]. *)
  | Named (Convert { misfit = Fault_overflow; from; into }) ->
      Convert { from = Integer from; into = Integer into; misfit = Fault_overflow }
  | Named (Convert { misfit = None_option; from; into }) ->
      Convert_option { from; into }
  | Named (Convert { misfit = Keep_low_bits; from; into }) ->
      Convert { from = Integer from; into = Integer into; misfit = Keep_low_bits }
  | Named Char_to_u8 ->
      Convert { from = Char; into = Integer U8; misfit = Fault_overflow }
  | Named U8_to_char ->
      Convert { from = Integer U8; into = Char; misfit = Fault_overflow }
  | Named Bounds_fault -> Fault Bounds
  | Named Overflow_fault -> Fault Overflow
  | Named Unreachable_fault -> Fault Unreachable
  | Named Deref -> Deref
  | Named Assign -> Assign
  | Named Array_make -> New_array
  | Named Array_new_in -> New_array_in
  | Named Array_try_new_in -> Try_new_array_in
  | Named Array_from_list -> Body "arrayFromList"
  | Named Array_tabulate -> Body "arrayTabulate"
  | Named (Array_sub | Vector_sub) -> Element_read
  | Named Array_update -> Element_write
  | Named (Array_length | Vector_length) -> Object_length
  | Named Array_zeroed -> New_zeroed_array
  | Named Array_zeroed_in -> New_zeroed_array_in
  | Named Freeze -> Freeze
  | Named (Process_send | Service_send) -> Send
  | Named (Process_receive { form; origin }) -> Receive { form; origin }
  | Named Process_self -> Own_address
  | Named Service_whereis -> Service_address
  | Named Time_due -> Instant_after
  | Named Process_sleep -> Sleep
  | Named (Device_operation call) -> Device_operation call
  | Named Process_watch -> Device_watch
  | Named Process_send_after -> Timer { repeats = false }
  | Named Process_send_every -> Timer { repeats = true }
  | Named (Process_cancel | Reply_cancel) -> Cancel
  | Named Reply_expect -> Expect
  | Named Reply_send -> Reply
  | Service { class_name } -> Service_number { class_name }
  | Named Bytes_limit -> Bytes_limit
  | Named Object_too_large_fault -> Fault Object_too_large
  | Named Bytes_concat -> Body "bytesConcatHeap"
  | Named Bytes_concat_in -> Body "bytesConcatIn"
  | Named Bytes_concat_with -> Body "bytesConcatWith"
  | Named Bytes_from_chars -> Body "bytesFromChars"
  | Named Bytes_from_words -> Body "bytesFromWords"
  | Named Bytes_from_list -> Body "bytesFromList"
  | Named Bytes_copy_heap -> Body "bytesCopyHeap"
  | Named Bytes_copy_in -> Body "bytesCopyIn"
  | Named Bytes_reserve -> Bytes_reserve
  | Named Bytes_reserve_in -> Bytes_reserve_in
  | Named Bytes_copy -> Bytes_copy
  | Named (Bytes_put_u8 | Bytes_put_char) -> Bytes_put { width = 8 }
  | Named (Bytes_put_last bytes) -> Bytes_put { width = 8 * bytes }
  | Named Bytes_seal -> Bytes_seal
  | Named Bytes_seal_in -> Bytes_seal_in
  | Named Vector_from_list -> Body "vectorFromList"
  | Named Vector_tabulate -> Body "vectorTabulate"
  | Named Vector_concat -> Body "vectorConcat"
  | Named Vector_tabulate_in -> Body "vectorTabulateIn"
  | Named Vector_from_list_in -> Body "vectorFromListIn"
  | Named (String_to_bytes | String_of_bytes | Strings_to_bytes | Bytes_to_bits) -> Same_leaves
  | Named String_same_place -> Same_place
  | Named Bytes_length -> View_length Bytes_view
  | Named (Bytes_read into) -> View_read { view = Bytes_view; into }
  | Named Bytes_slice -> View_slice Bytes_view
  | Named Bits_length -> View_length Bits_view
  | Named (Bits_read into) -> View_read { view = Bits_view; into }
  | Named Bits_slice -> View_slice Bits_view
  | Named Bits_sub -> Bit_read
  | Named String_append -> Append_views
  | Named (Float_equal at) -> Operation { operation = Equality Equal_to; at = Float at }
  | Named (Float_to_bits format) ->
      Convert
        { from = Float format; into = Integer (Primitive.bits_type format); misfit = Same_bits }
  | Named (Float_of_bits format) ->
      Convert
        { from = Integer (Primitive.bits_type format); into = Float format; misfit = Same_bits }
  | Named (Float_convert { from; into }) ->
      Convert { from = Float from; into = Float into; misfit = Nearest_float }
  | Named (Integer_to_float { from; into }) ->
      Convert { from = Integer from; into = Float into; misfit = Nearest_float }
  | Named (Float_to_integer { from; into; rounding }) ->
      Convert { from = Float from; into = Integer into; misfit = Rounded rounding }
