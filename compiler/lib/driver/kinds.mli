(** The kinds of device that a build knows: those of a release, which smlmc
    carries as it carries the Basis, and those that a product declares in
    files of its own (Kind). *)

(** The structures of the release's kinds. *)
val release : unit -> Kind.structure list

(** The most files of a product's kinds that one build takes. *)
val max_files : int

(** [with_product files] is the release's structures and those that [files],
    each a path and its text, declare, in the order of their names, whatever
    the order of the files; or why they are refused, in one line of printable
    ASCII.  A file is refused, by its path, for what [Kind.read] refuses, and
    where it declares a structure whose name the Basis, the release or another
    file has but for the case of letters.  So is one that says that its structure
    is the Basis's own.  Two kinds of one identification are refused by their
    names. *)
val with_product :
  (string * string) list -> (Kind.structure list, string) result

(** [same_identification structures] is two kinds that one identification
    names, if there are such. *)
val same_identification : Kind.structure list -> (Kind.t * Kind.t) option
