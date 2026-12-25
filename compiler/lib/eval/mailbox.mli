(** Mailbox: the ring and the registration slots of one process, as values.

    The ring holds its records in arrival order: a peer's message, or the marker
    of a registration slot whose timer fired, whose reply target was answered or
    whose device signaled.
    A slot has one marker at most, and the marker of a registration that ended
    stays, dead, until a receive meets it or a later registration of the slot
    fires in its place.  A mailbox has no limit of its own: that a peer's message
    finds no room is the caller's to say, and a marker always has room. *)

type t

(** An empty mailbox and [registrations] free slots, from 0 to 65,535. *)
val empty : registrations:int -> t

(** A word that names one registration of this process.  A slot's next token is
    another word, until 32 bits come round. *)
type token = int

val send : t -> string -> t

(** [register mailbox ~due ~period bytes] takes the lowest free slot for a timer
    first due at [due] that delivers [bytes], and again after each [period], if
    it has one.  [None] where no slot is free. *)
val register :
  t -> due:Logical_time.ticks -> period:Logical_time.ticks option -> string -> (token * t) option

val has_free_slot : t -> bool

(** A reply target of this process: its registration slot, and which of the
    targets that the process opened it is, from 1. *)
type target = { slot : int; serial : int }

(** Opens a reply target in the lowest free slot.  [None] where no slot is free. *)
val expect : t -> (target * token * t) option

(** [answer mailbox target bytes] gives [target] its one answer.  [None] where it
    no longer waits: it was answered, canceled or closed. *)
val answer : t -> target -> string -> t option

(** Ends the reply target that [token] names, if it still waits.  A token of
    another registration, or of none, changes nothing. *)
val close : t -> token -> t

(** Ends the registration that [token] names, with the firings or the answer that
    no delivery has taken.  A token of none changes nothing. *)
val cancel : t -> token -> t

(** [serve mailbox ~clock token] serves the timer of [token] at [clock]: how many
    times it fires, once for each due time that the clock has reached.  [None]
    where the token names no timer that is due. *)
val serve : t -> clock:Logical_time.ticks -> token -> (int * t) option

(** [watch mailbox ~device bytes] sets the watch of the process's device [device],
    which delivers [bytes] now and after each signal, in the slot of the watch that
    the device has, which ends, or in the lowest free one.  [None] where the
    device has no watch and no slot is free. *)
val watch : t -> device:int -> string -> (token * t) option

(** A signal of [device], and the token of the watch that it fires.  [None] where
    the device has no watch. *)
val signal : t -> device:int -> (token * t) option

(** The earliest time at which a timer is due, if one ever is. *)
val first_due : t -> Logical_time.ticks option

(** The timers due at [clock], by slot. *)
val due : t -> clock:Logical_time.ticks -> token list

type item =
  | Message of string
  | Firing of { token : token; missed : int; bytes : string }
      (** [missed] is the firings it stands for beyond the first *)
  | Answer of { token : token; bytes : string }  (** that of a reply target *)
  | Signal of { token : token; bytes : string }  (** that of a device's watch *)

(** What a receive meets at the head of the ring, and the mailbox without it.
    Taking an answer or the firing of a timer that fires once ends its
    registration.  A dead
    marker is a step of its own, since until it is removed a later firing of its
    slot takes its place. *)
type head =
  | Empty
  | Dead_marker of t
  | Item of item * t

val head : t -> head

(** [describe mailbox] is the ring's records in order, [M] and the slot for a
    marker, and then each slot: [free], [waits], or the firings it holds, of
    which an answer is one. *)
val describe : t -> string

(** The token that the slot [slot] gives after [token], or first after [slot]
    itself, in a class of [registrations] slots and a word of [bits] bits. *)
val next_token : registrations:int -> bits:int -> token -> token
