(** Programs over the functions of [String] that build and cut texts, and
    over the texts of integers, for the differential test; each gives an
    [int]: the digest of what it computed, or a fault where a truth it
    states is false. *)
val written_programs : String_programs.program list

(** Programs, by name, that read a number outside its type from a text and
    fault with [Overflow]. *)
val past_their_type : (string * string) list
