(** Crossing: which message types may travel from one app to another.  Two
    apps are compiled apart, and all they compare of a type is the type
    written out: its leaves, labels, datatypes and constructors.  So a type
    that says more to its own program than it shows there stays inside its
    app, though the app's own processes may send it (Sendable). *)

(** What a type holds that no message between apps does. *)
type part =
  | Address of string
      (** a value of this type, which names a process of its own app *)
  | Abstract of string
      (** a value of this abstract type: only its module makes one, and the
          other app is no part of that module *)
  | Sealed_datatype of string
      (** a value of this datatype, which an opaque signature shows with its
          constructors: what the signature leaves abstract in their payloads
          is not known here *)
  | Hidden_argument of { datatype : string; argument : string }
      (** a value of [datatype], none of whose constructors holds anything
          of the parameter that [argument] is given for *)

type error = { ty : Types.t; part : part; place : Sendable.step list }

(** [check message]: whether the type of [message] may cross, or the first part
    that keeps it in its app, in the order the type is written, a record's
    fields in label order, with the steps that lead there. *)
val check : Sendable.t -> (unit, error) result

(** [describe error] is the refusal as one line: the type, what it holds and
    where, and what to send instead. *)
val describe : error -> string
