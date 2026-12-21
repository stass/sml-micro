(* Buffer: writers, each one output block and a count of the bytes written
   to it.  `buildInto (w, <<...>>)` appends whole bytes to the writer `w`
   and returns `Ok ()`, or `Err TooLarge` for a value the block can never
   hold and `Err Full` for one that does not fit the room left, writing
   nothing.  It is a build function, the name of a build rather than a
   value, and stands only applied to its builder.  `writer` is abstract:
   only the operation that acquires a block makes one.
   *)

structure Buffer = struct
  open Primitive.Buffer
end
