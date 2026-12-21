(* Parse: the reason of the parse form.  When no input that extends the one
   parsed can match its layout, the form's `Bad` arm receives a `failure`
   and the offset in bits where it was found: `Literal` for a literal or a
   pin that its field does not equal, `Length` for a size that is invalid
   or a field whose end does not fit `int`, and `Alignment` for a field
   that must start on a byte boundary and does not.  The form's typing
   takes this datatype from the Basis, so a program's own `Parse` does not
   change the reason's type.
   *)

structure Parse = struct
  open Primitive.Parse
end
