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
      number of words below 2^32, zero for [scratch_bytes] alone;
    - [on_fault], what follows a fault of a process: ["restart"],
      ["restart-app"] or ["stop"], the one a class with [start] 0 may state.

    These have a default:

    - [slots], the processes of the class that can exist at once, each with
      memory reserved for it: at least 1, and equal to [start] where that is
      not 0, which is its default;
    - [memory], where that memory lies: ["normal"], the default, or ["fast"];
    - [registrations], the registration slots of each process, each with
      room for one marker in the ring of the mailbox.  [None] is a class that
      does not state them, which has none; a build refuses it where the program
      registers a message of the class's type.  They are like the ring in no image where the program uses no mailbox of the class: over
      the app, its most in a class times the process slots are at most 2^32;
    - [on_exit], what follows a return: ["stop"], the default, or ["restart"],
      which a class with [start] 0 may not state;
    - [restart_limit], from 1 to 16, and [restart_window_ms], from 1 to
      2^32 - 1, stated together: at most so many restarts of a process slot in
      so long of its time alive.  A class that restarts states them; those of
      a class that does not are judged and mean nothing.

    Neither a size nor the message limit has a default, and every other table
    and key is refused by its name, so nothing a manifest asks for is dropped
    in silence: the refusal tells a key of the format that nothing here acts on
    from one that no manifest has. *)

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
  registrations : int option;
  restart : Container.restart option;  (** [None] for a class that restarts nothing *)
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
    of printable ASCII, which opens with the line of the table at fault,
    or the one where the value of the key at fault ends, unless the manifest
    has neither or its text is too tangled to find it soon. *)
val read : string -> (t, string) result
