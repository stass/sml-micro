(** Verifier: smlm-verify, the verifier as a host tool, run on an app's image,
    and its answer read back.  Its interface: [smlm-verify app IMAGE]
    exits 0 with ["admitted"], 1 with one line ["refused: RULE[, function
    F][, pc P]"], 2 with a diagnostic and no verdict
    (tools/smlm-verify/smlm-verify.c). *)

(** The verifier's answer.  Each text is printable ASCII on one line,
    without a newline. *)
type verdict =
  | Admitted
  | Refused of string
      (** what follows ["refused: "]: the rule, and the function and the
          PC where the rule names them *)
  | No_verdict of string
      (** why there is none: the tool could not be run, gave no verdict,
          or answered outside its interface *)

(** The tool's file name, ["smlm-verify"]. *)
val tool : string

(** [beside ~executable] is the path of the tool in the directory of the
    file [executable]: where a release puts it beside [smlmc],
    and where a checkout's build stages both. *)
val beside : executable:string -> string

(** [judge finished] is the verdict a finished run of the tool gives:
    exactly its interface's answers count; anything else, or any byte
    outside printable ASCII, is [No_verdict]. *)
val judge : Spawn.finished -> verdict

(** [run ~verifier ~kinds ~image] runs the tool at [verifier] on the file
    [image], with the file [kinds] as its table of kinds if there is one, bounded
    in output and time, and judges it. *)
val run : verifier:string -> kinds:string option -> image:string -> verdict
