(** The declaration of a structure's kinds of device: the TOML text that says
    what operations a program has on a device of each, what a board states of
    one, and what a call costs.  The text is untrusted.

    At the top level, [structure] is the name of the structure whose types and
    functions the kinds are, and each [[kind.NAME]] table declares the kind
    [NAME] of it.  A kind has these keys:

    - [operations], at least one: a table for each, by its name;
    - [ends], at least one: the end policies a board chooses from;
    - [fields], each with its type: what a board states of one device; none by
      default, and none named [kind], [unit] or [end], which a board states of
      every device;
    - [identity], the fields that two devices of one unit never share; none by
      default.

    An operation has these:

    - [form]: ["call"], ["take"], whose callback reads bytes that the driver
      lends, or ["fill"], whose callback writes them;
    - [price], the fuel units of the driver's part, which a step pays beside
      its own price;
    - [arguments] and [results], the types of the scalars that cross, in order,
      none by default; a take or a fill states no results, its callback's value
      being what comes back;
    - [errors], a table with each case of the operation's error type and the
      types of the scalars it carries: none by default, for an operation that
      cannot fail.

    A type is one of [scalar]'s names, so nothing that is declared crosses as
    an address.  A name is at most [max_name_bytes] letters, digits and
    underscores from a letter on, and one that a program writes (the
    structure's, a kind's, an operation's, a case's) is no reserved word,
    operator or built-in constructor.  No two names of one list differ only in
    the case of their letters, and the operations of all the kinds of a
    structure are one list.  Every other key is refused by its name. *)

(** ["bool"], or an integer type by its sized name, ["i8"] to ["u64"]. *)
type scalar = Bool | Integer of Types.integer

type form = Call | Take | Fill

type error_case = { case : string; carries : scalar list }

type operation = {
  operation : string;
  form : form;
  arguments : scalar list;
  results : scalar list;
  errors : error_case list;
      (** in the order of their names: a case's place is its number *)
  price : int;
}

type t = {
  name : string;  (** with its structure's, as in [Pin.output] *)
  identification : string;
      (** the bytes by which an image names the kind and a firmware finds it: of
          the kind's name and its operations alone, whatever their order in the
          text *)
  operations : operation list;
      (** in the order of their names: an operation's place is its number *)
  ends : string list;  (** in the order of their names *)
  fields : (string * scalar) list;  (** in the order of their names *)
  identity : string list;  (** in the order of their names *)
}

type structure = {
  structure : string;
  kinds : t list;  (** in the order of their names *)
}

val max_name_bytes : int

(** [alike key items] is the first two of [items], in their order, to which
    [key] gives one text, if there are such. *)
val alike : ('a -> string) -> 'a list -> ('a * 'a) option

(** [folded name] is one text for the names that differ in the case of their
    letters alone. *)
val folded : string -> string

(** The words of the registers in which a call's arguments cross, and those of
    its answer: one of a status where the operation can fail, then the scalars
    of the result or of the error case. *)
val argument_words : operation -> int

val answer_words : operation -> int

(** [read text] is what [text] declares, or why it is refused, as
    [Toml_table.read] says it.  A text of more than [Toml_table.max_bytes] is
    the caller's to refuse. *)
val read : string -> (structure, string) result
