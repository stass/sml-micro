let chance random n = Random.State.int random n = 0

(* An integer field: its width, its byte order and whether it is signed. *)
type integer = { width : int; signed : bool; little : bool }

type field =
  | Integer of { integer : integer; value : string; appends : bool }
      (* [appends]: the operand appends a byte of its own before it gives the
         value *)
  | View of { from : int }  (* the program's bytes from this one on *)
  | Zeros of int

(* The bytes of the view that the appends copy from. *)
let source_bytes = 20

let field_text ({ width; signed; little } : integer) =
  Printf.sprintf "%c%d%s" (if signed then 'i' else 'u') width (if little then "le" else "")

let type_text { width; signed; little = _ } =
  let bits = List.find (fun bits -> width <= bits) [ 8; 16; 32; 64 ] in
  Printf.sprintf "%c%d" (if signed then 'i' else 'u') bits

(* A value of the field; or, one time in 40, one that only its type holds. *)
let value random { width; signed; little = _ } =
  let narrow = List.for_all (fun bits -> width <> bits) [ 8; 16; 32; 64 ] in
  if narrow && chance random 40 then
    if signed then Int64.to_string (Int64.shift_left 1L (width - 1))
    else Printf.sprintf "0wx%Lx" (Int64.shift_left 1L width)
  else
    let word = Int64.shift_right_logical (Random.State.bits64 random) (64 - width) in
    if not signed then Printf.sprintf "0wx%Lx" word
    else
      let word = Int64.shift_right (Int64.shift_left word (64 - width)) (64 - width) in
      (* The least of a type has no literal without its sign. *)
      if Int64.compare word 0L >= 0 then Int64.to_string word
      else "~" ^ Printf.sprintf "%Lu" (Int64.neg word)

let field_bits = function
  | Integer { integer; _ } -> integer.width
  | View { from } -> 8 * (source_bytes - from)
  | Zeros bits -> bits

let integer_field random ~start =
  let width = 1 + Random.State.int random (if chance random 3 then 64 else 16) in
  let little = start mod 8 = 0 && width mod 8 = 0 && width > 8 && Random.State.bool random in
  let integer = { width; signed = Random.State.bool random; little } in
  Integer { integer; value = value random integer; appends = chance random 8 }

let field random ~start =
  match Random.State.int random 6 with
  (* A view and a field of the low byte first begin on a byte. *)
  | 0 when start mod 8 = 0 -> View { from = Random.State.int random (source_bytes + 1) }
  | 1 -> Zeros (Random.State.int random 40)
  | _ -> integer_field random ~start

(* The fields of an append, whole bytes but one time in 10 of those whose length
   the program counts: one that is known where it is written is refused there. *)
let fields random =
  let rec more start ~counted count =
    if count = 0 then
      if start mod 8 = 0 || (counted && chance random 10) then [] else [ Zeros (8 - (start mod 8)) ]
    else
      let field = field random ~start in
      let counted =
        match field with Zeros _ -> true | Integer _ | View _ -> counted
      in
      field :: more (start + field_bits field) ~counted (count - 1)
  in
  more 0 ~counted:false (Random.State.int random 5)

(* An operand and a format of each field: an integer and a count of zeros are
   parameters of the function that appends, so that neither is a constant
   where it is written. *)
let append_function index fields =
  let parameter position = Printf.sprintf "p%d" position in
  let parameters =
    List.mapi
      (fun position field ->
        match field with
        | Integer { integer; _ } -> [ parameter position ^ " : " ^ type_text integer ]
        | Zeros _ -> [ parameter position ^ " : int" ]
        | View _ -> [])
      fields
  in
  let segment position = function
    | Integer { integer; appends; value = _ } ->
        let name = parameter position in
        let operand =
          if appends then Printf.sprintf "(case mark w of Ok () => %s | Err _ => %s)" name name
          else name
        in
        operand ^ ":" ^ field_text integer
    | Zeros _ -> Printf.sprintf "_:pad(%s)" (parameter position)
    | View { from } -> Printf.sprintf "(Bytes.slice (b, %d, %d)):bytes" from (source_bytes - from)
  in
  Printf.sprintf "fun put%d (%s) =\n  Buffer.buildInto (w, <<%s>>)\n" index
    (String.concat ", " ([ "w : Buffer.writer"; "b : bytes" ] @ List.concat parameters))
    (String.concat ", " (List.mapi segment fields))

let call index fields =
  let argument = function
    | Integer { value; _ } -> [ value ]
    | Zeros bits -> [ string_of_int bits ]
    | View _ -> []
  in
  Printf.sprintf "put%d (%s)" index
    (String.concat ", " ([ "w"; "b" ] @ List.concat_map argument fields))

let program random =
  let appends = List.init (1 + Random.State.int random 4) (fun _ -> fields random) in
  let outcome index fields =
    let call = call index fields in
    if chance random 3 then
      Printf.sprintf
        "  val r = let fun again (n : int) = if n = 0 then r * 4 + 3 else case %s of\n\
        \      Ok () => again (n - 1) | Err e => (r * 4 + n) * 4 + refused e in again 3 end\n"
        call
    else Printf.sprintf "  val r = r * 4 + code (%s)\n" call
  in
  String.concat ""
    ([ "fun refused (e : Buffer.buildError) = case e of Buffer.TooLarge => 1 | Buffer.Full => 2\n\
        fun code (r : (unit, Buffer.buildError) result) = case r of Ok () => 0 | Err e => refused e\n\
        fun mark (w : Buffer.writer) = Buffer.buildInto (w, <<0wxEE:u8>>)\n" ]
    @ List.mapi append_function appends
    @ [ "fun main (w : Buffer.writer) = let\n  val b = Bytes.buildHeap <<";
        String.concat ", "
          (List.init source_bytes (fun i -> Printf.sprintf "%d:u8" (16 * (1 + (i mod 15)) + i)));
        ">>\n  val r = 0\n" ]
    @ List.mapi outcome appends
    @ [ "in r end\n" ])
