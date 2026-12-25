(** What an smlmc argument list asks for, and smlmc's answer. *)

(** What reading a file gave. *)
type input =
  | Contents of string
  | Too_large  (** the file holds more bytes than the limit asked for *)
  | Unreadable of string
      (** the system's reason, a fixed text that names no path *)

(** Which output a file is, named by [role_word] in a message in place of
    its path. *)
type role = Image | Code | Listing | Places | Kinds_table | Generated of string

(** [role_word role] is the usage's word for [role], IMAGE, CODE,
    LISTING or PLACES, or
    the name that smlmc gave a file it generated, no part of its path. *)
val role_word : role -> string

(** A file to write: which output it is, its path, as given, and its
    bytes. *)
type file = { role : role; path : string; contents : string }

(** What to write.  An image, and the files asked for beside it, are
    written, then the image is judged by the verifier (Verifier), and all
    are kept only if it admits it.  An image carries
    the path of the [source] it was compiled from, so that no output is
    written over it.  The files of smlmc kinds, with the declarations they were
    made from, are kept only if all are written. *)
type output =
  | Nothing
  | File of file
  | Image of {
      sources : string list;
      image : file;
      kinds : file option;
          (** the table of kinds that the verifier is handed, of an image with a
              device: written beside the image's partial file and never kept *)
      beside : file list;  (** the listing and the places of the project file *)
    }
  | Files of { sources : string list; files : file list }

(** The answer: what to write; text for standard output and standard
    error; the exit status.  Smlmc writes first; if that fails, or the
    verifier does not admit an image, it reports that in place of the
    rest. *)
type outcome = {
  status : int;
  stdout : string;
  stderr : string;
  output : output;
}

(** [run ~read args] answers the arguments that follow the program name.
    [read ~path ~limit] is the contents of the file at [path] when it holds
    at most [limit] bytes. *)
val run : read:(path:string -> limit:int -> input) -> string list -> outcome

(** [verifier_refused refusal] is the answer when the verifier refuses an
    image smlmc wrote, [refusal] being the text after "refused: ": an
    internal error, since a refusal of the compiler's own output is a
    defect of the compiler. *)
val verifier_refused : string -> outcome

(** The answer when two of SOURCE, FUNCTIONS, CODE, LISTING and PLACES are one
    file, or one is another's partial file, however they are spelled. *)
val outputs_overlap : outcome

(** The answer when a file that smlmc kinds writes, or its partial file, is one
    that it read. *)
val generated_overlap : outcome

(** [no_verdict reason] is the answer when the verifier gives no verdict
    on an image smlmc wrote, for [reason]: smlmc cannot carry out the
    build as asked. *)
val no_verdict : string -> outcome
