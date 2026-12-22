(** The contents of string and character literals, and the names of source
    files: text of the source and of the command line or manifest that
    names it, which is untrusted input.  It may hold control characters,
    bidi overrides and invisible format characters, so it reaches output
    only escaped: these types are abstract, and their only conversions to
    text are [escaped], [escaped_character] and [escaped_path], whose
    results are printable ASCII.  Printing a literal or a path raw does not
    compile (the negative compile tests in compiler/test/negative).  A
    later stage that needs the contents as a value (a character's
    ordinal, a string's bytes for an image) gets a view named for that
    use, never a conversion to [string] or [char]. *)

(** The text of a string literal after escapes: valid UTF-8. *)
type t

(** [of_utf_8 bytes] is [bytes] as text, or [None] if they are not valid
    UTF-8. *)
val of_utf_8 : string -> t option

(** [escaped text] is [text] as the body of a string literal that reads
    back as [text]: printable ASCII stays itself, except that a double
    quote and a backslash are escaped with a backslash; every other byte
    becomes a decimal escape [\ddd].  The result is printable ASCII. *)
val escaped : t -> string

(** The character of a character literal: one 8-bit character, ordinal 0 to
    255.  It is abstract as [t] is: on its own the byte can be a control
    character, or a byte that is not UTF-8. *)
type character

val character : char -> character

(** [escaped_character c] is [c] as the body of a character literal that
    reads back as [c], escaped as [escaped] escapes a byte. *)
val escaped_character : character -> string

(** [compare a b] orders texts by their bytes: the view of a text that
    tells two string literals apart, as the match check (Match_check)
    does, without reading the text. *)
val compare : t -> t -> int

(** [length text] is the number of bytes of [text]: the work that
    comparing it takes, which build-time evaluation counts (Eval). *)
val length : t -> int

(** [byte text index] is the byte at [index] of [text], 0 to 255: the view
    of a text as numbers, from which a string value is made and a literal
    pattern is tested.  [Invalid_argument] outside the text. *)
val byte : t -> int -> int

(** [compare_character a b] orders characters by ordinal, the view the
    match check uses to tell character literals apart. *)
val compare_character : character -> character -> int

(** [ordinal c] is the character's ordinal, 0 to 255: the view of a
    character as a number, as [Char.ord] and the conversion to [u8] see
    it. *)
val ordinal : character -> int

(** [of_ordinal n] is the character with ordinal [n], if [n] is 0 to
    255. *)
val of_ordinal : int -> character option

(** The name of a source file, as the build was given it: a path from the
    command line or a manifest, or "basis/NAME" for a file of the Basis.
    It is kept as given, never made absolute, so a diagnostic names the
    same file on every machine.  Any bytes, UTF-8 or not. *)
type path

val path : string -> path

(** [escaped_path p] is [p] escaped as [escaped] escapes a byte: printable
    ASCII. *)
val escaped_path : path -> string

(** [equal_path a b] is true when [a] and [b] are the same bytes. *)
val equal_path : path -> path -> bool

(** A total order of paths, by their bytes. *)
val compare_path : path -> path -> int
