(** Bit_column: the column of a clause matrix that holds bit patterns over
    one view: what each row still tests and binds there, what the path to a
    node has read of the view, and what a test's outcome decides.

    Only the fields a pattern places at constant positions are here, its
    first fields up to the first whose width is read from the input: a
    later field that is not the rest of the view is taken by its rule's
    guard (Bit_rule).

    Whether two rows' fields are the same bits read the same way, and
    whether two contents are one test, is Bit_test's answer alone, so the
    tree and the match check agree on it.  Everything here is a function
    of its arguments: Match_compile makes the tests, steps and rows. *)

(** A row's bit pattern: its fields, the length pattern the path has not
    decided, and the literal and pin fields it has not. *)
type cell

val cell : Core_ir.bit_pattern -> cell

(** [pattern cell]: the pattern [cell] was made of. *)
val pattern : cell -> Core_ir.bit_pattern

(** [fields cell]: how many fields the pattern has, the work of making
    [cell]. *)
val fields : cell -> int

(** [undecided cell]: how many tests the path has left undecided, the
    length's and those of contents, the work of a row that carries
    [cell]. *)
val undecided : cell -> int

(** [tests cell]: the path has left something of [cell] to test. *)
val tests : cell -> bool

(** [length cell]: the length pattern the path has not decided. *)
val length : cell -> Core_ir.length_bound option

val length_passed : cell -> cell

(** {2 What a path has read} *)

(** The windows a path has loaded of the view, with the fields it cut
    from each, and the positions it computed. *)
type reads

val nothing_read : reads

(** A loaded window. *)
type window

val loaded : window -> Bit_code.loaded

(** [held reads cell j]: the loaded window that field [j] of [cell] was
    read in, where one was. *)
val held : reads -> cell -> int -> window option

(** A window to load, [start] bits from the view's first bit. *)
type planned = { start : int; window : Bit_windows.t }

(** [plan reads first rows]: the windows of the fields the path has not
    read, as few as may be, over the layout of [first], whose length the
    path has decided: so every field of it at a constant position is
    present.  [first] or one of [rows] that has the field too gives each a
    value. *)
val plan : reads -> cell -> cell list -> planned list

(** [load reads cell planned loaded]: [reads] with the window [planned]
    over the layout of [cell], and that window. *)
val load : reads -> cell -> planned -> Bit_code.loaded -> reads * window

(** [cut reads cell j]: the value of field [j] of [cell] that the path cut
    from the window that holds it, where it did; [with_cut] is [reads] with
    it. *)
val cut : reads -> cell -> int -> Core_ir.operand option

val with_cut : reads -> cell -> int -> Core_ir.operand -> reads

(** [offset reads at] and [rest reads at]: the offset in the owner of the
    position [at], and the length of the view from it on, where the path
    computed them. *)
val offset : reads -> int -> Core_ir.operand option

val with_offset : reads -> int -> Core_ir.operand -> reads
val rest : reads -> int -> Core_ir.operand option
val with_rest : reads -> int -> Core_ir.operand -> reads

(** {2 Values a row binds} *)

(** What a variable of a cell's pattern is bound to: the value of an
    integer field, the owner's offset at a position, a constant length, or
    the length of the rest of the view from a position on. *)
type binding = Field of int | Offset of int | Constant_length of int | Rest_from of int

(** [bindings cell]: each variable [cell] binds, in field order, a view's
    offset before its length. *)
val bindings : cell -> (Core_name.var * binding) list

(** {2 Tests of contents} *)

(** Adjacent literal and pin fields that one window holds, tested
    together: their indexes, ascending, at least one. *)
type run

val first_field : run -> int
val is_single : run -> bool

(** [runs reads first rows]: the runs of the fields [first] still
    tests that a loaded window holds, and, once the length of [first] is
    decided, those that a planned one will, in field order. *)
val runs : reads -> cell -> cell list -> run list

(** [members window cell run]: the fields of [run] as [cell] has them,
    with their places in [window]. *)
val members : window -> cell -> run -> Bit_code.run

(** [member window cell j]: field [j] of [cell], with its place in
    [window]. *)
val member : window -> cell -> int -> Bit_code.field * int

(** [literal_value cell run]: what [run], of literals in [cell], reads as
    where every field holds its literal: the value of the field where it is
    single, else the bits of the run (Bit_code.literal_run). *)
val literal_value : cell -> run -> Exact.t

(** The contents a run requires: the literal or the pin of each field. *)
type contents

val contents : cell -> run -> contents

(** [literals cell run]: every field of [run] is a literal in [cell]. *)
val literals : cell -> run -> bool

(** A cell beside the first row's: [cell], and how many fields from the
    start the two patterns agree on. *)
type beside = private { cell : cell; shared : int }

val beside : first:cell -> cell -> beside

(** [makes ~first run (beside ~first cell)]: [cell] still makes the test of
    [first]'s [run] on the same fields: that of the same contents, or,
    where the run is of literals, of literals of its own, which a switch
    tells apart. *)
val makes : first:cell -> run -> beside -> bool

(** What a test of a run of [first]'s established: the fields hold these
    contents, or not all of any of these. *)
type outcome = Holds of contents | Holds_none of contents list

(** [decided ~first outcome cell]: [cell] without the tests [outcome]
    passes, none where it fails one.  A run that failed decides none of
    its fields alone. *)
val decided : first:cell -> outcome -> cell -> cell option
