(* The writer of the debug section: the places and the names are numbered in the
   order in which the instructions first need them, a call before the constructs
   of the copy that stands for it, as the layout asks. *)

type place = {
  file : string;
  source : Image.debug_source;
  func : string;
  line : int;
  column : int;
  entered_at : place option;
}

(* Values numbered from zero, each once, in the order they first came. *)
module Numbered = struct
  type 'a t = { numbers : ('a, int) Hashtbl.t; mutable latest_first : 'a list }

  let create () = { numbers = Hashtbl.create 64; latest_first = [] }

  let number t value =
    match Hashtbl.find_opt t.numbers value with
    | Some number -> number
    | None ->
      let number = Hashtbl.length t.numbers in
      Hashtbl.add t.numbers value number;
      t.latest_first <- value :: t.latest_first;
      number

  let count t = Hashtbl.length t.numbers
  let values t = List.rev t.latest_first
end

(* A record of [size] bytes with a value in each of the [fields]. *)
let record size fields =
  let bytes = Bytes.make size '\000' in
  List.iter
    (fun (field, value) -> Image_word.put bytes ~writer:"Debug_section.write" ~base:0 field value)
    fields;
  Bytes.to_string bytes

(* The number of a place, whose record holds numbers alone: equal places have
   equal records. *)
let rec place_number names places place =
  let entered_at =
    Option.fold ~none:0 ~some:(fun call -> place_number names places call + 1) place.entered_at
  in
  let file = Numbered.number names place.file in
  let function_ = Numbered.number names place.func in
  Numbered.number places
    (record Image.debug_place_size
       [ (Image.debug_place_file, file);
         (Image.debug_place_source, (Image.debug_source_info place.source).id);
         (Image.debug_place_function, function_);
         (Image.debug_place_line, place.line);
         (Image.debug_place_column, place.column);
         (Image.debug_place_entered_at, entered_at) ])

(* The PC and the place of the first instruction of each run. *)
let runs numbered =
  let add (runs, before) (pc, place) =
    match (runs, before) with
    | [], _ when pc <> 0 -> invalid_arg "Debug_section.write: no instruction at PC 0"
    | _, Some at when pc <= at -> invalid_arg "Debug_section.write: PCs out of order"
    | (_, last) :: _, _ when last = place -> (runs, Some pc)
    | _ -> ((pc, place) :: runs, Some pc)
  in
  match List.fold_left add ([], None) numbered with
  | [], _ -> invalid_arg "Debug_section.write: no instruction"
  | runs, _ -> List.rev runs

let write instructions =
  let names = Numbered.create () and places = Numbered.create () in
  let runs =
    runs (List.map (fun (pc, place) -> (pc, place_number names places place)) instructions)
  in
  let run (start, place) =
    record Image.debug_run_size
      [ (Image.debug_run_start, start); (Image.debug_run_place, place) ]
  in
  let head =
    record Image.debug_head_size
      [ (Image.debug_head_runs, List.length runs);
        (Image.debug_head_places, Numbered.count places);
        (Image.debug_head_names, Numbered.count names) ]
  in
  let texts = Numbered.values names in
  let _, ends =
    List.fold_left_map
      (fun at text ->
        let at = at + String.length text in
        (at, record Image.debug_name_size [ (Image.debug_name_end, at) ]))
      0 texts
  in
  String.concat "" ((head :: List.map run runs) @ Numbered.values places @ ends @ texts)
