(* Primitive: the closed set of primitives, their order and their names.
   Callers: Initial (the structure [Primitive]), Typed_tree, Eval,
   Lower. *)

type bitwise = And | Or | Xor

type shift = Left | Right_logical | Right_arithmetic

type misfit = Fault_overflow | None_option | Keep_low_bits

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

type t = Overloaded of Overload.t | Named of named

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

(* The widest type of an integer type's signedness: what [truncate] takes
   (design 4, "Numbers"). *)
let large : Types.integer -> Types.integer = function
  | I8 | I16 | I32 | I64 -> I64
  | U8 | U16 | U32 | U64 -> U64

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
            if from = large into then
              [ Convert { from; into; misfit = Keep_low_bits } ]
            else [])
        integers)
    integers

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
  @ [ Char_to_u8; U8_to_char; Bounds_fault ]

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

let spelling = function
  | Overloaded overload -> Overload.spelling overload
  | Named named -> "Primitive." ^ name named
