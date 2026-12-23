(** Jobs: a check divided into jobs, each run by a worker process of its
    own, several at a time, whose reports come together in a fixed order. *)

(** [map_at_once ~at_once f inputs] is [f] of each of [inputs], in order, on
    [at_once] threads, at least one, each taking the next input not taken
    yet: for an [f] that waits for a process.  What [f] raises is raised here, once every
    thread has ended. *)
val map_at_once : at_once:int -> ('a -> 'b) -> 'a list -> 'b list

(** [default_workers ~cores] is how many workers run at a time on a host of
    [cores] unless told otherwise: a quarter of the cores, since a gate runs
    several checks at once, at least one and at most eight. *)
val default_workers : cores:int -> int

(** What a worker reports: the text it wrote, and its named counts. *)
type report = { text : string; tallies : (string * int) list }

(** [closing ~name tallies] ends the output of the worker that ran the job
    [name] to its end, and nothing else may write it. *)
val closing : name:string -> (string * int) list -> string

(** [read ~name finished] is the report of the worker that ran the job
    [name], or why it is none, with what the worker wrote: it did not start,
    a signal or its deadline ended it, it exited with another status than 0,
    or its output does not end as [closing ~name] writes it. *)
val read :
  name:string ->
  (Spawn.finished, string) result ->
  (report, string * string) result

(** [sum reports] is every count of [reports], those of one name added up, in
    the order of the names. *)
val sum : report list -> (string * int) list
