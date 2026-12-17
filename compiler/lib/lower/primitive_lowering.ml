type form =
  | Operation of Infix.operation
  | Integer_operation of Core_ir.integer_operation
  | Negate
  | Absolute
  | Complement
  | Convert
  | Convert_option of Types.integer
  | Fault of Core_ir.fault

let bitwise : Primitive.bitwise -> Core_ir.integer_operation = function
  | And -> And
  | Or -> Or
  | Xor -> Xor

let shift : Primitive.shift -> Core_ir.integer_operation = function
  | Left -> Shift_left
  | Right_logical -> Shift_right_logical
  | Right_arithmetic -> Shift_right_arithmetic

let form : Primitive.t -> form = function
  | Overloaded (Operator operation) -> Operation operation
  | Overloaded Negate -> Negate
  | Overloaded Absolute -> Absolute
  | Named (Quotient _) -> Integer_operation Quotient
  | Named (Remainder _) -> Integer_operation Remainder
  | Named (Bitwise { operation; at = _ }) ->
      Integer_operation (bitwise operation)
  | Named (Complement _) -> Complement
  | Named (Shift { shift = direction; at = _ }) ->
      Integer_operation (shift direction)
  | Named (Convert { misfit = Fault_overflow; from = _; into = _ }) -> Convert
  | Named (Convert { misfit = None_option; into; from = _ }) ->
      Convert_option into
  | Named (Char_to_u8 | U8_to_char) -> Convert
  | Named Bounds_fault -> Fault Bounds
