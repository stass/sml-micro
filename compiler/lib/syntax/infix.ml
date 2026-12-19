(* Infix: the fixed infix identifiers, their spellings and their meanings.

   [spelling] gives the identifier each operator is written as, and [all]
   lists the operators, so [of_spelling] is their inverse; the lexer
   classifies an identifier with it, and the printer writes one.
   [meaning] is SMLMicro's fixed meaning of each operator.  The
   precedences are the grammar's (parser.mly).

   Entry points: [meaning], [spelling], [of_spelling], [all].  Callers:
   Lexer, Parser, Parse, Pretty. *)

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

type equality = Equal_to | Not_equal_to

type arithmetic =
  | Add
  | Subtract
  | Multiply
  | Float_divide
  | Floor_divide
  | Floor_modulo

type ordering = Less_than | Greater_than | Less_or_equal | Greater_or_equal

type operation =
  | Equality of equality
  | Arithmetic of arithmetic
  | Ordering of ordering

type meaning =
  | Constructor
  | Operation of operation
  | Basis_function of { structure : string; name : string }

let meaning = function
  | Cons -> Constructor
  | Times -> Operation (Arithmetic Multiply)
  | Divide -> Operation (Arithmetic Float_divide)
  | Div -> Operation (Arithmetic Floor_divide)
  | Mod -> Operation (Arithmetic Floor_modulo)
  | Plus -> Operation (Arithmetic Add)
  | Minus -> Operation (Arithmetic Subtract)
  | Equal -> Operation (Equality Equal_to)
  | Not_equal -> Operation (Equality Not_equal_to)
  | Less -> Operation (Ordering Less_than)
  | Greater -> Operation (Ordering Greater_than)
  | Less_equal -> Operation (Ordering Less_or_equal)
  | Greater_equal -> Operation (Ordering Greater_or_equal)
  | Append -> Basis_function { structure = "List"; name = "append" }
  | Concat -> Basis_function { structure = "String"; name = "append" }
  | Compose -> Basis_function { structure = "General"; name = "compose" }
  | Before -> Basis_function { structure = "General"; name = "first" }
  | Assign -> Basis_function { structure = "General"; name = "assign" }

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
