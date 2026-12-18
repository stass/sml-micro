(** The code section and the function table of an image (design section
    10, "Container version 1"), as the bytes the runtime's admission takes
    (runtime/src/admission.h, [smlm_sections_t]): the one writer of both.
    The function word's fields and every bound are facts of spec/image,
    read through the generated Image module.  The container around them
    (header, directory, the other sections, CRC) is Container's. *)

(** A function of the image: its code, and the number of its last slot (its
    frame has that many slots plus one). *)
type func = { code : Code_units.t; last_slot : int }

(** The two sections' bytes, made only by [write], so that they are
    within its bounds wherever they are read (Container.write). *)
type t = private { function_table : string; code_section : string }

(** [entries functions] is the PC at which each function's code starts in
    the code section [write] makes of [functions], in their order: the
    running sum of the counts of units before it. *)
val entries : func list -> int list

(** [write functions] is the code section holding the code of [functions]
    one after another, and the function table giving each, at its position
    in the list (its ID), the PC of its first unit and its last slot.
    Because the entries are where the codes start, they tile the code
    section by construction.

    [Error rule] names the rule of spec/image ("form_rule", tried in rank
    order) that the sections would break: [Code_section_size] when the
    codes hold more units than a code section, [Function_table_size] when
    there are more functions than a table holds, [Functions_do_not_tile]
    when a function has no code.

    @raise Invalid_argument when a last slot does not fit its field of the
    function word: slot assignment never makes such a frame. *)
val write : func list -> (t, Image.form_rule) result
