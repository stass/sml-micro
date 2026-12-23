(* Codec_figures: the figures of a codec table, by one walk for each figure
   that follows the heaviest choice of constructors.  A choice is one
   constructor for every datatype entry a value passes through.  Entry
   points: [objects], [words], [smallest] and [largest], for the sendable
   check (Sendable). *)

type reached = { amount : int; by : string list }

(* The bytes and words that the elements of a counted object add beside it:
   [words] words for each element, or for each few packed ones, whose
   encoding takes [least] to [most] bytes. *)
type growth = { words : int; least : int; most : int }

(* What a value takes with every count zero. *)
type amounts = {
  words : int;
  objects : int;
  bytes : int;
  part_filled : int;  (* of its counted objects *)
}

let none = { words = 0; objects = 0; bytes = 0; part_filled = 0 }

(* A choice weighed: its weight, whether it holds an object, and those of its
   constructors that hold one, outermost first. *)
type choice = { weight : int; holds : bool; by : string list }

(* The heaviest choice, and the heaviest of those that hold an object of the
   growth asked for, if one does. *)
type heaviest = { any : choice; growing : choice option }

let heavier (a : choice) b = if b.weight > a.weight then b else a

let heavier_growing a b =
  match (a, b) with
  | Some a, Some b -> Some (heavier a b)
  | (Some _ as one), None | None, one -> one

(* Two values in a row.  Where one of the two must grow, the other is any
   choice. *)
let beside a b =
  let join (a : choice) (b : choice) =
    {
      weight = a.weight + b.weight;
      holds = a.holds || b.holds;
      by = a.by @ b.by;
    }
  in
  {
    any = join a.any b.any;
    growing =
      heavier_growing
        (Option.map (fun growing -> join growing b.any) a.growing)
        (Option.map (join a.any) b.growing);
  }

let either a b =
  {
    any = heavier a.any b.any;
    growing = heavier_growing a.growing b.growing;
  }

let without_object weight =
  { any = { weight; holds = false; by = [] }; growing = None }

let bytes leaf = (Codec.leaf_info leaf).bytes

(* The one object of a byte string or a vector of packed elements: its count
   is a word of the object, and each word after it holds [Codec.slot_bytes]
   bytes, the last one fewer. *)
let packed_object count =
  ( {
      words = Codec.object_header_words + Codec.count_words;
      objects = 1;
      bytes = bytes count;
      part_filled = 1;
    },
    Some { words = 1; least = Codec.slot_bytes; most = Codec.slot_bytes } )

(* The heaviest choices of [run], [weigh] giving the weight of a choice's
   amounts.  [weigh] is linear, so the heaviest choice of a run is the
   heaviest of each entry, and no walk visits the choices one by one. *)
let rec heaviest weigh ~grown run =
  List.fold_left
    (fun before entry -> beside before (heaviest_entry weigh ~grown entry))
    (without_object 0) run

and heaviest_entry weigh ~grown (entry : Codec_table.entry) =
  match entry with
  | Fixed leaf -> without_object (weigh { none with bytes = bytes leaf })
  | Byte_string leaf -> counted weigh ~grown (packed_object leaf)
  | Vector vector -> counted weigh ~grown (vector_object vector)
  | Datatype { representation = _; layout = _; alternatives } -> (
      let tag_bytes = Codec_table.tag_bytes (List.length alternatives) in
      match List.map (heaviest_of weigh ~grown ~tag_bytes) alternatives with
      | [] -> without_object 0
      | first :: rest -> List.fold_left either first rest)

(* One object with every count zero, and what its elements add, if they add
   anything. *)
and counted weigh ~grown (amounts, growth) =
  let one = { weight = weigh amounts; holds = true; by = [] } in
  let grows = Option.is_some grown && growth = grown in
  { any = one; growing = (if grows then Some one else None) }

and vector_object { elements = _; description; element_run } =
  match description with
  | Packed _ -> packed_object Vector
  | Run [] ->
      ( {
          words = Codec.object_header_words + Codec.count_words;
          objects = 1;
          bytes = bytes Vector;
          part_filled = 0;
        },
        None )
  (* An element with a slot has a byte on the wire: its slots are those of
     its leaves and tags. *)
  | Run (_ :: _ as words) ->
      ( {
          words = Codec.object_header_words;
          objects = 1;
          bytes = bytes Vector;
          part_filled = 0;
        },
        Some
          {
            words = List.length words;
            least = smallest element_run;
            most = largest_fixed element_run;
          } )

(* The heaviest choices that take this alternative. *)
and heaviest_of weigh ~grown ~tag_bytes { constructor; action } =
  let tag = { none with bytes = tag_bytes } in
  let own, holds, run =
    match action with
    | Null | Singleton -> (tag, false, [])
    | In_place { run; unused = _ } -> (tag, false, run)
    | Box { payload; run } ->
        let words = Codec.object_header_words + List.length payload in
        ({ tag with words; objects = 1 }, true, run)
  in
  let built (inner : choice) =
    let holds = holds || inner.holds in
    {
      weight = weigh own + inner.weight;
      holds;
      by = (if holds then constructor :: inner.by else []);
    }
  in
  let inner = heaviest weigh ~grown run in
  { any = built inner.any; growing = Option.map built inner.growing }

and most weigh run = (heaviest weigh ~grown:None run).any
and smallest run = -(most (fun amounts -> -amounts.bytes) run).weight
and largest_fixed run = (most (fun amounts -> amounts.bytes) run).weight

(* The growths of the counted objects of [run], each once. *)
let growths run =
  let add found (_, growth) =
    match growth with
    | Some growth when not (List.mem growth found) -> growth :: found
    | Some _ | None -> found
  in
  let rec collect found (entry : Codec_table.entry) =
    match entry with
    | Fixed _ -> found
    | Byte_string leaf -> add found (packed_object leaf)
    | Vector vector -> add found (vector_object vector)
    | Datatype { representation = _; layout = _; alternatives } ->
        List.fold_left collect_alternative found alternatives
  and collect_alternative found { constructor = _; action } =
    match action with
    | Null | Singleton -> found
    | In_place { run; unused = _ } | Box { payload = _; run } ->
        List.fold_left collect found run
  in
  List.rev (List.fold_left collect [] run)

(* The most, over the choices, of [fixed] and what the rest of [room] adds:

     fixed + floor ((room - spent) * gain / cost)

   for the choice's growth of the best rate, [gain] units of the figure for
   each [cost] units of the room; or [fixed] alone, for a choice that does
   not grow or has spent the room.  For one growth the sum times [cost] is
   linear in the amounts, so one walk finds its heaviest choice.  A choice
   past the room weighs less there than its [fixed], and so does the
   quotient, however a negative one is rounded; the first walk, which weighs
   [fixed] alone, has it already. *)
let filled run ~room ~fixed ~spent ~gain ~cost =
  List.fold_left
    (fun found growth ->
      let gain = gain growth and cost = cost growth in
      let weigh amounts = (fixed amounts * cost) - (spent amounts * gain) in
      match (heaviest weigh ~grown:(Some growth) run).growing with
      | None -> found
      | Some choice ->
          let weight = (choice.weight + (room * gain)) / cost in
          heavier found { choice with weight })
    (most fixed run) (growths run)

let reached { weight; holds = _; by } = { amount = weight; by }
let objects run = reached (most (fun amounts -> amounts.objects) run)

(* The room is the message limit, and an object grows by words for bytes. *)
let words run ~limit =
  reached
    (filled run ~room:limit
       ~fixed:(fun amounts -> amounts.words + amounts.part_filled)
       ~spent:(fun amounts -> amounts.bytes)
       ~gain:(fun growth -> growth.words)
       ~cost:(fun growth -> growth.least))

(* The room is the bound on words, and an encoding grows by bytes for
   words. *)
let largest run =
  (filled run ~room:Codec.table_slots
     ~fixed:(fun amounts -> amounts.bytes)
     ~spent:(fun amounts -> amounts.words)
     ~gain:(fun growth -> growth.most)
     ~cost:(fun growth -> growth.words))
    .weight
