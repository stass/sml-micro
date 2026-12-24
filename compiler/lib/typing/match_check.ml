(* Match_check: exhaustiveness and redundancy of every match of a typed
   program.

   Input: the typed tree of a whole program (Typed_tree), as Infer gives
   it.  Output: nothing, or every refusal in source order.  A [case] or
   [fn] is a match whose rules are rows of one column; one function of a
   [fun] group or [val rec] is a match whose clauses are rows of one column
   for each parameter; a [val] binding is a match of one row.  A match must
   be exhaustive, and no rule or clause may be redundant: matching only
   values that earlier ones match.

   Algorithm: usefulness, after Maranget, "Warnings for pattern matching"
   (JFP 2007).  A vector of patterns is useful for a matrix of rows when
   some value matches the vector and no row; [useful] answers with such a
   value, the example a diagnostic prints.  A match is exhaustive exactly
   when a vector of wildcards is not useful for its rows; a row is
   redundant exactly when it is not useful for the rows before it.  The
   patterns are first simplified ([pattern]): a variable is a wildcard, a
   list pattern is its chain of [::] and [nil], a record pattern has its
   fields in its type's label order.  The heads a column's type has are
   the constructors of a datatype (the initial [bool] and [list] among
   them), the one constructor of a tuple or record type, or one for each
   value of a literal's type: 256 for a [char], 2^32 for an [int], and no
   bound for a [string].  So 256 distinct character literals cover a
   [char], and a match on a [string] needs a variable or a wildcard.  The
   check is thus exact for every type: a match it calls exhaustive is, and
   the reverse.

   A column of bit patterns has no heads.  A bit pattern admits lengths of
   the subject and makes tests besides (Bit_test), which the check reads
   as able to pass or fail on any subject, the same test alike in every
   clause.  A value of the column is thus a length and the tests that pass
   on it; [useful_bits] tries one length of each class of lengths that the
   patterns admit alike, on a subject where only the vector's own tests
   pass, which the fewest rows match.  The check is exact for that
   reading, which takes a match that needs a field's content to cover a
   length as not exhaustive.

   Bounds: usefulness takes time exponential in the width of the patterns
   in the worst case.  Every call of [useful] and every row a call reads is
   a step of one budget for the whole program ([max_steps]), and the
   search recurses at most [max_depth] deep.  The check reports at most
   [max_refusals] refusals, so its answer is bounded whatever the source
   holds.  Past any of the three, the check stops: its answer is the
   refusals found before, then the bound's.  The walk visits the matches
   in source order, each match's exhaustiveness before its subject and each
   rule's redundancy before its body, so the refusals come in source
   order.  It recurses only as deep as the tree nests, which Parse bounds.

   Entry point: [program], last.  Callers: the stage after Infer and
   the tests. *)

type error = Match_check_types.error

let max_depth = 100_000

let max_steps = 20_000_000

let max_refusals = 100

(* A bound the check passed, at the match it was checking: it ends the
   walk. *)
exception Beyond of error

(* The simplified patterns *)

type shape = Tuple_shape | Record_shape of Types.label list

(* The type of a literal column: it says how many values the column has
   and which values a missing example is drawn from. *)
type literal_type = Integer_type of Types.integer | Char_type | String_type

(* A literal's value; an integer is never negative zero, so [~0] and [0]
   are one value. *)
type literal =
  | Integer of { negative : bool; magnitude : Int64.t }
  | Character of Source_text.character
  | Text of Source_text.t

type head =
  | Head_constructor of Constructor.t
  | Head_product of { shape : shape; arity : int }
  | Head_literal of { value : literal; literal_type : literal_type }
  | Head_bits of bits
      (** a bit pattern; the abstract values of a bit column are no heads
          of a signature, so [useful_bits] judges such a column *)
  | Head_bit_value of bit_value
      (** a value of a bit column in an example, by its length *)

(* A bit pattern as the check reads it: the lengths it admits and the tests
   it makes besides (Bit_test), with [unit_bits] the unit of the subject's
   type, 8 for [bytes] and 1 for [bits], whose lengths are its multiples.
   Each test may pass or fail on any subject, apart from its length and
   from every other test, except that the same test gives the same answer
   in every clause.  A pattern thus matches a subject of a length it
   admits on which its tests all pass. *)
and bits = {
  unit_bits : int;
  lengths : Bit_test.lengths;
  pattern : Bit_test.t option;
      (** [None] for the whole column, which makes no test *)
}

(* A subject of [length] bits on which only the tests a vector's pattern
   makes pass; [tested]: the rows would match it, were every test to
   pass. *)
and bit_value = { length : int; value_unit : int; tested : bool }

(* A [Node] has as many [args] as its head takes ([arity]). *)
type pattern = Any | Node of { head : head; args : pattern list }

(* The heads of one column against the heads its type has. *)
type signature =
  | Complete of head list  (** every head of the type, in order *)
  | Incomplete of pattern  (** a value no head of the column matches *)

(* What the walk of one program keeps: the steps left, and the refusals
   found so far, the last first. *)
type state = { mutable steps_left : int; mutable found : error list }

(* The check of one match, at [span]. *)
type cx = { state : state; span : Span.t }

let beyond_at span bound =
  raise (Beyond { span; problem = Beyond_bound bound })

let beyond cx bound = beyond_at cx.span bound

let report cx span problem =
  if List.compare_length_with cx.state.found max_refusals >= 0 then
    beyond_at span Too_many_refusals;
  cx.state.found <- { span; problem } :: cx.state.found

let step cx count =
  if cx.state.steps_left < count then beyond cx Too_much_work;
  cx.state.steps_left <- cx.state.steps_left - count

(* Heads *)

let arity = function
  | Head_constructor constructor -> if constructor.has_argument then 1 else 0
  | Head_product { arity; _ } -> arity
  | Head_literal _ | Head_bits _ | Head_bit_value _ -> 0

let literal_rank = function
  | Integer _ -> 0
  | Character _ -> 1
  | Text _ -> 2

let compare_literal a b =
  match (a, b) with
  | Integer a, Integer b -> (
      match Bool.compare a.negative b.negative with
      | 0 -> Int64.unsigned_compare a.magnitude b.magnitude
      | order -> order)
  | Character a, Character b -> Source_text.compare_character a b
  | Text a, Text b -> Source_text.compare a b
  | (Integer _ | Character _ | Text _), _ ->
      Int.compare (literal_rank a) (literal_rank b)

module Literal_set = Set.Make (struct
  type t = literal

  let compare = compare_literal
end)

(* The heads of one column share a type, so they are of one kind. *)
let compare_head cx a b =
  match (a, b) with
  | Head_constructor a, Head_constructor b -> Int.compare a.index b.index
  | Head_product _, Head_product _ -> 0
  | Head_literal a, Head_literal b -> compare_literal a.value b.value
  | (Head_bits _ | Head_bit_value _), _ ->
      Internal_error.at cx.span "a bit pattern among the heads of a signature"
  | (Head_constructor _ | Head_product _ | Head_literal _), _ ->
      Internal_error.at cx.span "patterns of different kinds in one column"

let wildcards count = List.init count (fun _ -> Any)

let wildcard_node head = Node { head; args = wildcards (arity head) }

(* Simplification *)

let integer ~negative ~magnitude =
  let negative = negative && not (Int64.equal magnitude 0L) in
  Integer { negative; magnitude }

(* A decided integer within the range of its type, as a sign and a
   magnitude of at most 64 bits. *)
let integer_value value =
  let negative = Exact.compare value Exact.zero < 0 in
  let magnitude =
    Exact.low_bits (if negative then Exact.negate value else value)
  in
  integer ~negative ~magnitude

let literal_value cx : Typed_tree.literal -> literal = function
  | Integer_value { value; at = _ } -> integer_value value
  | Char_value character -> Character character
  | String_value text -> Text text
  | Float_value _ ->
      Internal_error.at cx.span "a float literal pattern after typing"

let literal_type cx ty =
  match Types.view ty with
  | Constructed { tycon = Builtin Char; _ } -> Char_type
  | Constructed { tycon = Builtin (Integer integer); _ } -> Integer_type integer
  | Constructed { tycon = Builtin String; _ } -> String_type
  | Constructed
      {
        tycon =
          Builtin
            ( Float _ | Bool | List | Option | Result | Ref | Array | Vector
            | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ )
        | Datatype _ | Abstract _;
        _;
      }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at cx.span "a literal pattern of a type without literals"

let pair first second =
  Node
    { head = Head_product { shape = Tuple_shape; arity = 2 };
      args = [ first; second ] }

let nil = Node { head = Head_constructor Constructor.nil; args = [] }

let cons first tail =
  Node { head = Head_constructor Constructor.cons; args = [ pair first tail ] }

(* [[p1, ..., pn]] is [p1 :: ... :: pn :: nil]. *)
let list_pattern elements =
  List.fold_left (fun tail element -> cons element tail) nil (List.rev elements)

(* A record type's shape and width: a record type's labels, in the type's
   order, name its fields in an example. *)
let record_shape cx ty =
  match Types.view ty with
  | Record fields ->
      let labels = List.map (fun (field : Types.field) -> field.label) fields in
      (Record_shape labels, List.length labels)
  | Tuple components -> (Tuple_shape, List.length components)
  | Variable _ | Constructed _ | Function _ ->
      Internal_error.at cx.span "a record pattern of a type without fields"

(* The unit of a bit subject's lengths: whole bytes for [bytes], bits for
   [bits]. *)
let unit_bits cx ty =
  match Types.view ty with
  | Constructed { tycon = Builtin Bytes; _ } -> 8
  | Constructed { tycon = Builtin Bits; _ } -> 1
  | Constructed
      {
        tycon =
          Builtin
            ( Float _ | Bool | List | Option | Result | Ref | Array | Vector
            | Char | Integer _ | String | Pid | Mailbox | Service | Reply_to | Device | Kind _ )
        | Datatype _ | Abstract _;
        _;
      }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at cx.span "a bit pattern of a type that is no bit string"

let rec simplify cx (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_bind _ -> Any
  | Pat_as { pat; _ } -> simplify cx pat
  | Pat_literal literal ->
      let value = literal_value cx literal in
      let literal_type = literal_type cx pat.ty in
      Node { head = Head_literal { value; literal_type }; args = [] }
  | Pat_con { con; arg } ->
      Node { head = Head_constructor con; args = constructor_args cx arg }
  | Pat_tuple pats -> product cx Tuple_shape pats
  | Pat_record fields -> record cx pat.ty fields
  | Pat_list pats -> list_pattern (List.map (simplify cx) pats)
  | Pat_bits pattern ->
      let pattern = Bit_test.read pattern in
      let unit_bits = unit_bits cx pat.ty in
      let lengths = Bit_test.lengths pattern in
      Node
        { head = Head_bits { unit_bits; lengths; pattern = Some pattern };
          args = [] }

and constructor_args cx = function
  | None -> []
  | Some arg -> [ simplify cx arg ]

and product cx shape pats = product_node shape (List.map (simplify cx) pats)

and product_node shape args =
  Node { head = Head_product { shape; arity = List.length args }; args }

(* A record pattern's fields in its type's label order, which every row of
   a column shares; a field a pattern with [...] leaves out matches any
   value. *)
and record cx ty fields =
  let shape, width = record_shape cx ty in
  (* A pattern with [...] may stand for a much wider type: each field is
     a step, so its width is paid for. *)
  step cx width;
  let args = Array.make width Any in
  List.iter
    (fun { Typed_tree.label = position; value } ->
      args.(position) <- simplify cx value)
    fields;
  product_node shape (Array.to_list args)

(* Signatures *)

(* The first index from [expected] up that [heads], constructors sorted by
   index without repeats, do not hold. *)
let rec first_absent expected = function
  | Head_constructor head :: rest when head.index = expected ->
      first_absent (expected + 1) rest
  | []
  | ( Head_constructor _ | Head_product _ | Head_literal _ | Head_bits _
    | Head_bit_value _ )
    :: _ ->
      expected

(* [heads] are every constructor of the type exactly when none is absent
   from them; the one missing is built alone, so the cost is that of the
   heads, which the rows read paid for, whatever the datatype's size. *)
let constructor_signature constructor heads =
  match Constructor.sibling constructor (first_absent 0 heads) with
  | None -> Complete heads
  | Some missing -> Incomplete (wildcard_node (Head_constructor missing))

let character cx ordinal =
  if ordinal < 0 || ordinal > 255 then
    Internal_error.at cx.span "a character beyond the 256";
  Source_text.character (Char.chr ordinal)

let text cx bytes =
  match Source_text.of_utf_8 bytes with
  | Some text -> text
  | None -> Internal_error.at cx.span "a generated text that is not UTF-8"

(* The candidate example [index] of [literal_type]: a value of the type,
   distinct for distinct indexes below the type's count, so the first
   [n + 1] hold one that [n] values do not.  An integer type's candidates
   are 0 up to its largest value, then ~1, ~2 and on to its smallest. *)
let candidate cx literal_type index =
  match literal_type with
  | Integer_type integer_type ->
      let { Types.positive_limit; _ } = Types.integer_range integer_type in
      let index = Int64.of_int index in
      if Int64.unsigned_compare index positive_limit <= 0 then
        integer ~negative:false ~magnitude:index
      else integer ~negative:true ~magnitude:(Int64.sub index positive_limit)
  | Char_type -> Character (character cx index)
  | String_type ->
      Text (text cx (if index = 0 then "" else Int.to_string (index - 1)))

let rec first_missing cx literal_type present index =
  step cx 1;
  let value = candidate cx literal_type index in
  if Literal_set.mem value present then
    first_missing cx literal_type present (index + 1)
  else value

let literal_of_head cx = function
  | Head_literal { value; _ } -> value
  | Head_constructor _ | Head_product _ | Head_bits _ | Head_bit_value _ ->
      Internal_error.at cx.span "patterns of different kinds in one column"

(* How many values a literal type has: an integer type of [bits] bits has
   2^bits.  A count that does not fit an OCaml int (a 64-bit type's, and
   a 32-bit type's on a 32-bit OCaml) counts as unbounded: no match lists
   that many literals. *)
let cardinality = function
  | Integer_type integer ->
      let { Types.bits; _ } = Types.integer_form integer in
      if bits < Sys.int_size then Some (1 lsl bits) else None
  | Char_type -> Some 256
  | String_type -> None

let covers literal_type count =
  match cardinality literal_type with
  | Some size -> count >= size
  | None -> false

let literal_signature cx literal_type heads =
  if covers literal_type (List.length heads) then Complete heads
  else
    let present = Literal_set.of_list (List.map (literal_of_head cx) heads) in
    let value = first_missing cx literal_type present 0 in
    Incomplete (Node { head = Head_literal { value; literal_type }; args = [] })

(* Classifies [heads], a column's distinct heads, sorted.  Finding a
   literal no head holds is a search, so this classifier charges its steps
   to the budget and may refuse there. *)
let signature cx heads =
  match heads with
  | [] -> Incomplete Any
  | (Head_product _ as head) :: _ -> Complete [ head ]
  | Head_constructor constructor :: _ ->
      constructor_signature constructor heads
  | Head_literal { value = _; literal_type } :: _ ->
      literal_signature cx literal_type heads
  | (Head_bits _ | Head_bit_value _) :: _ ->
      Internal_error.at cx.span "a bit pattern among the heads of a signature"

(* Matrices *)

let short_row cx = Internal_error.at cx.span "a row shorter than its vector"

let first_head cx = function
  | [] -> short_row cx
  | Any :: _ -> None
  | Node { head; _ } :: _ -> Some head

let column_heads cx rows =
  List.filter_map (first_head cx) rows |> List.sort_uniq (compare_head cx)

(* A row of [specialize], or [None] where the row's first column holds
   another head than [head]. *)
let specialized_row cx head count = function
  | [] -> short_row cx
  | Any :: rest -> Some (wildcards count @ rest)
  | Node node :: rest ->
      if compare_head cx node.head head = 0 then Some (node.args @ rest)
      else None

(* The rows that match a value of [head], with that value's arguments in
   place of its column. *)
let specialize cx head rows =
  let count = arity head in
  step cx (List.length rows * (1 + count));
  List.filter_map (specialized_row cx head count) rows

(* The rows that match whatever value the first column holds, without that
   column. *)
let default cx rows =
  let default_row = function
    | [] -> short_row cx
    | Any :: rest -> Some rest
    | Node _ :: _ -> None
  in
  List.filter_map default_row rows

(* The inverse of specialization on an example: [head]'s arguments
   become one value of [head], before the rest of the vector. *)
let rebuild cx head example =
  let rec split count taken rest =
    match (count, rest) with
    | 0, _ -> Node { head; args = List.rev taken } :: rest
    | _, [] -> Internal_error.at cx.span "an example shorter than its vector"
    | _, pattern :: rest -> split (count - 1) (pattern :: taken) rest
  in
  split (arity head) [] example

(* Bit columns *)

let admits (bits : bits) length =
  length mod bits.unit_bits = 0
  &&
  match bits.lengths with
  | Exactly exact -> length = exact
  | At_least least -> length >= least

(* [bits]' tests all pass on a subject where [wanted]'s do and no other. *)
let tests_within cx (bits : bits) ~(wanted : bits) =
  match (bits.pattern, wanted.pattern) with
  | None, _ -> true
  | Some pattern, None -> not (Bit_test.tested pattern)
  | Some pattern, Some among ->
      step cx (Bit_test.size pattern + Bit_test.size among);
      Bit_test.within pattern ~among

(* The lengths that stand for all that [wanted] admits against [cells]:
   whether a pattern admits a length changes only at its least length or
   on either side of its one length, so the least multiple of the unit
   from each such bound that [wanted] admits is one of each class of
   lengths that every pattern admits alike, smallest first. *)
let candidate_lengths (wanted : bits) cells =
  let bounds (bits : bits) =
    match bits.lengths with
    | Exactly exact -> [ exact; exact + 1 ]
    | At_least least -> [ least ]
  in
  let unit = wanted.unit_bits in
  List.concat_map bounds (wanted :: cells)
  |> List.map (fun bound -> (bound + unit - 1) / unit * unit)
  |> List.filter (admits wanted)
  |> List.sort_uniq Int.compare

let bit_cell = function
  | Node { head = Head_bits bits; _ } :: _ -> Some bits
  | []
  | Any :: _
  | Node
      {
        head =
          ( Head_constructor _ | Head_product _ | Head_literal _
          | Head_bit_value _ );
        _;
      }
    :: _ ->
      None

(* A row that matches a subject of [length] bits in its first column, on
   which only [wanted]'s tests pass, without that column; with [wanted]
   [None], on which every test passes. *)
let bit_row cx ~wanted length = function
  | [] -> short_row cx
  | Any :: rest -> Some rest
  | Node { head = Head_bits bits; _ } :: rest ->
      let passes =
        match wanted with
        | None -> true
        | Some wanted -> tests_within cx bits ~wanted
      in
      if admits bits length && passes then Some rest else None
  | Node
      {
        head =
          ( Head_constructor _ | Head_product _ | Head_literal _
          | Head_bit_value _ );
        _;
      }
    :: _ ->
      Internal_error.at cx.span "patterns of different kinds in one column"

let or_else first next =
  match first with
  | Some _ -> first
  | None -> next ()

(* [useful cx ~depth rows vector] is a vector of values that [vector]
   matches and no row of [rows] does, written as patterns, or [None] if
   some row matches every value [vector] matches: Maranget's U, answering
   with the example of his I.  With no rows left the search still goes on
   to the end of the vector, since a bit pattern may match no value: one
   that admits no length of its subject's type. *)
let rec useful cx ~depth rows vector =
  if depth > max_depth then beyond cx Too_deep;
  step cx (1 + List.length rows);
  match (rows, vector) with
  | [], [] -> Some []
  | _ :: _, [] -> None
  | _, Any :: rest -> useful_any cx ~depth rows rest
  | _, Node { head = Head_bits wanted; _ } :: rest ->
      useful_bits cx ~depth ~wanted rows rest
  | ( _,
      Node
        {
          head =
            ( Head_constructor _ | Head_product _ | Head_literal _
            | Head_bit_value _ ) as head;
          args;
        }
      :: rest ) ->
      useful_head cx ~depth head rows (args @ rest)

(* The vector's first column holds a value of [head]: only the rows that
   match one can match the vector. *)
and useful_head cx ~depth head rows vector =
  let specialized = specialize cx head rows in
  Option.map (rebuild cx head) (useful cx ~depth:(depth + 1) specialized vector)

(* The vector's first column is a wildcard.  If the column's heads are all
   its type has, an example holds one of them; otherwise a value no head
   matches makes one with an example for the rows that have a wildcard
   there. *)
and useful_any cx ~depth rows rest =
  match List.find_map bit_cell rows with
  | Some { unit_bits; _ } ->
      let wanted = { unit_bits; lengths = At_least 0; pattern = None } in
      useful_bits cx ~depth ~wanted rows rest
  | None -> (
      match signature cx (column_heads cx rows) with
      | Complete heads -> first_useful cx ~depth heads rows rest
      | Incomplete missing ->
          let defaulted = useful cx ~depth:(depth + 1) (default cx rows) rest in
          Option.map (fun example -> missing :: example) defaulted)

(* The vector's first column is a bit column holding [wanted], a pattern or
   every subject.  A subject on which only [wanted]'s tests pass is matched
   by the fewest rows, so it is the one to look for an example at; its
   length is tried at one length of each class [candidate_lengths]
   gives.  An example found is [tested] when the rows that admit its
   length would cover the rest of it, were every test to pass. *)
and useful_bits cx ~depth ~wanted rows rest =
  let cells = List.filter_map bit_cell rows in
  let at_length length =
    step cx (List.length rows);
    let matching = List.filter_map (bit_row cx ~wanted:(Some wanted) length) rows in
    let example value_unit example =
      let passing = List.filter_map (bit_row cx ~wanted:None length) rows in
      let tested =
        Option.is_none (useful cx ~depth:(depth + 1) passing rest)
      in
      Node { head = Head_bit_value { length; value_unit; tested }; args = [] }
      :: example
    in
    Option.map
      (example wanted.unit_bits)
      (useful cx ~depth:(depth + 1) matching rest)
  in
  List.find_map at_length (candidate_lengths wanted cells)

and first_useful cx ~depth heads rows rest =
  match heads with
  | [] -> None
  | head :: others ->
      let vector = wildcards (arity head) @ rest in
      or_else (useful_head cx ~depth head rows vector) (fun () ->
          first_useful cx ~depth others rows rest)

(* Examples: patterns written as SML source, cut short after
   [max_printed_nodes] nodes. *)

let max_printed_nodes = 40

type printer = {
  buffer : Buffer.t;
  mutable nodes_left : int;
  printer_span : Span.t;
}

(* Where a pattern stands, which decides whether it needs parentheses. *)
type position =
  | Argument  (** of a constructor, or one of several clause parameters *)
  | Cons_left  (** the left operand of [::] *)
  | Anywhere  (** a component, a field, the right operand of [::], all *)

let needs_parentheses ~infix = function
  | Argument -> true
  | Cons_left -> infix
  | Anywhere -> false

let add printer text = Buffer.add_string printer.buffer text

let parenthesized printer needed print =
  if needed then add printer "(";
  print ();
  if needed then add printer ")"

(* [items], each by [print_item], between [separator]s, ending with [...]
   once the printer has no nodes left. *)
let rec print_sequence printer ~separator print_item = function
  | [] -> ()
  | [ item ] -> print_item item
  | item :: rest when printer.nodes_left > 0 ->
      print_item item;
      add printer separator;
      print_sequence printer ~separator print_item rest
  | _ :: _ -> add printer "..."

let literal_text = function
  | Integer { negative; magnitude } ->
      Printf.sprintf "%s%Lu" (if negative then "~" else "") magnitude
  | Character character ->
      Printf.sprintf "#\"%s\"" (Source_text.escaped_character character)
  | Text text -> Printf.sprintf "\"%s\"" (Source_text.escaped text)

let is_constructor wanted = function
  | Head_constructor constructor -> Constructor.equal constructor wanted
  | Head_product _ | Head_literal _ | Head_bits _ | Head_bit_value _ -> false

(* The two components of the argument of [::]; an example may hold a
   wildcard for the whole pair. *)
let pair_parts = function
  | Any -> Some (Any, Any)
  | Node { head = Head_product _; args = [ first; tail ] } -> Some (first, tail)
  | Node { head = Head_product _; args = [] | [ _ ] | _ :: _ :: _ :: _ }
  | Node
      {
        head =
          Head_constructor _ | Head_literal _ | Head_bits _ | Head_bit_value _;
        _;
      }
    ->
      None

let cons_parts = function
  | Node { head; args = [ arg ] } when is_constructor Constructor.cons head ->
      pair_parts arg
  | Any | Node _ -> None

let is_nil = function
  | Node { head; _ } -> is_constructor Constructor.nil head
  | Any -> false

(* The elements of a chain of [::], and the pattern that ends it. *)
let rec chain elements pattern =
  match cons_parts pattern with
  | Some (first, tail) -> chain (first :: elements) tail
  | None -> (List.rev elements, pattern)

(* An example record's labels with its arguments, one for each label. *)
let rec fields printer labels args =
  match (labels, args) with
  | [], [] -> []
  | label :: labels, arg :: args -> (label, arg) :: fields printer labels args
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at printer.printer_span "a record example without a field"

(* A bit string by its length: [<<>>] when empty, else as many units of
   its type as it has. *)
let bit_value_text { length; value_unit; tested = _ } =
  if length = 0 then "<<>>"
  else if value_unit = 8 then Printf.sprintf "<<_:bytes(%d)>>" (length / 8)
  else Printf.sprintf "<<_:bits(%d)>>" length

let rec print printer position pattern =
  printer.nodes_left <- printer.nodes_left - 1;
  if printer.nodes_left < 0 then add printer "..."
  else print_pattern printer position pattern

and print_pattern printer position = function
  | Any -> add printer "_"
  | Node { head; args } -> print_node printer position head args

and print_node printer position head args =
  match head with
  | Head_literal { value; _ } -> add printer (literal_text value)
  | Head_bit_value value -> add printer (bit_value_text value)
  | Head_bits _ ->
      Internal_error.at printer.printer_span "a bit pattern in an example"
  | Head_product { shape = Tuple_shape; _ } -> print_tuple printer args
  | Head_product { shape = Record_shape labels; _ } ->
      print_record printer labels args
  | Head_constructor constructor ->
      print_constructed printer position constructor args

and print_tuple printer args =
  add printer "(";
  print_sequence printer ~separator:", " (print printer Anywhere) args;
  add printer ")"

and print_record printer labels args =
  add printer "{";
  print_sequence
    printer
    ~separator:", "
    (print_field printer)
    (fields printer labels args);
  add printer "}"

and print_field printer (label, arg) =
  add printer (Types.printed_name label);
  add printer " = ";
  print printer Anywhere arg

and print_constructed printer position constructor args =
  if Constructor.equal constructor Constructor.nil then add printer "[]"
  else if Constructor.equal constructor Constructor.cons then
    let pattern = Node { head = Head_constructor constructor; args } in
    print_list printer position pattern
  else print_applied printer position constructor args

(* [[a, b]] when the chain ends with [nil], [a :: b :: t] otherwise. *)
and print_list printer position pattern =
  let elements, last = chain [] pattern in
  if is_nil last then begin
    add printer "[";
    print_sequence printer ~separator:", " (print printer Anywhere) elements;
    add printer "]"
  end
  else
    parenthesized printer (needs_parentheses ~infix:true position) (fun () ->
        print_sequence
          printer
          ~separator:" :: "
          (print printer Cons_left)
          elements;
        add printer " :: ";
        print printer Anywhere last)

and print_applied printer position constructor args =
  let name = Types.printed_name constructor.name in
  match args with
  | [] -> add printer name
  | [ arg ] ->
      parenthesized printer (needs_parentheses ~infix:false position) (fun () ->
          add printer name;
          add printer " ";
          print printer Argument arg)
  | _ :: _ :: _ ->
      Internal_error.at printer.printer_span "a constructor of two arguments"

(* The parameters of a clause as its head writes them: one alone as any
   pattern, several each as an argument. *)
let print_parameters printer = function
  | [ parameter ] -> print printer Anywhere parameter
  | parameters ->
      print_sequence printer ~separator:" " (print printer Argument) parameters

(* The example of a non-exhaustive match: one value, or the parameters of
   a function's clauses. *)
let example_text cx example =
  let printer =
    { buffer = Buffer.create 64;
      nodes_left = max_printed_nodes;
      printer_span = cx.span }
  in
  print_parameters printer example;
  Buffer.contents printer.buffer

(* [pattern] holds a bit string that a pattern admits by its length and
   fails on only by a test. *)
let rec has_tested_bits = function
  | Any -> false
  | Node { head = Head_bit_value { tested; _ }; _ } -> tested
  | Node
      {
        head =
          Head_constructor _ | Head_product _ | Head_literal _ | Head_bits _;
        args;
      } ->
      List.exists has_tested_bits args

(* Checks *)

(* A match is exhaustive when a vector of wildcards, one for each column,
   is not useful for its rows. *)
let check_exhaustive cx construct ~width rows =
  match useful cx ~depth:0 rows (wildcards width) with
  | None -> ()
  | Some example ->
      let tested = List.exists has_tested_bits example in
      let example = example_text cx example in
      report cx cx.span (Not_exhaustive { construct; example; tested })

(* One rule or clause of a match: its row of patterns, its span, whether
   it has a guard, and the rule or clause itself. *)
type 'item row = {
  patterns : pattern list;
  row_span : Span.t;
  guarded : bool;
  item : 'item;
}

(* A guarded row may fail on any value its patterns match, as its guard
   may be false there, so only the unguarded rows cover: the match is
   exhaustive when they are, and a row is redundant when it is not useful
   for the unguarded rows before it. *)
let covering rows =
  List.filter_map
    (fun row -> if row.guarded then None else Some row.patterns)
    rows

let check_rows_exhaustive cx construct ~width rows =
  check_exhaustive cx construct ~width (covering rows)

(* A row is redundant when it is not useful for the covering rows before
   it.  [inside] checks each rule or clause after its row, in source
   order.  A redundant row stays out of the rows the next ones are
   checked against: it matches only values the rows before it match, so
   leaving it out changes no answer and saves steps; so does a guarded
   row, which covers nothing. *)
let check_redundancy cx problem ~inside rows =
  let check earlier row =
    let earlier =
      match useful cx ~depth:0 earlier row.patterns with
      | None ->
          report cx row.row_span problem;
          earlier
      | Some _ when row.guarded -> earlier
      | Some _ -> row.patterns :: earlier
    in
    inside row.item;
    earlier
  in
  ignore (List.fold_left check [] rows : pattern list list)

(* The walk *)

let rec check_exp state (exp : Typed_tree.exp) =
  match exp.desc with
  | Literal _ | Var _ | Con _ | Operation _ -> ()
  | Tuple exps | Sequence exps | List exps -> List.iter (check_exp state) exps
  | Select { record; _ } -> check_exp state record
  | Record fields -> List.iter (check_field state) fields
  | Let { decs; body } ->
      List.iter (check_dec state) decs;
      check_exp state body
  | Apply { func; arg } -> List.iter (check_exp state) [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } ->
      List.iter (check_exp state) [ left; right ]
  | If { condition; consequent; alternative } ->
      List.iter (check_exp state) [ condition; consequent; alternative ]
  | While { condition; body } -> List.iter (check_exp state) [ condition; body ]
  | Case { subject; rules; written } ->
      check_rules state
        (case_construct exp.span written rules)
        ~subject:(Some subject) rules
  | Fn rules ->
      check_rules state (exp.span, Match_check_types.Rules) ~subject:None
        rules
  | Region_block { limit; body; region = _ } ->
      check_exp state limit;
      check_exp state body
  | At { exp; _ } -> check_exp state exp
  | Build { destination; segments } ->
      List.iter (check_exp state)
        (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; on_done; on_need; on_bad; _ } ->
      (* Its layout is no match: an input it does not take reaches the
         `Need` or the `Bad` arm. *)
      List.iter (check_exp state) [ subject; on_done; on_need; on_bad ]

and check_field state (field : (_, Typed_tree.exp) Typed_tree.field) =
  check_exp state field.value

(* What a refusal of a [case]'s rules names, and where: a [case] at its
   span; a [val*] at its pattern, the [Ok] rule's, as a [val] is refused
   at its pattern, since its [Err] rule matches every [Err]. *)
and case_construct span (written : Typed_tree.written_case) rules =
  match (written, rules) with
  | Case_expression, _ -> (span, Match_check_types.Rules)
  | Val_star_declaration, (ok_rule : Typed_tree.rule) :: _ ->
      (ok_rule.pat.span, Val_star_pattern)
  | Val_star_declaration, [] ->
      Internal_error.at span "a val* without its rules"

(* The rules of a [case] or [fn], then the matches of its [subject], which
   follows the [case] keyword or a [val*] pattern, then each rule and the
   matches in its body; [construct] is what a refusal names. *)
and check_rules state (span, construct) ~subject rules =
  let cx = { state; span } in
  let row (rule : Typed_tree.rule) =
    {
      patterns = [ simplify cx rule.pat ];
      row_span = rule.pat.span;
      guarded = Option.is_some rule.guard;
      item = rule;
    }
  in
  let rows = List.map row rules in
  check_rows_exhaustive cx construct ~width:1 rows;
  Option.iter (check_exp state) subject;
  check_redundancy cx Redundant_rule rows
    ~inside:(fun (rule : Typed_tree.rule) ->
      Option.iter (check_exp state) rule.guard;
      check_exp state rule.body)

and check_dec state (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings -> List.iter (check_val_binding state) bindings
  | Fun { functions; _ } -> List.iter (check_function state) functions
  | Datatype _ -> ()
  | Local { hidden; visible } -> List.iter (check_dec state) (hidden @ visible)

(* A [val] pattern must match every value of its definition. *)
and check_val_binding state (binding : Typed_tree.val_binding) =
  let cx = { state; span = binding.pattern.span } in
  check_exhaustive cx Val_pattern ~width:1 [ [ simplify cx binding.pattern ] ];
  check_exp state binding.definition

(* The clauses of one function, a row of its parameters each, then each
   clause and the matches in its body. *)
and check_function state (binding : Typed_tree.function_binding) =
  let first =
    match binding.clauses with
    | first :: _ -> first
    | [] -> Internal_error.unlocated "a function without clauses"
  in
  let cx = { state; span = first.span } in
  let row (clause : Typed_tree.clause Ast.node) =
    {
      patterns = List.map (simplify cx) clause.desc.params;
      row_span = clause.span;
      guarded = Option.is_some clause.desc.clause_guard;
      item = clause;
    }
  in
  let rows = List.map row binding.clauses in
  check_rows_exhaustive cx Clauses ~width:(List.length first.desc.params) rows;
  check_redundancy cx Redundant_clause rows
    ~inside:(check_clause_body state)

and check_clause_body state (clause : Typed_tree.clause Ast.node) =
  List.iter (check_exp state) (Typed_tree_walk.clause_exps clause.desc)

(* The refusals in the order the walk found them, which is source order,
   and a bound's last. *)
let program typed =
  let state = { steps_left = max_steps; found = [] } in
  let found =
    match List.iter (check_dec state) typed with
    | () -> state.found
    | exception Beyond bound -> bound :: state.found
  in
  match List.rev found with [] -> Ok () | refusals -> Error refusals

type checked = Infer.closed

let closed (closed : Infer.closed) =
  Result.map (fun () -> closed) (program closed.typed)

let closed_program checked = checked

(* Diagnostics *)

let bound_text : Match_check_types.bound -> string = function
  | Too_deep ->
      Printf.sprintf
        "the patterns of this match are too large to check: the search for \
         an unmatched value goes more than %d levels deep"
        max_depth
  | Too_much_work ->
      Printf.sprintf
        "the matches of this program up to this one take more than %d steps \
         to check: they have too many cases"
        max_steps
  | Too_many_refusals ->
      Printf.sprintf
        "the check of this program's matches stops here: it has reported \
         %d refusals before this one"
        max_refusals

(* After an example that only a bit pattern's tests leave unmatched: why,
   and for a [case], [fn] or function, what covers it. *)
let tested_text ~tested ~cover =
  if not tested then ""
  else
    " (the patterns that admit its length test what it holds or a size \
     read from it, and such a test may fail"
    ^ (if cover = "" then "" else ": " ^ cover ^ " covers it")
    ^ ")"

let problem_text : Match_check_types.problem -> string = function
  | Not_exhaustive { construct = Rules; example; tested } ->
      "this match is not exhaustive: no rule matches " ^ example
      ^ tested_text ~tested ~cover:"a last rule such as `_`"
  | Not_exhaustive { construct = Clauses; example; tested } ->
      "the clauses of this function are not exhaustive: no clause matches "
      ^ example
      ^ tested_text ~tested ~cover:"a last clause of wildcards"
  | Not_exhaustive { construct = Val_pattern; example; tested } ->
      "this val pattern does not match every value: it does not match "
      ^ example ^ tested_text ~tested ~cover:""
      ^ "; match the value with case instead"
  | Not_exhaustive { construct = Val_star_pattern; example; tested } ->
      "this val* pattern does not match every value its `Ok` can hold: it \
       does not match "
      ^ example ^ tested_text ~tested ~cover:""
      ^ "; match the result with case instead"
  | Redundant_rule ->
      "this rule is redundant: the rules before it match every value it \
       matches"
  | Redundant_clause ->
      "this clause is redundant: the clauses before it match all the \
       arguments it matches"
  | Beyond_bound bound -> bound_text bound

let describe ({ span; problem } : error) =
  Printf.sprintf "%s: %s" (Span.describe span) (problem_text problem)
