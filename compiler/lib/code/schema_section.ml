(* The writer of the schema section.

   Data flow: each table becomes the row of its words ([table]), in one walk
   that keeps the row reached so far; the word of an entry and the word of an
   alternative name places after them, so each is held open as a zero and set
   once the walk has passed what it names.  The section is the head, a record
   for each descriptor with the place of its table, and the tables. *)

type run = entry list

and entry =
  | Leaf of Image.table_leaf
  | Vector of { shape : int; element : run }
  | Datatype of datatype

and datatype =
  | Flat of { slots : int; layout : int list; alternatives : in_place list }
  | Nullable of alternative_or_null list
  | Boxed of boxed list

and in_place = Empty of { unused : int } | Run of { run : run; unused : int }
and alternative_or_null = Null | Payload of run

and boxed =
  | Null_reference
  | Singleton of { word : int }
  | Object of { shape : int; run : run }

type descriptor = {
  slots : int;
  objects : int;
  words : int;
  smallest : int;
  largest : int;
  table : run;
}

type t = string

let empty = ""
let writer = "Schema_section.write"
let placed field value = Image_word.placed ~writer field value

(* The words of a table reached so far; a place is an index in it. *)
let here = Dynarray.length
let add = Dynarray.add_last

let run_word (kind : Image.run_kind) ~names =
  placed Run_kind (Image.run_kind_info kind).id lor placed Names names

let end_mark (leaving : Image.table_leaving) ~entry ~unused =
  run_word Run_kind_end ~names:entry
  lor placed Leaves (Image.table_leaving_info leaving).id
  lor placed Unused_slots unused

let alternative_word (kind : Image.table_alternative) operand =
  placed Alternative_kind (Image.table_alternative_info kind).id
  lor placed Operand operand

(* The bitmap of a flat datatype has one word for each of its words of
   slots. *)
let checked_layout ~slots layout =
  let bits = Image.bitmap_word_bits in
  if List.length layout <> (slots + bits - 1) / bits then
    invalid_arg (writer ^ ": a layout that is not a bit for each slot");
  layout

(* A constructor without an entry has no run: a second encoding of it. *)
let payload = function
  | [] -> invalid_arg (writer ^ ": a constructor's run without an entry")
  | _ :: _ as entries -> entries

(* What the size word of a datatype that is one reference states of null. *)
let null_number is_null alternatives =
  match List.find_index is_null alternatives with
  | None -> 0
  | Some constructor -> constructor + 1

let rec run (words : int Dynarray.t) (entries : run) : unit = List.iter (entry words) entries

and entry words = function
  | Leaf leaf -> add words (run_word Run_kind_leaf ~names:(Image.table_leaf_info leaf).id)
  | Vector { shape; element } ->
      let at = here words in
      add words 0;
      object_run words ~entry:at Table_leaving_element ~shape element;
      Dynarray.set words at (run_word Run_kind_vector ~names:(here words))
  | Datatype (Flat { slots; layout; alternatives }) ->
      datatype words Flat ~slots_or_null:slots ~layout:(checked_layout ~slots layout)
        in_place alternatives
  | Datatype (Nullable alternatives) ->
      datatype words Nullable
        ~slots_or_null:(null_number (function Null -> true | Payload _ -> false) alternatives)
        ~layout:[] alternative_or_null alternatives
  | Datatype (Boxed alternatives) ->
      datatype words Boxed
        ~slots_or_null:(null_number (function Null_reference -> true | Singleton _ | Object _ -> false) alternatives)
        ~layout:[] boxed alternatives

(* [write_alternative words ~entry alternative] adds the run of an
   alternative that has one and is the alternative's word. *)
and datatype :
    'a.
    int Dynarray.t ->
    Image.table_representation ->
    slots_or_null:int ->
    layout:int list ->
    (int Dynarray.t -> entry:int -> 'a -> int) ->
    'a list ->
    unit =
 fun words representation ~slots_or_null ~layout write_alternative alternatives ->
  let at = here words in
  add words 0;
  add words
    (placed Constructors (List.length alternatives) lor placed Slots_or_null slots_or_null);
  List.iter (add words) layout;
  let first = here words in
  List.iter (fun _ -> add words 0) alternatives;
  List.iteri
    (fun number alternative ->
      let word = write_alternative words ~entry:at alternative in
      Dynarray.set words (first + number) word)
    alternatives;
  Dynarray.set words at
    (run_word Run_kind_datatype ~names:(here words)
    lor placed Representation (Image.table_representation_info representation).id)

and inline_run words ~entry ~unused entries =
  let start = here words in
  run words (payload entries);
  add words (end_mark Table_leaving_inline ~entry ~unused);
  alternative_word Run start

and object_run :
    int Dynarray.t -> entry:int -> Image.table_leaving -> shape:int -> run -> unit =
 fun words ~entry leaving ~shape entries ->
  add words (run_word Run_kind_object ~names:shape);
  run words entries;
  add words (end_mark leaving ~entry ~unused:0)

and in_place words ~entry = function
  | Empty { unused } -> alternative_word Empty unused
  | Run { run; unused } -> inline_run words ~entry ~unused run

and alternative_or_null words ~entry = function
  | Null -> alternative_word Null 0
  | Payload run -> inline_run words ~entry ~unused:0 run

and boxed words ~entry = function
  | Null_reference -> alternative_word Null 0
  | Singleton { word } -> alternative_word Singleton word
  | Object { shape; run } ->
      let start = here words in
      object_run words ~entry Table_leaving_object ~shape (payload run);
      alternative_word Run start

let table entries =
  let words = Dynarray.create () in
  run words entries;
  words

let write descriptors =
  let count = List.length descriptors in
  if count > Image.max_descriptors then
    invalid_arg (writer ^ ": more descriptors than numbers for them");
  if count = 0 then empty
  else
    let records =
      Bytes.make
        (Image.schema_head_size + (count * Image.message_descriptor_size))
        '\000'
    in
    let put ~base = Image_word.put records ~writer ~base in
    let tables = Buffer.create 256 in
    put ~base:0 Image.schema_head_descriptors count;
    List.iteri
      (fun number { slots; objects; words; smallest; largest; table = entries } ->
        let put =
          put
            ~base:
              (Image.schema_head_size + (number * Image.message_descriptor_size))
        in
        put Image.message_descriptor_table
          ((Bytes.length records + Buffer.length tables) / Image.word_bytes);
        put Image.message_descriptor_slots slots;
        put Image.message_descriptor_objects objects;
        put Image.message_descriptor_words words;
        put Image.message_descriptor_smallest smallest;
        put Image.message_descriptor_largest largest;
        Dynarray.iter
          (Image_word.add tables ~bytes:Image.word_bytes)
          (table entries))
      descriptors;
    Bytes.to_string records ^ Buffer.contents tables
