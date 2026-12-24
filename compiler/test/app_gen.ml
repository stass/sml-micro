(* A type a message may have.  A datatype is declared under its name, its
   constructors in order, each with its payload. *)
type ty =
  | Leaf of leaf
  | Tuple of ty list
  | Record of (string * ty) list
  | Option of ty
  | Vector of ty
  | Data of data

and data = { name : string; constructors : (string * ty option) list }

and leaf = Integer of { name : string; low : string; high : string } | Bool | Char | String
         | Bytes | Real | Unit

let pick state choices = List.nth choices (Random.State.int state (List.length choices))

let leaves =
  Bool :: Char :: String :: Bytes :: Real :: Unit
  :: List.map
       (fun (name, low, high) -> Integer { name; low; high })
       [ ("u8", "0", "255"); ("i8", "~128", "127"); ("u16", "0", "65535"); ("i16", "~32768", "32767");
         ("u32", "0", "4294967295"); ("int", "~2147483648", "2147483647");
         ("u64", "0", "18446744073709551615"); ("i64", "~9223372036854775808", "9223372036854775807") ]

(* Whether a value of the type takes no byte in a message, so that no vector of
   them is one. *)
let rec says_nothing = function
  | Leaf Unit -> true
  | Leaf (Integer _ | Bool | Char | String | Bytes | Real) | Option _ | Vector _ -> false
  | Tuple parts -> List.for_all says_nothing parts
  | Record fields -> List.for_all (fun (_, ty) -> says_nothing ty) fields
  | Data { constructors = [ (_, payload) ]; _ } -> Option.fold ~none:true ~some:says_nothing payload
  | Data _ -> false

(* The datatypes declared so far, last first, so that one holds only those
   before it. *)
let rec ty_of state declared depth =
  let part () = ty_of state declared (depth - 1) in
  if depth = 0 then Leaf (pick state leaves)
  else
    match Random.State.int state 9 with
    | 0 | 1 -> Leaf (pick state leaves)
    | 2 | 3 -> Tuple (List.init (2 + Random.State.int state 2) (fun _ -> part ()))
    | 4 ->
        let labels = pick state [ [ "b"; "a" ]; [ "a"; "c"; "b" ] ] in
        Record (List.map (fun label -> (label, part ())) labels)
    | 5 -> Option (part ())
    | 6 ->
        let element = part () in
        if says_nothing element then element else Vector element
    | _ ->
        (* The payloads first: they declare the datatypes they hold. *)
        let payloads =
          List.init (1 + Random.State.int state 3) (fun _ ->
              if Random.State.int state 3 = 0 then None else Some (part ()))
        in
        let number = List.length !declared in
        let constructors =
          List.mapi (fun index payload -> (Printf.sprintf "C%d_%d" number index, payload)) payloads
        in
        let data = { name = Printf.sprintf "t%d" number; constructors } in
        declared := data :: !declared;
        Data data

let rec ty_text = function
  | Leaf (Integer { name; _ }) -> name
  | Leaf Bool -> "bool"
  | Leaf Char -> "char"
  | Leaf String -> "string"
  | Leaf Bytes -> "bytes"
  | Leaf Real -> "real"
  | Leaf Unit -> "unit"
  | Tuple parts -> "(" ^ String.concat " * " (List.map ty_text parts) ^ ")"
  | Record fields ->
      "{" ^ String.concat ", " (List.map (fun (l, ty) -> l ^ " : " ^ ty_text ty) fields) ^ "}"
  | Option ty -> "(" ^ ty_text ty ^ " option)"
  | Vector ty -> "(" ^ ty_text ty ^ " vector)"
  | Data { name; _ } -> name

let declaration { name; constructors } =
  let constructor (name, payload) =
    match payload with None -> name | Some ty -> name ^ " of " ^ ty_text ty
  in
  Printf.sprintf "datatype %s = %s" name
    (String.concat " | " (List.map constructor constructors))

let rec value state ty =
  let list part count = String.concat ", " (List.init count (fun _ -> part ())) in
  let up_to n = Random.State.int state (n + 1) in
  match ty with
  | Leaf (Integer { name; low; high }) ->
      let small = string_of_int (up_to 100) in
      Printf.sprintf "(%s : %s)" (pick state [ low; high; small ]) name
  | Leaf Bool -> pick state [ "true"; "false" ]
  | Leaf Char -> pick state [ "#\"a\""; "#\"~\""; "#\"\\000\"" ]
  | Leaf String -> Printf.sprintf "%S" (String.init (up_to 6) (fun i -> Char.chr (97 + i + up_to 9)))
  | Leaf Bytes ->
      Printf.sprintf "(Bytes.fromList [%s])" (list (fun () -> string_of_int (up_to 255)) (up_to 5))
  | Leaf Real -> pick state [ "0.0"; "~0.0"; "1.5"; "~2.5e10"; "1.0e~300" ]
  | Leaf Unit -> "()"
  | Tuple parts -> "(" ^ String.concat ", " (List.map (value state) parts) ^ ")"
  | Record fields ->
      "{" ^ String.concat ", " (List.map (fun (l, ty) -> l ^ " = " ^ value state ty) fields) ^ "}"
  | Option ty -> if up_to 2 = 0 then "NONE" else "(SOME " ^ value state ty ^ ")"
  | Vector ty -> Printf.sprintf "(Vector.fromList [%s])" (list (fun () -> value state ty) (up_to 3))
  | Data { constructors; _ } -> (
      match pick state constructors with
      | name, None -> name
      | name, Some ty -> Printf.sprintf "(%s %s)" name (value state ty))

let generate state name =
  let declared = ref [] in
  let ty = ty_of state declared 3 in
  let values = List.init 3 (fun _ -> value state ty) in
  App_programs.echoes name
    ~limit:(pick state [ 32; 128; 256 ])
    ~declarations:(String.concat "\n" (List.rev_map declaration !declared))
    ~ty:(ty_text ty) ~values
