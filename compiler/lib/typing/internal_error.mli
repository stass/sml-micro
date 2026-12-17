(** The typing library's one internal-error funnel: a stop for a state that
    a correct implementation never reaches, which the command line reports
    as an internal error rather than as a diagnostic about the program. *)

exception Stop of { span : Span.t option; what : string }

(** [at span what] stops at the construct [span] covers. *)
val at : Span.t -> string -> 'a

(** [unlocated what] stops where no source construct is in reach; only for
    sites that a checked program never reaches. *)
val unlocated : string -> 'a
