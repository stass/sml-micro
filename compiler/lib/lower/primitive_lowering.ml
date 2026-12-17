type form =
  | Operation of Infix.operation
  | Integer_operation of Core_ir.integer_operation
  | Negate of Types.integer
  | Absolute of Types.integer
  | Complement
  | Convert of Core_ir.misfit
  | Convert_option of Types.integer
  | Fault of Core_ir.fault
  | Float_primitive

let bitwise : Primitive.bitwise -> Core_ir.integer_operation = function
  | And -> And
  | Or -> Or
  | Xor -> Xor

let shift : Primitive.shift -> Core_ir.integer_operation = function
  | Left -> Shift_left
  | Right_logical -> Shift_right_logical
  | Right_arithmetic -> Shift_right_arithmetic

let form : Primitive.t -> form = function
  | Overloaded (Operator operator) -> Operation (Primitive.operation operator)
  | Overloaded (Negate (Integer_number at)) -> Negate at
  | Overloaded (Absolute (Integer_number at)) -> Absolute at
  | Overloaded (Negate (Float_number _) | Absolute (Float_number _)) ->
      Float_primitive
  | Named (Quotient _) -> Integer_operation Quotient
  | Named (Remainder _) -> Integer_operation Remainder
  | Named (Bitwise { operation; at = _ }) ->
      Integer_operation (bitwise operation)
  | Named (Complement _) -> Complement
  | Named (Shift { shift = direction; at = _ }) ->
      Integer_operation (shift direction)
  (* Primitive.misfit to the core IR's: an [option] result is a match
     around a conversion that cannot fault, so the core IR has no
     [None_option]. *)
  | Named (Convert { misfit = Fault_overflow; from = _; into = _ }) ->
      Convert Fault_overflow
  | Named (Convert { misfit = None_option; into; from = _ }) ->
      Convert_option into
  | Named (Convert { misfit = Keep_low_bits; from = _; into = _ }) ->
      Convert Keep_low_bits
  | Named (Char_to_u8 | U8_to_char) -> Convert Fault_overflow
  | Named Bounds_fault -> Fault Bounds
  | Named
      ( Float_equal _ | Float_to_bits _ | Float_of_bits _ | Float_convert _
      | Integer_to_float _ | Float_to_integer _ ) ->
      Float_primitive
