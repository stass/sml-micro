(* The writer of the code section and the function table.

   The functions' entries are the running sum of their counts of units, so
   the first is 0, each is above the one before it when every function has
   a unit, and the last is below the count of units: the tiling of design
   section 10 holds by construction, and [write] checks only what a list of
   functions could still break, each bound by the rule that states it. *)

type func = { code : Code_units.t; last_slot : int }
type t = { function_table : string; code_section : string }

(* [value] placed in [field] of the function word, or the one argument
   error a caller can cause: a value the field cannot hold. *)
let placed field value =
  let info = Image.word_field_info field in
  if value < 0 || value >= 1 lsl info.width then
    invalid_arg
      (Printf.sprintf "Code_sections.write: %s %d does not fit the function word"
         info.name value);
  value lsl info.shift

(* The function table: one word for each function, its entry and its last
   slot, in the order of the list, each word least significant byte first
   as every multibyte integer of the format is. *)
let entries functions =
  List.rev
    (snd
       (List.fold_left
          (fun (entry, entries) { code; _ } ->
            (entry + Code_units.count code, entry :: entries))
          (0, []) functions))

let function_table functions =
  let word_bytes = (Image.word_info Image_types.Word_function).bytes in
  let table = Buffer.create (word_bytes * List.length functions) in
  let add entry { last_slot; _ } =
    let word =
      placed Image_types.Entry entry
      lor placed Image_types.Last_slot last_slot
    in
    for i = 0 to word_bytes - 1 do
      Buffer.add_uint8 table ((word lsr (8 * i)) land 0xFF)
    done
  in
  List.iter2 add (entries functions) functions;
  Buffer.contents table

let code_section functions =
  String.concat "" (List.map (fun { code; _ } -> Code_units.to_string code) functions)

let units functions =
  List.fold_left (fun sum { code; _ } -> sum + Code_units.count code) 0 functions

let write functions : (t, Image.form_rule) result =
  if units functions > Image.max_code_units then Error Code_section_size
  else if List.length functions > Image.max_functions then
    Error Function_table_size
  else if List.exists (fun { code; _ } -> Code_units.count code = 0) functions
  then Error Functions_do_not_tile
  else
    Ok
      { function_table = function_table functions;
        code_section = code_section functions }
