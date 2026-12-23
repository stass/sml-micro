(** Message_codec: a message as the bytes that carry it from one process to
    another, by the type of the receiver's mailbox.  A mailbox of the
    evaluator holds such bytes and never a value, so no process can reach an
    object of another: what a receive gives is built from the bytes alone.

    The wire form is [spec/codec]'s.  This module follows the type as the
    program declares it, not the codec table that the compiler makes of it
    (Codec_table), so that a wrong table shows as other bytes than these.

    Every type here is one that the check of an app's messages accepts
    (Sendable).  A value it refuses, a ref, an array, a function, a mailbox,
    a region or a [bits], has no bytes: meeting one stops as an internal
    error, never with a value that two processes share. *)

(** What the types of a program's messages refer to: the payloads of the
    datatypes it declares, and the numbers of its app's services. *)
type t

(** [of_program typed ~services] is for the messages of [typed], in an app
    whose services are those of the classes [services], numbered from 0. *)
val of_program : Typed_tree.program -> services:string list -> t

(** [encode t ty value] is the bytes of [value], a value of the type [ty]. *)
val encode : t -> Types.t -> Value.t -> string

(** How a decode makes the objects of a message: a constructed value of a
    constructor and its payload, the stamp of a vector, and the region or the
    heap that holds the byte strings and the vectors. *)
type builder = {
  construct : Constructor.t -> Value.t option -> Value.t;
  stamp : unit -> int;
  home : Value.origin;
}

(** [decode t builder ty bytes] is the value of the type [ty] whose bytes
    [encode] gave.  Its objects are new ones, each made by [builder]. *)
val decode : t -> builder -> Types.t -> string -> Value.t
