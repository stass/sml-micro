(* Texts: literals as constants and as patterns, comparison, a view cut
   from a text, bytes read as a text, and texts joined. *)
datatype command = Get of string | Put of string * int | Unknown

val verbs = ["GET", "PUT"]

fun command_of (line : string) =
  let
    val rest = if size line > 4 then substring (line, 4, size line - 4) else ""
  in
    case if size line >= 3 then substring (line, 0, 3) else line of
      "GET" => Get rest
    | "PUT" => Put (rest, size rest)
    | _ => Unknown
  end

fun score (command : command) =
  case command of
    Get name => if name = "/" ^ "index" then 1 else 2
  | Put (name, n) => Char.ord (String.sub (name, 0)) + n
  | Unknown => 0

fun received (word : u32) =
  case String.fromBytes (Bytes.buildHeap <<word:u32, 0x2F:u8, word:u32>>) of
    SOME line => score (command_of line)
  | NONE => ~1

fun request (name : string) = String.concat ["GET ", "/", name]

fun main () =
  (score (command_of "GET /index"), score (command_of "PUT /a"),
   List.length verbs + received 0wx47455420, received 0wxFF455420,
   score (command_of (request "index")))
