(** An app manifest, the TOML text that states what the source cannot: which
    functions the processes of the app start at, how many there are, and how
    much memory each has.  The text is untrusted.

    This reader takes one part of the manifest format: the [app] table; the
    [[process]] tables, each a process class; and the [devices] table, which is
    judged against the program that is built (Device_table).  A file states what
    its author knows.  For every key left out there is a value here or, where it
    follows from the program, in the build, so the empty file is that of an app
    of one process that starts at [main]; a file without a [[process]] table has
    one class, all of its keys left out.  A stated value is never changed.

    [app] states [max_message_bytes], the most bytes a message of the app
    encodes to, from [Image.least_message_limit] to
    [Image.greatest_message_limit].  The figures of Budget are the defaults of
    it, of [start] and of the sizes.  The keys of a [[process]]:

    - [entry], the name of the entry function, structures before it joined by
      dots: [main];
    - [name], what a refusal calls the class and what the program calls its
      service, no other class's: a name that a program can give a value, by
      default the last word of [entry];
    - [start], the processes of the class that start with the app: 0 for a
      class whose processes are spawned;
    - [slots], the processes of the class that can exist at once, each with
      memory reserved for it: at least 1, and equal to [start] where that is
      not 0, which is its default; a class with [start] 0 states it;
    - [memory], where that memory lies: ["normal"], the default, or ["fast"];
    - [stack_bytes], [heap_space_bytes] and [scratch_bytes], each a whole
      number of words below 2^32, zero for [scratch_bytes] alone.  A stack left
      out follows from the calls and a heap left out is a share (Shared_heap),
      so both are absent here;
    - [mailbox_bytes], the size of the ring of each process, and
      [registrations], its registration slots, each with room for one marker in
      that ring.  Whether a class left without them has any follows from its
      messages.  They are in no image where the program uses no mailbox of the
      class; over the app, the most registrations stated in a class times the
      process slots are at most 2^32;
    - [on_fault], what follows a fault of a process: ["restart"],
      ["restart-app"] or ["stop"], the default and the one a class with [start]
      0 may state;
    - [on_exit], what follows a return: ["stop"], the default, or ["restart"],
      which a class with [start] 0 may not state;
    - [restart_limit], from 1 to 16, and [restart_window_ms], from 1 to
      2^32 - 1, stated together: at most so many restarts of a process slot in
      so long of its time alive.  A class that restarts states them.  A class
      that does not may state them beside [on_fault], and then they mean
      nothing.

    Every other table and key is refused by its name, so nothing a manifest
    asks for is dropped in silence: the refusal tells a key of the format that
    nothing here acts on from one that no manifest has. *)

type process_class = {
  name : string;
  entry : Ast.long_name;
  start : int;
  slots : int;
  memory : Image.process_memory;
  stack_bytes : int option;
      (** where the table states it; one left out follows from the program's calls *)
  heap_space_bytes : int option;
  scratch_bytes : int;
  mailbox_bytes : int option;
      (** of the ring of each process, where the table states it; the least it may
          follows from its messages, as does the value of one left out *)
  registrations : int option;  (** where the table states it *)
  restart : Container.restart option;  (** [None] for a class that restarts nothing *)
  table : Toml_table.t;
      (** the class's own, which tells a value stated from one left out and gives a
          refusal its place *)
}

type t = {
  max_message_bytes : int;
      (** the app's message limit, under which the figures of its messages are
          derived *)
  classes : process_class list;  (** in the order the manifest lists them *)
  devices : Device_table.t;
  app : Toml_table.t;  (** the [app] table *)
}

(** What a program built with no project file is built with: that of an empty
    file, but for a refusal that follows from what it leaves out, which says that
    the build has no project file. *)
val none : t

(** [read ~path text] is the manifest that [text], the file at [path], spells,
    or why it is refused, as [Toml_table.read] says it.  A text of more than
    [Toml_table.max_bytes] is the caller's to refuse. *)
val read : path:string -> string -> (t, string) result
