(** The container of an image (design section 10, "Container version 1"):
    the one writer of the header and the directory, around the sections
    Code_sections and Shape_section write.  The layouts, the values of a version 1 header,
    the section kinds and the alignment are facts of spec/image, read
    through the generated Image module.  The runtime's container reader
    (runtime/src/container.h) is the independent decoder of what this
    writes. *)

(** [write sections shapes] is the image holding [sections] and [shapes]: the header of
    version 1, one directory record for each required kind in the order of
    their IDs, and the sections in that order, each at the first aligned
    offset after the one before it, with zero padding; the CRC-32 of the
    whole image with its CRC field zero.  The code section, the function
    table and the root-map table are [sections], the shape section [shapes], the constant section [constants]; every other required section is an empty table,
    and the optional debug section is left out.  The header names no
    process class: the quota section that lists them is empty.

    The bytes depend on [sections] and [shapes] alone, so two builds of one program
    write one image.  Every value fits its field, since [sections] is
    within the bounds of Code_sections.write; [Invalid_argument] would be a
    bug here. *)
val write : Code_sections.t -> Shape_section.t -> constants:string -> string

(** [crc32 bytes] is the IEEE reflected CRC-32 of [bytes], the checksum of
    the header's CRC field. *)
val crc32 : string -> int
