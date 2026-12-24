(** Kinds_c: the C that a firmware compiles for its kinds of device.

    A declaration's text is untrusted, and of it only names and integers reach
    the C.  A name is a part of a name composed here, [smlm_kinds_] or
    [SMLM_KINDS_], a word for what is named, and the parts, joined by [_] with
    each [_] inside a part written twice: a part begins with a letter, so no two
    lists of parts compose alike, and none meets a name that is written here
    whole.  The C is plain, C99 and later: a firmware's own toolchain compiles
    it, if it tells names of any length apart, as gcc and clang do; C promises
    only the first 63 characters, and 31 of an external name. *)

type file = { name : string; contents : string }

(** [files structures] is, for the kinds of [structures], which [Kinds] judged
    together,

    - [smlm_kind_STRUCTURE_KIND.h], a header for each: the numbers of its
      operations, errors, end policies, parameters and words, the range of each
      parameter, and the type of the table that a driver fills;
    - [smlm_kinds.h] and [smlm_kinds.c], the table of kinds;
    - [smlm_kinds_fake.h] and [smlm_kinds_fake.c], such a table for each kind,
      whose functions are those of the fake driver;
    - [smlm_kinds.table], [verifier_table] of the kinds.

    It is the same whatever the order of [structures]. *)
val files : Kind.structure list -> file list

(** The kinds of [structures], in the order of their names. *)
val by_name : Kind.structure list -> Kind.t list

(** The table of the kinds for the program that verifies an image, in the layout
    of the image format's specification. *)
val verifier_table : Kind.t list -> string
