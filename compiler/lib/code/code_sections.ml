(* The writer of the code section, the function table and the root-map
   table.

   The functions' entries are the running sum of their counts of bytes, so
   the first is 0, each is above the one before it when every function has
   a byte, and the last is below the count of bytes: the tiling admission
   requires holds by construction, and [write] checks only what a list of
   functions could still break, each bound by the rule that states it.

   The root-map keys ascend by the same construction.  A map's PC is its
   function's entry plus a PC inside that function's code, so the maps of
   one function lie below the next function's entry; within a function the
   maps ascend by PC, and the windows of one map ascend.  A key holds the
   PC above the window, so the keys ascend strictly through the whole
   table once each function's maps are inside its code and in ascending
   order of PC, which is what [write] checks of them. *)

type root_map = { pc : int; slots : int list }
type func = { code : string; last_slot : int; root_maps : root_map list }

type t = {
  function_table : string;
  code_section : string;
  root_map_table : string;
}

(* [value] placed in [field] of its word, or the one argument error a
   caller can cause: a value the field cannot hold.  [word] names the word
   in the message. *)
let placed ~word field value =
  let info = Image.word_field_info field in
  if value < 0 || value >= 1 lsl info.width then
    invalid_arg
      (Printf.sprintf "Code_sections.write: %s %d does not fit %s" info.name value word);
  value lsl info.shift

(* [value] as [bytes] bytes, least significant byte first, as every
   multibyte integer of the format is. *)
let add_word buffer ~bytes value =
  for i = 0 to bytes - 1 do
    Buffer.add_uint8 buffer ((value lsr (8 * i)) land 0xFF)
  done

(* The function table: one word for each function, its entry and its last
   slot, in the order of the list. *)
let entries functions =
  List.rev
    (snd
       (List.fold_left
          (fun (entry, entries) { code; _ } ->
            (entry + String.length code, entry :: entries))
          (0, []) functions))

let function_table functions =
  let word_bytes = (Image.word_info Image_types.Word_function).bytes in
  let table = Buffer.create (word_bytes * List.length functions) in
  let placed = placed ~word:"the function word" in
  let add entry { last_slot; _ } =
    add_word table ~bytes:word_bytes
      (placed Image_types.Entry entry lor placed Image_types.Last_slot last_slot)
  in
  List.iter2 add (entries functions) functions;
  Buffer.contents table

let bitmap_of_window slots window =
  List.fold_left
    (fun bitmap slot ->
      if slot / Image.bitmap_word_bits = window then
        bitmap lor (1 lsl (slot mod Image.bitmap_word_bits))
      else bitmap)
    0 slots

(* The root-map table: for each function in order, each of its maps at
   its entry plus its PC, as one entry for each window holding a slot of
   the map, in ascending order of window: the key, the PC above the
   window, then the bitmap word whose bit j marks slot window *
   bitmap_word_bits + j.  A window its key field cannot hold is an
   argument error of [placed].  An empty map writes no entry, and no entry
   is what a PC with no map reads as. *)
let map_entries table ~entry { code; last_slot; root_maps } =
  let key_bytes = (Image.word_info Image_types.Word_root_map_key).bytes in
  let bitmap_bytes = Image.bitmap_word_bits / 8 in
  let placed = placed ~word:"the root-map key" in
  let add_map after { pc; slots } =
    if pc <= after || pc >= String.length code then
      invalid_arg
        (Printf.sprintf
           "Code_sections.write: a root map at PC %d is not above the one before it and \
            inside its function's code"
           pc);
    if List.exists (fun slot -> slot < 0 || slot > last_slot) slots then
      invalid_arg
        (Printf.sprintf "Code_sections.write: the root map at PC %d names a slot outside its frame"
           pc);
    List.iter
      (fun window ->
        add_word table ~bytes:key_bytes
          (placed Image_types.Map_pc (entry + pc) lor placed Image_types.Map_window window);
        add_word table ~bytes:bitmap_bytes (bitmap_of_window slots window))
      (List.sort_uniq Int.compare
         (List.map (fun slot -> slot / Image.bitmap_word_bits) slots));
    pc
  in
  ignore (List.fold_left add_map (-1) root_maps)

let root_map_table functions =
  let table = Buffer.create 64 in
  List.iter2 (fun entry func -> map_entries table ~entry func) (entries functions) functions;
  Buffer.contents table

let code_section functions =
  String.concat "" (List.map (fun { code; _ } -> code) functions)

let code_bytes functions =
  List.fold_left (fun sum { code; _ } -> sum + String.length code) 0 functions

let write functions : (t, Image.form_rule) result =
  if code_bytes functions > Image.max_code_bytes then Error Code_section_size
  else if List.length functions > Image.max_functions then
    Error Function_table_size
  else if List.exists (fun { code; _ } -> String.equal code "") functions
  then Error Functions_do_not_tile
  else
    Ok
      {
        function_table = function_table functions;
        code_section = code_section functions;
        root_map_table = root_map_table functions;
      }

let describe functions rule =
  let name = (Image.form_rule_info rule).name in
  if rule = Image_types.Code_section_size then
    Printf.sprintf
      "%s: the program's code is %d bytes, and a code section holds at most %d"
      name (code_bytes functions) Image.max_code_bytes
  else name ^ ": the program's code does not fit an image"
