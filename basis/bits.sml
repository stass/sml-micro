(* Bits: bit strings of any length.  `buildIn (r, <<...>>)` builds a value
   of any length in the innermost region `r`; it is a build function, the
   name of a build rather than a value, and stands only applied to its
   builder.
   *)

structure Bits = struct
  open Primitive.Bits
end
