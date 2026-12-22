(* Literal contents and source paths behind abstract types.  All are
   bytes; the types keep them from output except through the escaping
   below. *)

type t = string

let of_utf_8 bytes = if String.is_valid_utf_8 bytes then Some bytes else None

let escaped text =
  let buffer = Buffer.create (String.length text) in
  let add byte =
    match byte with
    | '"' -> Buffer.add_string buffer "\\\""
    | '\\' -> Buffer.add_string buffer "\\\\"
    | ' ' .. '~' -> Buffer.add_char buffer byte
    | _ -> Buffer.add_string buffer (Printf.sprintf "\\%03d" (Char.code byte))
  in
  String.iter add text;
  Buffer.contents buffer

type character = char

let character byte = byte

let escaped_character byte = escaped (String.make 1 byte)

let compare = String.compare

let length = String.length

let byte text index = Char.code text.[index]

let compare_character = Char.compare

let ordinal = Char.code

let of_ordinal n = if 0 <= n && n <= 255 then Some (Char.chr n) else None

type path = string

let path name = name

let escaped_path = escaped

let equal_path = String.equal

let compare_path = String.compare
