(** An app manifest, the TOML text that states what the source cannot: which
    functions the processes of the app start at, how many there are, and how
    much memory each has.  The text is untrusted.

    This reader takes one part of the manifest format, the [app] table and the
    [[process]] tables, at least one, each a process class.  [app] states
    [max_message_bytes], the most bytes a message of the app encodes to, from
    [Image.least_message_limit] to [Image.greatest_message_limit].  These keys
    of a [[process]] are required:

    - [name], what a refusal calls the class and what the program calls its
      service, no other class's: a name that a program can
      give a value;
    - [entry], the name of the entry function, structures before it joined by
      dots;
    - [start], the processes of the class that start with the app: 0 for a
      class whose processes are spawned;
    - [stack_bytes], [heap_space_bytes] and [scratch_bytes], each a whole
      number of words below 2^32, zero for [scratch_bytes] alone.

    These have a default:

    - [slots], the processes of the class that can exist at once, each with
      memory reserved for it: at least 1, and equal to [start] where that is
      not 0, which is its default;
    - [memory], where that memory lies: ["normal"], the default, or ["fast"].

    Neither a size nor the message limit has a default, and every other table
    and key is refused by its name, so nothing a manifest asks for is dropped in silence. *)

type process_class = {
  name : string;
  entry : Ast.long_name;
  start : int;
  slots : int;
  memory : Image.process_memory;
  stack_bytes : int;
  heap_space_bytes : int;
  scratch_bytes : int;
  mailbox_bytes : int option;
      (** of the ring of each process, where the table states it; whether a
          class must, and the least it may, follow from its messages *)
}

type t = {
  max_message_bytes : int;
  classes : process_class list;  (** in the order the manifest lists them *)
}

(** The app's message limit, under which its image is made and the figures of
    its messages are derived: the manifest's, or 64 bytes for a program
    compiled without a manifest. *)
val message_limit : t option -> int

(** The most bytes of a manifest: a caller reads no more. *)
val max_bytes : int

(** [read text] is the manifest [text] spells, or why it is refused, one line
    of printable ASCII, which numbers the table at fault where there are several. *)
val read : string -> (t, string) result
