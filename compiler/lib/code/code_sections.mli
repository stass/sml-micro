(** The code section, the function table and the root-map table of an
    image, as the bytes the runtime's admission takes: the one writer of
    all three, since the other two hold PCs of the code section.  The
    function word's fields, the root-map key's fields, the size of an
    entry's words and every bound are read from the generated Image
    module, never written down here.  The container around them (header,
    directory, the other sections, CRC) is Container's. *)

(** The root map at [pc], counted in code units from its function's entry:
    the reference slots live on entry to the instruction there, in any
    order. *)
type root_map = { pc : int; slots : int list }

(** A function of the image: its code, the number of its last slot (its
    frame has that many slots plus one), and its root maps in ascending
    order of PC, at most one at a PC. *)
type func = { code : Code_units.t; last_slot : int; root_maps : root_map list }

(** The three sections' bytes, made only by [write], so that they are
    within its bounds wherever they are read (Container.write). *)
type t = private {
  function_table : string;
  code_section : string;
  root_map_table : string;
}

(** [entries functions] is the PC at which each function's code starts in
    the code section [write] makes of [functions], in their order: the
    running sum of the counts of units before it. *)
val entries : func list -> int list

(** [write functions] is the code section holding the code of [functions]
    one after another, the function table giving each, at its position in
    the list (its ID), the PC of its first unit and its last slot, and the
    root-map table holding each map of each function at its entry plus its
    PC, one entry for each window of slots the map names, so that its keys
    ascend strictly.  Because the entries are where the codes start, they
    tile the code section by construction.  An empty map writes no entry.

    [Error rule] names the rule of spec/image ("form_rule", tried in rank
    order) that the sections would break: [Code_section_size] when the
    codes hold more units than a code section, [Function_table_size] when
    there are more functions than a table holds, [Functions_do_not_tile]
    when a function has no code.

    @raise Invalid_argument when a last slot does not fit its field of the
    function word, or a function's root maps are not in ascending order of
    PC inside its code, or a map names a slot outside its frame: emission
    never makes such a function. *)
val write : func list -> (t, Image.form_rule) result
