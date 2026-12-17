(* Float_pattern: a float's format and bit pattern.  The one constructor
   masks an F32's bits to 32, so an F32 pattern never carries bits above
   its width and two equal floats have equal fields. *)

type format = F32 | F64

type t = { format : format; bits : Int64.t }

let width = function F32 -> 32 | F64 -> 64

let of_bits format bits =
  match format with
  | F64 -> { format; bits }
  | F32 -> { format; bits = Int64.logand bits 0xFFFF_FFFFL }

let format pattern = pattern.format

let bits pattern = pattern.bits
