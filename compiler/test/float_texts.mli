(** Float_texts: programs over the texts of floats, for test_float_text, which
    runs them on the evaluator, and for the differential test.  The [main]
    of each gives the index of its first text that is not the expected one,
    or [~1]. *)

(** A float by its bits and its shortest digits, as a line of
    float_reference/shortest.txt states them. *)
type vector

(** [line vector]: the line it was read from. *)
val line : vector -> string

(** [vectors text]: those of [text], in order.  A line it cannot read
    fails with [Failure]. *)
val vectors : string -> vector list

(** [chunks size vectors]: them in lists of [size], the last of the rest. *)
val chunks : int -> vector list -> vector list list

(** [exact_program vectors]: the text of each in the form that writes its
    shortest digits, against the digits the vector states. *)
val exact_program : vector list -> string

(** Programs, by name, over every form and its edges. *)
val layout_programs : (string * string) list

(** Programs, by name, that ask for more places than a text holds bytes and
    fault with [ObjectTooLarge]. *)
val past_the_limit : (string * string) list

(** Programs, by name, that ask for a count below a form's least one and
    fault with [Bounds] before they give the form a float. *)
val refused_counts : (string * string) list
