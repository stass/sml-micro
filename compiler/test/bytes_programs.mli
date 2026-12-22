(** Programs over the functions of [Bytes] and [Bits], for the differential
    test; each gives an [int]: the digest of what it computed, or a fault
    where a truth it states is false. *)
val written_programs : String_programs.program list

(** Programs that ask for more bytes than a byte string holds, with their
    names. *)
val past_the_limit : (string * string) list
