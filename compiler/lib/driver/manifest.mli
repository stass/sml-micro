(** An app manifest, the TOML text that states what the source cannot: which
    function a process of the app starts at, and how much memory the process
    has.  The text is untrusted.

    This reader takes one part of the manifest format, one [[process]]
    table with these keys, each required:

    - [name], what a refusal calls the class: ASCII letters, digits, [_] and
      [-];
    - [entry], the name of the entry function, structures before it joined by
      dots;
    - [start], the processes the app starts with, which must be 1;
    - [stack_bytes], [heap_space_bytes] and [scratch_bytes], each a whole
      number of words below 2^32, zero for [scratch_bytes] alone.

    No size has a default, and every other table and key is refused by its
    name, so nothing a manifest asks for is dropped in silence. *)

type t = {
  name : string;
  entry : Ast.long_name;
  stack_bytes : int;
  heap_space_bytes : int;
  scratch_bytes : int;
}

(** The most bytes of a manifest: a caller reads no more. *)
val max_bytes : int

(** [read text] is the manifest [text] spells, or why it is refused, one line
    of printable ASCII. *)
val read : string -> (t, string) result
