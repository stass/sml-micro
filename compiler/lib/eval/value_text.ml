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

(* The elements of a list, by a loop along its spine. *)
let list_elements value =
  let rec walk (value : Value.t) elements =
    match value with
    | Constructed { con; arg = Some (Record cell) }
      when Constructor.equal con Constructor.cons && Iarray.length cell = 2 ->
        walk (Iarray.get cell 1) (Iarray.get cell 0 :: elements)
    | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
    | Ref _ | Function _ ->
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
   formatting (design 4, "Basis"), not the evaluator's. *)
let float_text pattern =
  let bits = Float_pattern.bits pattern in
  match Float_pattern.format pattern with
  | F64 -> Printf.sprintf "Real.fromBits 0wx%016LX" bits
  | F32 -> Printf.sprintf "F32.fromBits 0wx%08LX" bits

(* A ref shows its contents the first time its cell is reached and
   [ref ...] after that, so a cycle through refs ends and a shared cell
   is written once; [shown] holds the cells already written. *)
let ref_pieces shown (cell : Value.cell) =
  if List.memq cell !shown then [ Text "ref ..." ]
  else begin
    shown := cell :: !shown;
    [ Text "ref "; Argument cell.contents ]
  end

let pieces_of shown (value : Value.t) =
  match value with
  | Integer n -> [ Text (Exact.to_string n) ]
  | Float pattern -> [ Text (float_text pattern) ]
  | Char c -> [ Text ("#\"" ^ Source_text.escaped_character c ^ "\"") ]
  | String s -> [ Text ("\"" ^ Source_text.escaped s ^ "\"") ]
  | Record fields -> record_pieces fields
  | Constructed { con; arg } -> constructed_pieces value con arg
  | Ref cell -> ref_pieces shown cell
  | Function _ -> [ Text "fn" ]

(* A constructor's argument is parenthesized when it is itself an
   application: a constructor applied to an argument, as [SOME (SOME 1)],
   a float's [fromBits] or a ref. *)
let argument_pieces (value : Value.t) =
  match value with
  | Constructed { con; arg = Some _ } when not (is_list_constructor con) ->
      [ Text "("; Whole value; Text ")" ]
  | Float _ | Ref _ -> [ Text "("; Whole value; Text ")" ]
  | Integer _ | Char _ | String _ | Record _ | Constructed _ | Function _ ->
      [ Whole value ]

let describe value =
  let text = Buffer.create 64 in
  let shown = ref [] in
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
