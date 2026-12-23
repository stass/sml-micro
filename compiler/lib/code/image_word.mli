(** Image_word: the packing that the writers of an image's sections share: a
    value placed in a field of a word or of a layout, as the generated Image
    module gives them, least significant byte first.  A value outside its
    field is the argument error of [writer], the function that was asked to
    write it, so no field is ever cut. *)

(** [placed ~writer field value] is [value] in the bits of [field], every
    other bit zero.
    @raise Invalid_argument when [value] does not fit [field]. *)
val placed : writer:string -> Image.word_field -> int -> int

(** [add buffer ~bytes value] adds the [bytes] low bytes of [value]. *)
val add : Buffer.t -> bytes:int -> int -> unit

(** [put bytes ~writer ~base field value] writes [value] into [field] of the
    layout that starts at [base] in [bytes].
    @raise Invalid_argument when [value] does not fit [field]. *)
val put : Bytes.t -> writer:string -> base:int -> Image.field -> int -> unit
