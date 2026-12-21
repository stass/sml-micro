(** Build_form: where a build puts its value.  A build function's name
    means one of these destinations, not a value: the only use of the name
    is the head of an application whose argument is the destination's
    operand, if it takes one, and a builder.  That application is one
    build, which carries its destination with the operand typed. *)

(** The closed set of destinations, each with the operand that names the
    place, ['target]: none for the heap. *)
type 'target destination =
  | Bytes_in of 'target  (** whole bytes in the region ['target] *)
  | Bits_in of 'target  (** a value of any length in the region ['target] *)
  | Bytes_heap  (** whole bytes on the heap, a value that may escape *)
  | Writer of 'target  (** whole bytes appended to the writer ['target] *)

(** [whole_bytes d]: a value built for [d] must end on a byte boundary, as
    for every destination but [Bits_in]. *)
val whole_bytes : _ destination -> bool

(** [call name d ~builder] spells the complete build [name] stands for,
    with [builder] as its builder, as [Bytes.buildIn (r, <<x:u8>>)]: the
    form a diagnostic shows. *)
val call : string -> _ destination -> builder:string -> string
