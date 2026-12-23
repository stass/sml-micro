(* Asm: instruction text as a code section.

   The text is lines; each holds at most one instruction, in the spelling
   that Dis writes (see its header).  Blanks (spaces and tabs) may stand
   between tokens, a comma may have blanks on either side, and a semicolon
   starts a comment that runs to the end of the line.  Nothing else varies:
   mnemonics are written as the instruction table writes them, a number
   has no leading zero, and a delta has its sign, so each instruction has
   one spelling up to blanks and comments.  There is no syntax for the WIDE
   prefix: Instruction.encode writes one when an operand needs it.

   Each line is read in three steps: [tokens] splits it into words and
   commas, ending at a stray character if there is one; [read_instruction]
   takes the mnemonic and then the operands of its opcode, in order, each
   checked against its range as it is read ([operand_value]), so the error
   reported is the leftmost on its line; [build] makes the instruction.
   The first error stops the assembly: one exception, [Failed], raised
   where the error is found and caught once in [assemble].

   Bounds: the code has at most Image.max_code_units units, the image
   format's bound.  Work and memory are linear in the text: lines are read
   one at a time, and a line yields at most one token more than the longest
   instruction has, the one that is reported as unexpected.

   Entry point: [assemble].  Callers: Cli; tests. *)

type problem =
  | Unexpected_character
  | Expected_mnemonic
  | Expected of Instruction.operand
  | Out_of_range of Instruction.operand
  | Expected_comma
  | Expected_end_of_line
  | Code_too_large

type position = { line : int; column : int }

type error = { at : position; problem : problem }

exception Failed of error

(* A stray is a character that no token holds; the line's tokens end with
   it, and reading reports it when it reaches it. *)
type token_kind =
  | Word
  | Comma
  | Stray

type token = { kind : token_kind; text : string; start : position }

(* The value of each operand as written, and where; a field the opcode does
   not use keeps 0 and the place of the mnemonic, and Instruction.make never
   asks for it. *)
type written = { value : int; place : position }

type written_operands = {
  a : written;
  b : written;
  imm : written;
  index : written;
}

(* The text of a code section in the spelling of Dis takes at most this many
   bytes per unit, newlines included; a test checks every instruction. *)
let source_bytes_per_unit = 17

let max_source_bytes = source_bytes_per_unit * Image.max_code_units

(* More digits than any operand's range needs, and few enough that the
   value cannot overflow; a longer number is out of range. *)
let max_digits = 9

(* An instruction is its mnemonic, its operands and a comma between each
   two of them. *)
let max_tokens =
  let count opcode = 2 * List.length (Instruction.operands opcode) in
  let longer most opcode = max most (count opcode) in
  List.fold_left longer 1 Isa.opcode_list

let fail at problem = raise (Failed { at; problem })

let is_blank c = Char.equal c ' ' || Char.equal c '\t'

let is_word_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '+' | '-' -> true
  | _ -> false

let word_end text first =
  let stop = ref first in
  while !stop < String.length text && is_word_char text.[!stop] do
    incr stop
  done;
  !stop

(* The tokens of one line, up to its comment or a stray, and at most
   max_tokens + 1 of them. *)
let tokens ~line text =
  let at i = { line; column = i + 1 } in
  let rec scan i found count =
    if i >= String.length text || count > max_tokens then List.rev found
    else
      let c = text.[i] in
      if Char.equal c ';' then List.rev found
      else if is_blank c then scan (i + 1) found count
      else if Char.equal c ',' then
        let comma = { kind = Comma; text = ","; start = at i } in
        scan (i + 1) (comma :: found) (count + 1)
      else if is_word_char c then
        let stop = word_end text i in
        let spelled = String.sub text i (stop - i) in
        let word = { kind = Word; text = spelled; start = at i } in
        scan stop (word :: found) (count + 1)
      else
        let stray = { kind = Stray; text = ""; start = at i } in
        List.rev (stray :: found)
  in
  scan 0 [] 0

(* Every token but a word, where a word is expected. *)
let not_a_word token expected =
  match token.kind with
  | Stray -> fail token.start Unexpected_character
  | Word | Comma -> fail token.start expected

let opcode_of_mnemonic token =
  let spelled opcode =
    String.equal (Isa.opcode_info opcode).mnemonic token.text
  in
  match (token.kind, List.find_opt spelled Isa.opcode_list) with
  | Word, Some opcode -> opcode
  | Word, None -> fail token.start Expected_mnemonic
  | (Comma | Stray), (Some _ | None) -> not_a_word token Expected_mnemonic

(* How a word reads as a number: decimal digits, no leading zero. *)
type number =
  | Malformed
  | Too_long
  | Value of int

let is_digit c = Char.code c >= Char.code '0' && Char.code c <= Char.code '9'

let decimal digits =
  let length = String.length digits in
  let digit_value acc c = (10 * acc) + Char.code c - Char.code '0' in
  if length = 0 || not (String.for_all is_digit digits) then Malformed
  else if length > 1 && Char.equal digits.[0] '0' then Malformed
  else if length > max_digits then Too_long
  else Value (String.fold_left digit_value 0 digits)

(* The text after its first character, which the caller has seen. *)
let after_first text = String.sub text 1 (String.length text - 1)

let negated = function
  | Value 0 -> Malformed
  | Value v -> Value (-v)
  | (Malformed | Too_long) as number -> number

(* A delta: a sign, then a number; zero is +0 only. *)
let signed text =
  let sign = if String.length text > 0 then Some text.[0] else None in
  match sign with
  | None -> Malformed
  | Some '+' -> decimal (after_first text)
  | Some '-' -> negated (decimal (after_first text))
  | Some _ -> Malformed

(* How a word reads as the operand it stands for.  Quiet: the caller acts on
   the answer. *)
let spelled_value (operand : Instruction.operand) text =
  match operand with
  | Slot_a | Slot_b | Index_slot when String.starts_with ~prefix:"r" text ->
    decimal (after_first text)
  | Slot_a | Slot_b | Index_slot -> Malformed
  | Immediate | Constant | Function | Shape | Descriptor | Need | Word_index | Operation | Width | Displacement ->
    decimal text
  | Delta -> signed text

let operand_value operand token =
  let { Instruction.low; high } = Instruction.range operand in
  match (token.kind, spelled_value operand token.text) with
  | Word, Value value when low <= value && value <= high ->
    { value; place = token.start }
  | Word, (Value _ | Too_long) -> fail token.start (Out_of_range operand)
  | Word, Malformed -> fail token.start (Expected operand)
  | (Comma | Stray), (Value _ | Too_long | Malformed) ->
    not_a_word token (Expected operand)

let with_written found (operand : Instruction.operand) written =
  match operand with
  | Slot_a -> { found with a = written }
  | Slot_b | Immediate -> { found with b = written }
  | Constant | Delta | Function | Shape | Descriptor | Need | Width -> { found with imm = written }
  | Word_index | Index_slot | Operation | Displacement -> { found with index = written }

let written_of found (operand : Instruction.operand) =
  match operand with
  | Slot_a -> found.a
  | Slot_b | Immediate -> found.b
  | Constant | Delta | Function | Shape | Descriptor | Need | Width -> found.imm
  | Word_index | Index_slot | Operation | Displacement -> found.index

(* Before every operand but the first: a comma. *)
let after_separator operand tokens ~end_of_line =
  match tokens with
  | [] -> fail end_of_line (Expected operand)
  | { kind = Comma; _ } :: rest -> rest
  | { kind = Word; start; _ } :: _ -> fail start Expected_comma
  | ({ kind = Stray; _ } as stray) :: _ -> not_a_word stray Expected_comma

let expect_end tokens =
  match tokens with
  | [] -> ()
  | ({ kind = Stray; _ } as stray) :: _ ->
    not_a_word stray Expected_end_of_line
  | ({ kind = Word | Comma; _ } as token) :: _ ->
    fail token.start Expected_end_of_line

(* One operand from the front of [tokens], into [found]. *)
let read_operand operand tokens found ~end_of_line =
  match tokens with
  | [] -> fail end_of_line (Expected operand)
  | token :: rest ->
    (with_written found operand (operand_value operand token), rest)

(* The operands after the first: each behind a comma. *)
let rec read_later expected tokens found ~end_of_line =
  match expected with
  | [] ->
    expect_end tokens;
    found
  | operand :: later ->
    let tokens = after_separator operand tokens ~end_of_line in
    let found, rest = read_operand operand tokens found ~end_of_line in
    read_later later rest found ~end_of_line

let read_operands expected tokens found ~end_of_line =
  match expected with
  | [] ->
    expect_end tokens;
    found
  | operand :: later ->
    let found, rest = read_operand operand tokens found ~end_of_line in
    read_later later rest found ~end_of_line

(* Each value is in range already; Instruction.make checks again for every
   caller, and its answer is reported at the operand it names. *)
let build opcode found =
  let value operand = (written_of found operand).value in
  match Instruction.make opcode value with
  | Ok instruction -> instruction
  | Error operand ->
    fail (written_of found operand).place (Out_of_range operand)

(* The instruction on a line, if it holds one.  A missing operand is
   reported where the line's text ends: at its comment, if it has one. *)
let read_instruction ~line text =
  let text_end =
    match String.index_opt text ';' with
    | Some comment -> comment
    | None -> String.length text
  in
  let end_of_line = { line; column = text_end + 1 } in
  match tokens ~line text with
  | [] -> None
  | first :: rest ->
    let opcode = opcode_of_mnemonic first in
    let unset = { value = 0; place = first.start } in
    let none = { a = unset; b = unset; imm = unset; index = unset } in
    let expected = Instruction.operands opcode in
    Some (build opcode (read_operands expected rest none ~end_of_line))

(* The end of the line that begins at [start]: its newline, or the end of
   the text. *)
let line_end text start =
  match String.index_from_opt text start '\n' with
  | Some newline -> newline
  | None -> String.length text

let assemble_lines text =
  let code = Buffer.create 4096 in
  let units = ref 0 in
  let add_instruction ~line instruction =
    let encoded = Instruction.encode instruction in
    units := !units + List.length encoded;
    if !units > Image.max_code_units then
      fail { line; column = 1 } Code_too_large;
    List.iter (Code_units.add code) encoded
  in
  let start = ref 0 in
  let line = ref 1 in
  while !start <= String.length text do
    let stop = line_end text !start in
    let line_text = String.sub text !start (stop - !start) in
    Option.iter
      (add_instruction ~line:!line)
      (read_instruction ~line:!line line_text);
    start := stop + 1;
    incr line
  done;
  Buffer.contents code

let assemble text =
  match assemble_lines text with
  | exception Failed error -> Error error
  | code -> Ok code

let operand_description operand =
  let { Instruction.low; high } = Instruction.range operand in
  let span =
    Printf.sprintf
      "%s to %s"
      (Dis.operand_text operand low)
      (Dis.operand_text operand high)
  in
  match (operand : Instruction.operand) with
  | Slot_a | Slot_b | Index_slot -> "a slot, " ^ span
  | Immediate -> "a number, " ^ span
  | Constant -> "a constant, " ^ span
  | Delta -> "a delta with its sign, " ^ span
  | Function -> "a function ID, " ^ span
  | Shape -> "a shape ID, " ^ span
  | Descriptor -> "a descriptor number, " ^ span
  | Need -> "the number of a need, " ^ span
  | Operation -> "the number of an operation, " ^ span
  | Word_index -> "a word index, " ^ span
  | Width -> "a window width in bits, " ^ span
  | Displacement -> "a displacement in bits, " ^ span

let problem_text = function
  | Unexpected_character -> "a character that instruction text does not use"
  | Expected_mnemonic -> "expected a mnemonic of the instruction table"
  | Expected operand -> "expected " ^ operand_description operand
  | Out_of_range operand ->
    "out of range: expected " ^ operand_description operand
  | Expected_comma -> "expected a comma"
  | Expected_end_of_line -> "expected the end of the line"
  | Code_too_large ->
    Printf.sprintf "the code exceeds %d code units" Image.max_code_units

let describe { at; problem } =
  Printf.sprintf
    "line %d, column %d: %s"
    at.line
    at.column
    (problem_text problem)
