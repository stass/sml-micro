(** Shape_entries: the shapes of a program, as Layout numbers and
    describes them (design 6, "Object layout", "Vectors"), as the entries
    of the shape section its writer takes (Shape_section), in the order of
    their IDs: a constructor's tag is its number, a bitmap shape's payload
    its slots and reference bitmap, a packed array's width its bytes per
    element, and a vector names the array it freezes by that array's
    shape ID. *)

val entries : Layout.shapes -> Shape_section.entry list
