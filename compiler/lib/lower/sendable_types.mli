(** Sendable_types: the answers of the sendable check (Sendable). *)

(** One step into a type, towards a part of it. *)
type step =
  | Component of int  (** of a tuple, from 1 *)
  | Field of Types.label
  | Payload of string  (** of the constructor so named *)
  | Element  (** of a vector *)

(** What a type holds that no message does. *)
type part =
  | Function
  | Ref
  | Array
  | Bits
  | Mailbox  (** the mailbox of the process that has it *)
  | Device  (** a device that a process holds *)
  | Region  (** the name of a region *)
  | Runtime_value of string
      (** a value of this type, which has no constructor: only the runtime
          makes one, such as a writer *)
  | Recursive of string  (** this datatype, inside a value of itself *)
  | Object_in_vector
      (** an object in a vector's element: a message's objects would grow
          in number with the vector's length *)
  | Empty_element
      (** a vector's element that takes no byte in a message, such as [()], so
          that the vector says nothing but its length *)
  | Too_wide_element of int
      (** a vector's element of this many words, more than
          [Codec.table_slots] *)
  | Too_many_nodes
      (** the node past [Codec.form_nodes], or a type of more nodes than
          [Mono.max_nodes] *)
  | Too_many_levels  (** a node below level [Codec.form_levels] *)

(** Why no message has a type: it holds such a part, at [place], the steps
    from the type to the part; or a figure of the type is past its bound.
    A figure that depends on the constructors a value is built with comes
    with [by], those of the value that reaches it that hold its objects,
    outermost first, without the one constructor of a datatype kept in
    place, which is no choice. *)
type refusal =
  | Holds of { part : part; place : step list }
  | Too_many_slots of int  (** more than [Codec.sendable_slots] *)
  | Too_many_objects of { objects : int; by : string list }
      (** more than [Codec.decoded_objects] *)
  | Too_many_words of { words : int; limit : int; by : string list }
      (** more than [Codec.table_slots], within the message limit [limit] *)
  | Beyond_limit of { smallest : int; limit : int }
      (** no value encodes within the message limit [limit] *)

(** The refusal of a message of type [ty] by the construct at [span], where
    it is reported. *)
type error = { ty : Types.t; span : Span.t; refusal : refusal }

(** What a message of a sendable type takes, the figures of its descriptor:
    the slots of its value; the most objects one decode creates; the most
    words of them, headers included, that a message within the message limit
    decodes to; and the fewest and the most bytes a value encodes to, the
    most among the values that decode to at most [Codec.table_slots] words,
    whatever the message limit. *)
type figures = {
  slots : int;
  objects : int;
  words : int;
  smallest : int;
  largest : int;
}
