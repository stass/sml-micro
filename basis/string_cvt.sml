(* StringCvt: of SML's structure, the forms in which the float structures
   write a number (`Real.fmt`).

   Left out: `radix`, the padding of a text, and the readers of characters
   with what is built on them. *)

structure StringCvt = struct
  datatype realfmt =
      SCI of int option
    | FIX of int option
    | GEN of int option
    | EXACT
end
