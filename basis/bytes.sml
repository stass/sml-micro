(* Bytes: byte strings.  `buildIn (r, <<...>>)` builds whole bytes in the
   innermost region `r`, and `buildHeap <<...>>` builds an immutable heap
   value.  Each is a build function, the name of a build rather than a
   value: it stands only applied to its builder.
   *)

structure Bytes = struct
  open Primitive.Bytes
end
