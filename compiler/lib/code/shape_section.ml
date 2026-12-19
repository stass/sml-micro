(* The writer of the shape section.

   Data flow: the bitmaps are placed first ([placed_bitmaps]), each new
   one after the words already placed and each repeated one at the index
   of its first, then every entry's two words are packed field by field
   from spec/image's word fields, and the section is the head, the
   entries in order and the bitmap words.
   What the writer guarantees: the layout of spec/image's shape section, every
   field a kind does not use zero (each kind carries only the fields it
   uses), a payload of no slot at bitmap index 0, and the count within
   the table's bound, the one rule it refuses.  What its caller (Layout,
   through Shape_entries) guarantees: the bounds of slots, a vector's
   link naming an array.  A field outside its width, or a bitmap that is
   not one word for each bitmap word's bits of slots, is an argument
   error. *)

type payload = { slots : int; bitmap : int list }
type packed_width = One_byte | Two_bytes

type entry =
  | Constructor of { tag : int; payload : payload }
  | Cell of payload
  | Packed_array of packed_width
  | Run_array of payload
  | Vector of { array : int }
  | Closure of { function_id : int; payload : payload }

type t = string

(* spec/image's width field: the bytes of one packed element. *)
let width_bytes = function One_byte -> 1 | Two_bytes -> 2

(* [value] placed in [field] of its word, or the argument error. *)
let placed (field : Image.word_field) value =
  let info = Image.word_field_info field in
  if value < 0 || value >= 1 lsl info.width then
    invalid_arg
      (Printf.sprintf "Shape_section.write: %s %d does not fit its field"
         info.name value);
  value lsl info.shift

let payload_of = function
  | Constructor { payload; _ } | Closure { payload; _ } | Cell payload | Run_array payload ->
      Some payload
  | Packed_array _ | Vector _ -> None

module Bitmap_map = Map.Make (struct
  type t = int list

  let compare = List.compare Int.compare
end)

(* Each distinct bitmap of [entries] with the index of its first word, in
   the order first met, and the words they hold together.  A payload of no
   slot reads no bitmap: it is placed nowhere and its index is zero, as
   spec/image requires of a shape whose slots are zero. *)
let placed_bitmaps entries =
  let indices, _, words =
    List.fold_left
      (fun (indices, placed, words) entry ->
        match payload_of entry with
        | Some { slots; bitmap }
          when slots > 0 && not (Bitmap_map.mem bitmap indices) ->
            ( Bitmap_map.add bitmap placed indices,
              placed + List.length bitmap,
              List.rev_append bitmap words )
        | Some _ | None -> (indices, placed, words))
      (Bitmap_map.empty, 0, []) entries
  in
  (indices, List.rev words)

let bitmap_index indices { slots; bitmap } =
  let bits = Image.bitmap_word_bits in
  if List.length bitmap <> (slots + bits - 1) / bits then
    invalid_arg
      (Printf.sprintf
         "Shape_section.write: a bitmap that is not one word per %d slots" bits);
  if slots = 0 then 0 else Bitmap_map.find bitmap indices

let kind_of (kind : Image.shape_kind) = placed Kind (Image.shape_kind_info kind).id

(* The entry's two words: its form, then its names. *)
let words indices entry =
  let bitmap_payload k payload =
    ( kind_of k lor placed Bitmap_index (bitmap_index indices payload),
      placed Slots payload.slots )
  in
  match entry with
  | Constructor { tag; payload } ->
      let form, names = bitmap_payload Shape_kind_constructor payload in
      (form, names lor placed Link tag)
  | Closure { function_id; payload } ->
      let form, names = bitmap_payload Shape_kind_closure payload in
      (form, names lor placed Link function_id)
  | Cell payload -> bitmap_payload Shape_kind_cell payload
  | Run_array payload -> bitmap_payload Shape_kind_array payload
  | Packed_array width ->
      (kind_of Shape_kind_array lor placed Width (width_bytes width), 0)
  | Vector { array } -> (kind_of Shape_kind_vector, placed Link array)

(* [value] as the [bytes] least significant bytes, least first, as every
   multibyte integer of the format is. *)
let byte value i = (value lsr (8 * i)) land 0xFF

let add_word buffer bytes value =
  for i = 0 to bytes - 1 do
    Buffer.add_uint8 buffer (byte value i)
  done

(* The head, its count where spec/image places it. *)
let head count =
  let field = Image.shape_head_shape_count in
  let bytes = Bytes.make Image.shape_head_size '\000' in
  for i = 0 to field.size - 1 do
    Bytes.set_uint8 bytes (field.offset + i) (byte count i)
  done;
  bytes

let write entries : (t, Image.shape_rule) result =
  let count = List.length entries in
  if count > Image.max_table_shapes then Error Shape_section_size
  else if count = 0 then Ok ""
  else
    let indices, bitmap_words = placed_bitmaps entries in
    let form_bytes = (Image.word_info Word_shape_form).bytes in
    let names_bytes = (Image.word_info Word_shape_names).bytes in
    let section = Buffer.create 64 in
    Buffer.add_bytes section (head count);
    List.iter
      (fun entry ->
        let form, names = words indices entry in
        add_word section form_bytes form;
        add_word section names_bytes names)
      entries;
    List.iter (add_word section Image.word_bytes) bitmap_words;
    Ok (Buffer.contents section)
