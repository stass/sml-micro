(** Table_facts: message descriptors as the facts of [spec/codec]. *)

(** [app name ~limit descriptors] is an app of this message limit with these
    descriptors: each its codec table and figures, called [descriptor name
    number], and the shapes and singletons of the image that its tables
    name. *)
val app : string -> limit:int -> Descriptors.t -> string

(** The name of the descriptor of this number in the app so named. *)
val descriptor : string -> int -> string
