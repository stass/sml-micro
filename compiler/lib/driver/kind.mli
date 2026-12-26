(** The declaration of a structure's kinds of device: the TOML text that says
    what operations a program has on a device of each, what a project file states
    of one, and what a call costs.  The text is untrusted.

    At the top level, [structure] is the name of the structure whose types and
    functions the kinds are, and each [[kind.NAME]] table declares the kind
    [NAME] of it.  [basis], [false] by default, says that the structure is the
    Basis's own, so that a program has only what the Basis declares in its place;
    a kind of the release alone may say so.  A kind has these keys:

    - [operations], at least one: a table for each, by its name;
    - [ends], at least one: the end policies that a device may have;
    - [default_end], the one of them that a device has where its line of the
      project file states none;
    - [parameters], a table for each, by its name: what that line states of a
      device; none by default, and none named [at] or [end], keys that it has
      for every device;
    - [identity], the parameters that two devices of one unit never share; none
      by default;
    - [setting], whether a need of the kind may be a setting, a device that an
      app configures and that no process holds; [false] by default.

    A parameter has a [type], a scalar that one word holds, whose integers go
    from [least] to [greatest], the type's own by default, or in its place
    [words], a closed list of at least one name.  With a [default] a line may
    leave it out: [true] or [false], an integer that it admits, or a word of its
    list.  The type ["bytes"] is a string of [least] to [greatest] bytes, both of
    which are stated, and has no default.

    An operation has these:

    - [form]: ["call"]; ["take"], whose callback reads bytes that the driver
      lends and which its close takes whole; ["take_prefix"], whose callback
      says how many of them it takes; or ["fill"], whose callback writes them;
    - [price], the fuel units of the driver's part, which a step pays beside
      its own price;
    - [arguments] and [results], the types of the scalars that cross, in order,
      none by default; a take or a fill states no results, its callback's value
      being what comes back;
    - [errors], a table with each case of the operation's error type and the
      types of the scalars it carries: none by default, for an operation that
      cannot fail.  The other forms than a call state at least one, and a fill
      none named [Callback], the case that every fill has.

    A type is one of [scalar]'s names, so nothing that is declared crosses as
    an address.  A name is at most [max_name_bytes] letters, digits and
    underscores from a letter on, and one that a program writes (the
    structure's, a kind's, an operation's, a case's) is no reserved word,
    operator or built-in constructor.  No two names of one list differ only in
    the case of their letters, and the operations of all the kinds of a
    structure are one list.  Every other key is refused by its name. *)

include module type of struct
  include Device_kind
end

val max_name_bytes : int

(** How a declaration spells a type and a form. *)
val scalar_name : scalar -> string

val form_name : form -> string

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

(** The keys that a device's line of a project file has beside its parameters,
    none of which has the name of one: that of the board's name for the device, and
    that of its end policy. *)
val name_key : string

val end_key : string

(** [value_at table key values] is the number of the value at [key], one that
    [values] admits: an integer, 0 or 1 for a flag, or the place of a word.  A
    string of bytes is refused, since it is no number. *)
val value_at : Toml_table.t -> string -> values -> int

(** [read ~path text] is what [text], the file at [path], declares, or why it is
    refused, as [Toml_table.read] says it.  A text of more than
    [Toml_table.max_bytes] is the caller's to refuse. *)
val read : path:string -> string -> (structure, string) result
