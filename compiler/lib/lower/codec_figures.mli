(** Codec_figures: what a message takes, read from its codec table.  The
    walk is over choices of constructors, and never lists them: the figures
    are those [spec/codec] derives, which the comparison of the compiler's
    tables with it checks. *)

(** The largest amount of a figure, with the constructors of the value that
    reaches it that hold its objects, outermost first: those the table has an
    alternative for. *)
type reached = { amount : int; by : string list }

(** The objects one decode creates at most. *)
val objects : Codec_table.t -> reached

(** The words of those objects at most, headers included, that a message
    within [limit] bytes decodes to. *)
val words : Codec_table.t -> limit:int -> reached

(** The fewest bytes a value encodes to. *)
val smallest : Codec_table.t -> int

(** The most bytes a value encodes to, among the values that decode to at
    most [Codec.table_slots] words. *)
val largest : Codec_table.t -> int
