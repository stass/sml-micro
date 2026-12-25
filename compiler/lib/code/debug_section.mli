(** Debug_section: the writer of an image's debug section, which names the
    place in the source of every instruction.  No load reads it. *)

(** A construct of the source: the [file] it is in, by the name that the image
    gives it, and whose file that is; the [func] it is written in; its [line]
    and [column], from 1; and, for one of a copy that inlining made, the place
    [entered_at] of the call that the copy stands for.  The names are printable
    ASCII. *)
type place = {
  file : string;
  source : Image.debug_source;
  func : string;
  line : int;
  column : int;
  entered_at : place option;
}

(** [write places] is the section for a code section whose instructions have
    these [places], each with the PC of its instruction, in ascending order
    from PC 0.  Neighbors of one place share a run, and a place or a name is
    held once.
    @raise Invalid_argument for no instruction, or one out of order. *)
val write : (int * place) list -> string
