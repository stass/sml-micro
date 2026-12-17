(** A code section as bytes: its code units, in the byte order of the image
    format. *)

(** Bytes that hold a whole number of code units, and at most
    [Image.max_code_units] of them. *)
type t

(** The most bytes a code section holds. *)
val max_bytes : int

(** [of_bytes bytes] is the code units of [bytes], or [None] when the count
    of bytes is not a whole number of units or holds more units than a code
    section may: the two cases of the image rule code_section_size. *)
val of_bytes : string -> t option

(** The bytes of the units, as [of_bytes] was given them. *)
val to_string : t -> string

(** The count of units. *)
val count : t -> int

(** [get units pc] is the unit at [pc], from 0 to [count units - 1]. *)
val get : t -> int -> int

(** [add buffer unit] appends the bytes of one code unit, a value from 0 to
    the largest a unit holds. *)
val add : Buffer.t -> int -> unit
