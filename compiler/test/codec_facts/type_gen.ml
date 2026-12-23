(* Type_gen: random programs of message types.  Entry point: [program]. *)

let pick state choices =
  List.nth choices (Random.State.int state (List.length choices))

let numbers =
  [ "u8"; "i8"; "u16"; "i16"; "u32"; "int"; "u64"; "i64"; "f32"; "real";
    "char"; "bool"; "unit"; "bytes Process.pid" ]

(* Few types hold an object at every place, or most programs would be past
   the bound on objects. *)
let rec ty state ~earlier ~depth =
  let inner () = ty state ~earlier ~depth:(depth - 1) in
  match Random.State.int state 12 with
  | 0 -> pick state [ "bytes"; "string" ]
  | 1 -> pick state [ "u8 vector"; "char vector"; "i16 vector" ]
  | 2 -> pick state [ "u32 vector"; "(u8 * u64) vector"; "u8 option vector";
        "(int Process.pid * u8) vector" ]
  | (3 | 4 | 5) when earlier <> [] -> pick state earlier
  | 6 when depth > 0 -> Printf.sprintf "%s option" (inner ())
  | 7 when depth > 0 -> Printf.sprintf "(%s * %s)" (inner ()) (inner ())
  | 8 when depth > 0 ->
      Printf.sprintf "{ b : %s, a : %s }" (inner ()) (inner ())
  | _ -> pick state numbers

let constructor state ~earlier name =
  match Random.State.int state 3 with
  | 0 -> name
  | _ -> Printf.sprintf "%s of %s" name (ty state ~earlier ~depth:2)

(* One in thirty has as many constructors as one byte numbers, or one more,
   the first few of them with payloads. *)
let datatype state ~earlier number =
  let few = 1 + Random.State.int state 4 in
  let count =
    if Random.State.int state 30 = 0 then 256 + Random.State.int state 2
    else few
  in
  let alternative i =
    let name = Printf.sprintf "C%d_%d" number i in
    if i < few then constructor state ~earlier name else name
  in
  Printf.sprintf "datatype d%d = %s" number
    (String.concat " | " (List.init count alternative))

let program state =
  let count = 2 + Random.State.int state 3 in
  let names = List.init count (Printf.sprintf "d%d") in
  let before number = List.filteri (fun i _ -> i < number) names in
  let datatypes =
    List.init count (fun i -> datatype state ~earlier:(before i) i)
  in
  let others = List.init 3 (fun _ -> ty state ~earlier:names ~depth:2) in
  let functions =
    List.mapi (Printf.sprintf "fun f%d (_ : %s) = ()") (names @ others)
  in
  let uses = List.mapi (fun i _ -> Printf.sprintf "val _ = f%d" i) functions in
  String.concat "\n"
    (datatypes @ functions
    @ [
        Printf.sprintf "fun main () = let %s in () end"
          (String.concat " " uses);
      ])
