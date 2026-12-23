(** App_messages: the messages an app sends.  Every message operation that the
    code its entries reach holds, applied, passed on or under another name,
    sends one closed type at each instance it stands in; each such type is
    checked (Sendable), and the types together are given their descriptors
    (Descriptors).  Code that no entry reaches is not checked. *)

type t

(** A message operation whose type no message has: the operation is at
    [error.span], and [path] leads from an entry to the instance it stands
    in; or the mailbox of an entry with such messages, at the entry's name. *)
type refusal = { error : Sendable.error; path : Mono.step list; met : Mono.met }

(** [check mono ~limit] is the messages of the program [mono] settled under the
    message limit of [limit] bytes, or a refusal for each operation and type
    that is refused, in the order the settling met them. *)
val check : Mono.t -> limit:int -> (t, refusal list) result

(** [describe refusal] is the refusal as one line, without its span. *)
val describe : refusal -> string

(** The descriptors of the messages that operations name, numbered by content.
    A mailbox that no operation uses adds none. *)
val descriptors : t -> Descriptors.t

(** [descriptor_at t place span ty]: the number of the descriptor of a message
    of type [ty], the type of the message of the operation at [span] in
    [place], as the text of the function has it.  An operation that the
    settling did not meet stops as an internal error. *)
val descriptor_at : t -> Mono.place -> Span.t -> Types.t -> int
