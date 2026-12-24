(* Value_text: the text of a value (Value).  It is built from an explicit
   list of pieces still to write, not by recursion over the value, so a
   deep value (a long list, a datatype nested a million times by a
   tail-recursive loop) costs heap, never host stack.  Callers: tests and
   listings. *)

type piece =
  | Text of string
  | Whole of Value.t  (** a value standing alone *)
  | Argument of Value.t  (** a value applied to by a constructor *)

(* [separated pieces_of items] writes the items with commas between, by a
   loop: a list value may have any number of elements. *)
let separated pieces_of items =
  let reversed = ref [] in
  List.iteri
    (fun index item ->
      if index > 0 then reversed := Text ", " :: !reversed;
      reversed := List.rev_append (pieces_of item) !reversed)
    items;
  List.rev !reversed

(* A record or tuple as its fields in parentheses, in its type's label
   order: a value holds no label (Value), so a record shows as the tuple
   of its fields. *)
let record_pieces fields =
  (Text "(" :: separated (fun v -> [ Whole v ]) (Iarray.to_list fields))
  @ [ Text ")" ]

let process_text : Value.process_name -> string = function
  | Class { class_name } -> Primitive.spelling (Service { class_name })
  | Address { slot; generation } -> Printf.sprintf "process %d.%d" slot generation
  | Device place -> Printf.sprintf "device %d of its process" place
  | Mailbox { slot; generation } ->
      Printf.sprintf "mailbox of process %d.%d" slot generation
  | Reply_target { target; serial } -> Printf.sprintf "reply target %d.%d" target serial

(* A bytes or bits value as the builder that makes it: each byte a [u8]
   field in hexadecimal, and the bits after the last whole byte one field
   of their width, so [<<0xA7:u8, 0x1:u3>>]. *)
let bit_string_text bits =
  let length = Bit_string.length bits in
  let field at width =
    let rec value i n =
      if i = width then n
      else value (i + 1) ((2 * n) + Bit_string.bit bits (at + i))
    in
    Printf.sprintf "0x%X:u%d" (value 0 0) width
  in
  let fields =
    List.init ((length + 7) / 8) (fun k ->
        field (8 * k) (min 8 (length - (8 * k))))
  in
  "<<" ^ String.concat ", " fields ^ ">>"

(* The elements of a list, by a loop along its spine. *)
let list_elements value =
  let rec walk (value : Value.t) elements =
    match value with
    | Constructed { con; arg = Some (Record cell); _ }
      when Constructor.equal con Constructor.cons && Iarray.length cell = 2 ->
        walk (Iarray.get cell 1) (Iarray.get cell 0 :: elements)
    | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
    | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
        List.rev elements
  in
  walk value []

let is_list_constructor con =
  Constructor.equal con Constructor.nil
  || Constructor.equal con Constructor.cons

let constructed_pieces value (con : Constructor.t) arg =
  if is_list_constructor con then
    (Text "[" :: separated (fun v -> [ Whole v ]) (list_elements value))
    @ [ Text "]" ]
  else
    match arg with
    | None -> [ Text con.name ]
    | Some arg -> [ Text (con.name ^ " "); Argument arg ]

(* A float as the application that rebuilds its exact pattern, a NaN's
   payload included: [Real.fromBits 0wx3FF8000000000000] is 1.5.  A
   decimal would need a shortest-digits algorithm, which is the Basis's
   formatting, not the evaluator's. *)
let float_text pattern =
  let bits = Float_pattern.bits pattern in
  match Float_pattern.format pattern with
  | F64 -> Printf.sprintf "Real.fromBits 0wx%016LX" bits
  | F32 -> Printf.sprintf "F32.fromBits 0wx%08LX" bits

(* The mutable objects already written: a ref or an array shows its
   contents the first time it is reached and [ref ...] or
   [Array.fromList ...] after that, so a cycle through them ends and a
   shared one is written once. *)
type shown = {
  mutable cells : Value.cell list;
  mutable arrays : Value.slots list;
}

let ref_pieces shown (cell : Value.cell) =
  if List.memq cell shown.cells then [ Text "ref ..." ]
  else begin
    shown.cells <- cell :: shown.cells;
    [ Text "ref "; Argument (cell.contents :> Value.t) ]
  end

(* An array as SML spells its making from a list; a vector as a program writes
   one, [vector [e1, ..., en]]. *)
let elements_pieces elements =
  (Text "[" :: separated (fun v -> [ Whole v ]) elements) @ [ Text "]" ]

let array_pieces shown (array : Value.slots) =
  if List.memq array shown.arrays then [ Text "Array.fromList ..." ]
  else begin
    shown.arrays <- array :: shown.arrays;
    Text "Array.fromList "
    :: elements_pieces (Array.to_list array.slots :> Value.t list)
  end

let pieces_of shown (value : Value.t) =
  match value with
  | Integer n -> [ Text (Exact.to_string n) ]
  | Float pattern -> [ Text (float_text pattern) ]
  | Char c -> [ Text ("#\"" ^ Source_text.escaped_character c ^ "\"") ]
  | String { bits; _ } -> (
      match Bit_string.to_text bits with
      | Some text -> [ Text ("\"" ^ Source_text.escaped text ^ "\"") ]
      | None -> Internal_error.unlocated "a string value that is not UTF-8")
  | Record fields -> record_pieces fields
  | Constructed { con; arg; _ } -> constructed_pieces value con arg
  | Ref cell -> ref_pieces shown cell
  | Array array -> array_pieces shown array
  | Vector { elements; _ } ->
      Text "vector "
      :: elements_pieces (Iarray.to_list elements :> Value.t list)
  | Function _ -> [ Text "fn" ]
  | Process name -> [ Text (process_text name) ]
  | Region _ -> [ Text "region" ]
  | Writer _ -> [ Text "writer" ]
  | Bit_string { bits; _ } -> [ Text (bit_string_text bits) ]

(* A constructor's argument is parenthesized when it is itself an
   application: a constructor applied to an argument, as [SOME (SOME 1)],
   a float's [fromBits], a ref, an array or a vector. *)
let argument_pieces (value : Value.t) =
  match value with
  | Constructed { con; arg = Some _; _ } when not (is_list_constructor con) ->
      [ Text "("; Whole value; Text ")" ]
  | Float _ | Ref _ | Array _ | Vector _ ->
      [ Text "("; Whole value; Text ")" ]
  | Integer _ | Char _ | String _ | Record _ | Constructed _ | Function _
  | Process _
  | Region _ | Writer _
  | Bit_string _ ->
      [ Whole value ]

let describe value =
  let text = Buffer.create 64 in
  let shown = { cells = []; arrays = [] } in
  let rec write = function
    | [] -> ()
    | Text s :: rest ->
        Buffer.add_string text s;
        write rest
    | Whole value :: rest -> write (pieces_of shown value @ rest)
    | Argument value :: rest -> write (argument_pieces value @ rest)
  in
  write [ Whole value ];
  Buffer.contents text
