(* Infix: the fixed infix identifiers and their spellings.

   [spelling] gives the identifier each operator is written as, and [all]
   lists the operators, so [of_spelling] is their inverse; the lexer
   classifies an identifier with it, and the printer writes one.  The
   precedences are the grammar's (parser.mly).

   Entry points: [spelling], [of_spelling], [all].  Callers: Lexer, Parser,
   Pretty. *)

type t =
  | Times
  | Divide
  | Div
  | Mod
  | Plus
  | Minus
  | Concat
  | Cons
  | Append
  | Equal
  | Not_equal
  | Less
  | Greater
  | Less_equal
  | Greater_equal
  | Assign
  | Compose
  | Before

let spelling = function
  | Times -> "*"
  | Divide -> "/"
  | Div -> "div"
  | Mod -> "mod"
  | Plus -> "+"
  | Minus -> "-"
  | Concat -> "^"
  | Cons -> "::"
  | Append -> "@"
  | Equal -> "="
  | Not_equal -> "<>"
  | Less -> "<"
  | Greater -> ">"
  | Less_equal -> "<="
  | Greater_equal -> ">="
  | Assign -> ":="
  | Compose -> "o"
  | Before -> "before"

let all =
  [ Times; Divide; Div; Mod; Plus; Minus; Concat; Cons; Append; Equal;
    Not_equal; Less; Greater; Less_equal; Greater_equal; Assign; Compose;
    Before ]

let of_spelling name =
  List.find_opt (fun operator -> String.equal (spelling operator) name) all
