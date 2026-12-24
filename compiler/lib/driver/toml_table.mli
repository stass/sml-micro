(** An untrusted TOML text as the tables a reader judges key by key.

    Every file that smlmc takes in TOML is read through here, so all are
    bounded alike and refused alike: one line of printable ASCII, which opens
    with the line of the table at fault, or the one where the value of the key
    at fault ends, and shows text of the file escaped. *)

(** The most bytes of a text: a caller reads no more. *)
val max_bytes : int

(** A table of the text, which knows where it stands and what a refusal calls
    it. *)
type t

(** [read judge text] is what [judge] makes of the top level of [text], or why
    the text is refused: it is not TOML, or [judge] refused it.  The reason has
    no line where the whole text is at fault or is too tangled to find the
    place soon. *)
val read : (t -> 'a) -> string -> ('a, string) result

(** {1 Refusals}

    They end the [read] they are raised in. *)

(** [refuse table format] refuses [table], which the text calls by its header
    first.  The top level has no header and no line. *)
val refuse : t -> ('a, unit, string, 'b) format4 -> 'a

(** [refuse_key table key format] refuses the value of [key], or the key; the
    text follows the key's name at once. *)
val refuse_key : t -> string -> ('a, unit, string, 'b) format4 -> 'a

(** [shown text] is [text] as a refusal shows it. *)
val shown : string -> string

(** {1 Keys} *)

(** The keys of a table, as they are spelled. *)
val keys : t -> string list

val states : t -> string -> bool

(** [takes_only table keys ~file ~idle] refuses a key outside [keys], which
    [file], such as "a manifest", does not have; one of [idle], which the
    format has and nothing in this smlmc acts on, is refused as that. *)
val takes_only : t -> string list -> file:string -> idle:string list -> unit

(** {1 Values}

    Each refuses the key that the table lacks and a value of another type. *)

val text : t -> string -> string
val number : t -> string -> int
val flag : t -> string -> bool
val between : t -> string -> least:int -> most:int -> int

(** An array of strings. *)
val texts : t -> string -> string list

(** [table t key ~header] and [tables t key ~header] are the table and the
    array of tables at [key], which a refusal calls [header]; [None] where the
    value is no such thing. *)
val table : t -> string -> header:string -> t option

val tables : t -> string -> header:string -> t list option
