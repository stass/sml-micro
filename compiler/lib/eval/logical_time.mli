(** Logical_time: the arithmetic of the engine's clock, as the evaluator runs it.

    A clock value, an instant and a due time are counts of ticks from 0 to
    [time_end], and every sum of them saturates there.  An engine runs nothing
    at [time_end], so a time that is [time_end] never comes. *)

type ticks = int

val time_end : ticks

(** [ticks ~hz microseconds] is a duration at [hz] ticks a second, from 1,000 to
    1,000,000,000, rounded up.  [microseconds] is from 0 to [2^64 - 1]. *)
val ticks : hz:int -> Exact.t -> ticks

(** [ticks] of the duration of a timer: at least one. *)
val period : hz:int -> Exact.t -> ticks

(** [after clock duration] is the time [duration] after [clock]. *)
val after : ticks -> ticks -> ticks

(** [of_word word] is the instant that a word from 0 to [2^64 - 1] stands for. *)
val of_word : Exact.t -> ticks

(** [late ~clock ~due ~period] serves a repeating timer that was due at [due], at
    or before [clock]: how many of its due times the clock has reached, and the
    first one later. *)
val late : clock:ticks -> due:ticks -> period:ticks -> int * ticks

(** [pending ~held ~more] counts the firings that one delivery stands for, once
    [more] join the [held] ones, saturating so that [missed] fits an [int] of the
    language. *)
val pending : held:int -> more:int -> int

(** The firings that a delivery of [count] of them reports beyond the first. *)
val missed : count:int -> int

(** What a receive with a deadline does: it takes the first record whatever the
    clock says, and gives up only where there is none. *)
type receive_by = Takes | Waits | Times_out

val receive_by : has_record:bool -> clock:ticks -> deadline:ticks -> receive_by
