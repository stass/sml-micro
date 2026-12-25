(** The container of an image:
    the one writer of the header and the directory, around the sections
    Code_sections and Shape_section write.  The layouts, the values of a version 1 header,
    the section kinds and the alignment are facts of spec/image, read
    through the generated Image module.  The runtime's container reader
    (runtime/src/container.h) is the independent decoder of what this
    writes. *)

(** What an image asks for a need that policy leaves open: the board's name of a
    device, 1 to 31 printable characters without a space; the value of each
    parameter of its kind, in the order of their names; and an end policy, one
    more than its place in the order of the names of its kind's. *)
type request = { device : string; values : int list; end_policy : int }

(** A device that a process is handed: the identification of its kind, the
    name of the field that has it, and the request that it carries, if any. *)
type need = { kind : string; name : string; request : request option }

(** A class's mailbox: the number of its message descriptor, the bytes of its
    ring, and the registration slots of each process, whose markers the ring
    has room for beside its messages. *)
type mailbox = { descriptor : int; bytes : int; registrations : int }

(** What follows an end of a class's processes, for a class that restarts:
    after a fault and after a return, at most [limit] restarts of a process
    slot in [window_ms] milliseconds of its time alive. *)
type restart = {
  on_fault : Image.fault_policy;
  on_exit : Image.exit_policy;
  limit : int;
  window_ms : int;
}

(** A process class as an image states it: the function ID of its entry, and
    the processes that start with the app, its slots, the memory its blocks lie
    in, and the bytes of the stack, the heap space and the scratch of each
    process. *)
type process_class = {
  entry : int;
  start : int;
  slots : int;
  memory : Image.process_memory;
  stack_bytes : int;
  heap_space_bytes : int;
  scratch_bytes : int;
  mailbox : mailbox option;
  restart : restart option;  (** [None] for a class whose processes stay ended *)
  needs : need list;  (** the devices its process is handed, in their order *)
}

(** [write ?debug sections shapes ~schemas ~constants ~message_limit ~classes] is the
    image holding them: the header of version 1, one directory record for each
    present kind in the order of their IDs, and the sections in that order,
    each at the first aligned offset after the one before it, with zero
    padding; the CRC-32 of the whole image with its CRC field zero.  The code
    section, the function table and the root-map table are [sections], the shape
    section [shapes], the schema section [schemas], the constant section
    [constants], and the quota section [message_limit], the most bytes a
    message of the app encodes to, then the table of [classes]; the
    optional debug section is [debug] (Debug_section.write), or is left out.
    The header counts [classes].

    The bytes depend on the arguments alone, so two builds of one program
    write one image.  Every value fits its field, since [sections] is
    within the bounds of Code_sections.write; [Invalid_argument] would be a
    bug here. *)
val write : ?debug:string -> Code_sections.t -> Shape_section.t ->
  schemas:Schema_section.t -> constants:string ->
  message_limit:int -> classes:process_class list -> string

(** [crc32 bytes] is the IEEE reflected CRC-32 of [bytes], the checksum of
    the header's CRC field. *)
val crc32 : string -> int
