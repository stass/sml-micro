(* Smlnj_oracle: see the interface.  Data flow: public_bindings reads the
   environment the Basis leaves; check holds it against the
   classification; qualify and compare_parts each write the SML files of
   one run into a fresh directory, run SML/NJ on them through Spawn, and
   read its output with read_answers, the only reader of SML/NJ's text.

   Entry points: public_bindings, read_classification, check, qualify,
   compare_parts.  Callers: test_smlnj (no SML/NJ needed) and
   smlnj_level1 (the run against SML/NJ). *)

(* The Basis's public bindings *)

type binding = { name : string; ty : string }

(* Each value name [env] binds below the structure path [prefix], with
   its entry, skipping what [initial] binds to the same entry at the top
   level: the compiler's own names are not the Basis's. *)
let rec walk ~initial prefix env =
  let qualified name = String.concat "." (List.rev (name :: prefix)) in
  let inherited name entry =
    prefix = []
    && match Env.find initial name with Some e -> e == entry | None -> false
  in
  List.concat_map
    (fun (b : Env.binding) ->
      match b with
      | Type_name _ -> []
      | Value_name { name; entry } ->
          if inherited name entry then [] else [ (qualified name, entry) ]
      | Structure_name { name; structure } ->
          let own =
            prefix <> []
            ||
            match Env.find_structure initial [ name ] with
            | Some s -> s != structure
            | None -> true
          in
          if own then walk ~initial (name :: prefix) structure else []
      | Opened structure -> walk ~initial prefix structure)
    (Env.bindings env)

(* Every value and constructor the Basis [basis] binds, qualified, with
   its entry.  A build function is neither: it has no value to compare
   with SML/NJ, which has no builders. *)
let all_entries basis =
  let comparable (_, entry) =
    match (entry : Env.entry) with
    | Build _ -> false
    | Value _ | Constructor _ | Constructor_value _ | Primitive _ -> true
  in
  match Infer.program ~basis [] with
  | Error error -> Error (Type_error.describe error)
  | Ok closed ->
      Ok
        (List.filter comparable
           (walk ~initial:Initial.environment [] closed.environment))

let is_constructor = function
  | (_, (Env.Constructor _ | Env.Constructor_value _)) -> true
  | (_, (Env.Value _ | Env.Primitive _ | Env.Build _)) -> false

(* The values alone: the public bindings. *)
let entries basis =
  Result.map (List.filter (fun e -> not (is_constructor e))) (all_entries basis)

(* The type of [entry]; [None] for an overloaded operator, which has
   none of its own. *)
let entry_body (entry : Env.entry) =
  match entry with
  | Value { scheme; _ } | Constructor { scheme; _ } | Constructor_value { scheme; _ }
    ->
      Some scheme.body
  | Primitive (Named_reference named) ->
      Some (Initial.primitive_scheme named).body
  | Primitive (Overload_reference _ | Service_reference _) | Build _ -> None

let entry_type entry =
  match entry_body entry with
  | Some body -> String.concat "" (Types.describe [ body ])
  | None -> "an overloaded operator"

let public_bindings basis =
  Result.map
    (List.map (fun (name, entry) -> { name; ty = entry_type entry }))
    (entries basis)

type typed = {
  values : (string * Types.t option) list;
  constructors : (string * Types.t) list;
}

let typed_bindings basis =
  Result.map
    (fun all ->
      let values, constructors = List.partition (fun e -> not (is_constructor e)) all in
      {
        values = List.map (fun (name, entry) -> (name, entry_body entry)) values;
        constructors =
          List.filter_map
            (fun (name, entry) ->
              Option.map (fun body -> (name, body)) (entry_body entry))
            constructors;
      })
    (all_entries basis)

(* The classification *)

type exclusion = Added | Differs | Outside | Unspecified | Smlnj_bug

type inputs = All | No_nan | Small_ints | Crossed_counts

type verdict =
  | Pair of { expression : string; inputs : inputs }
  | Same of string
  | Excluded of exclusion * string

type entry = { binding : string; verdict : verdict }

let verdict_of word text =
  match word with
  | "pair" -> Some (Pair { expression = text; inputs = All })
  | "pair_no_nan" -> Some (Pair { expression = text; inputs = No_nan })
  | "pair_small_ints" -> Some (Pair { expression = text; inputs = Small_ints })
  | "pair_crossed_counts" -> Some (Pair { expression = text; inputs = Crossed_counts })
  | "same" -> Some (Same text)
  | "added" -> Some (Excluded (Added, text))
  | "differs" -> Some (Excluded (Differs, text))
  | "outside" -> Some (Excluded (Outside, text))
  | "unspecified" -> Some (Excluded (Unspecified, text))
  | "smlnj_bug" -> Some (Excluded (Smlnj_bug, text))
  | _ -> None

(* "NAME VERDICT TEXT": the first two words, then the rest trimmed. *)
let read_line line =
  let word from =
    match String.index_from_opt line from ' ' with
    | Some stop -> Some (String.sub line from (stop - from), stop + 1)
    | None -> None
  in
  match word 0 with
  | None -> None
  | Some (binding, next) -> (
      match word next with
      | None -> None
      | Some (verb, rest) -> (
          let text =
            String.trim (String.sub line rest (String.length line - rest))
          in
          if binding = "" || text = "" then None
          else
            match verdict_of verb text with
            | Some verdict -> Some { binding; verdict }
            | None -> None))

let read_classification text =
  let lines = String.split_on_char '\n' text in
  let read (entries, errors) (number, line) =
    let trimmed = String.trim line in
    if trimmed = "" || trimmed.[0] = '#' then (entries, errors)
    else
      match read_line trimmed with
      | Some entry -> (entry :: entries, errors)
      | None ->
          ( entries,
            Printf.sprintf "line %d: not NAME VERDICT TEXT" number :: errors )
  in
  let entries, errors =
    List.fold_left read ([], []) (List.mapi (fun i l -> (i + 1, l)) lines)
  in
  if errors = [] then Ok (List.rev entries) else Error (List.rev errors)

let check basis classified =
  match entries basis with
  | Error reason -> [ "the Basis does not elaborate: " ^ reason ]
  | Ok bound ->
      let entry_of name = List.assoc_opt name bound in
      let count name =
        List.length (List.filter (fun e -> e.binding = name) classified)
      in
      let unclassified =
        List.filter_map
          (fun (name, _) ->
            match count name with
            | 0 -> Some ("unclassified: " ^ name)
            | 1 -> None
            | _ -> Some ("classified more than once: " ^ name))
          bound
      in
      let stray =
        List.filter_map
          (fun { binding; verdict } ->
            match (entry_of binding, verdict) with
            | None, _ -> Some ("classifies no binding: " ^ binding)
            | Some entry, Same other -> (
                (* The binding named must be compared or excluded itself:
                   two [same] entries naming each other would leave both
                   unseen. *)
                let target_classified =
                  List.exists
                    (fun e ->
                      e.binding = other
                      && match e.verdict with
                         | Pair _ | Excluded _ -> true
                         | Same _ -> false)
                    classified
                in
                match entry_of other with
                | Some e when e == entry && target_classified -> None
                | Some e when e == entry ->
                    Some
                      (Printf.sprintf "%s names %s, which is neither paired nor excluded"
                         binding other)
                | _ ->
                    Some
                      (Printf.sprintf "%s is not the same binding as %s"
                         binding other))
            | Some _, (Pair _ | Excluded _) -> None)
          classified
      in
      unclassified @ stray

(* Untrusted text: SML/NJ's.  Every byte outside printable ASCII, a
   backslash and a newline included, is written as an escape, so the
   text is one line that cannot move a terminal's cursor or reorder what
   follows. *)
type untrusted = string

let shown text =
  let buffer = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      match c with
      | '\\' -> Buffer.add_string buffer "\\\\"
      | ' ' .. '~' -> Buffer.add_char buffer c
      | '\n' -> Buffer.add_string buffer "\\n"
      | _ -> Buffer.add_string buffer (Printf.sprintf "\\x%02x" (Char.code c)))
    text;
  Buffer.contents buffer

(* The last [n] bytes of [text], the part a failure report keeps. *)
let tail ?(n = 2000) text =
  let length = String.length text in
  if length <= n then text else String.sub text (length - n) n

type installation = {
  program : string;
  environment : string list;
  seconds : float;
}

(* The minimum SML/NJ release, 2026.3: the first release whose PackReal64Big and
   PackReal64Little keep their byte orders on a little-endian host.
   Releases compare number by number from the left, so every release of
   the 110 series, numbered before the year-numbered ones, is below it. *)
let floor_version = [ 2026; 3 ]

let below_floor numbers = List.compare Int.compare numbers floor_version < 0

type failure =
  | Cannot_start of string
  | Timed_out
  | Crashed of int
  | Output_past_bound
  | Exited of int * untrusted
  | Below_floor of untrusted
  | No_version of untrusted
  | Missing_capability of string * untrusted
  | Not_loaded of string * untrusted
  | Missing_answer of string * untrusted
  | Broken_answer of string * string
  | Extra_answer
  | Unmapped of string * untrusted
  | No_cases

let describe_failure = function
  | Cannot_start reason -> "SML/NJ cannot be started: " ^ reason
  | Timed_out -> "SML/NJ ran past its deadline"
  | Crashed signal -> "SML/NJ was ended by signal " ^ Sys.signal_to_string signal
  | Output_past_bound -> "SML/NJ wrote past its output bound"
  | Exited (status, text) ->
      Printf.sprintf "SML/NJ exited with status %d; its output ends: %s" status
        (shown text)
  | Below_floor version ->
      "SML/NJ " ^ shown version ^ " is below the floor "
      ^ String.concat "." (List.map string_of_int floor_version)
  | No_version text -> "SML/NJ reported no version: " ^ shown text
  | Missing_capability (capability, text) ->
      Printf.sprintf "SML/NJ lacks the capability %s; its output ends: %s"
        capability (shown text)
  | Not_loaded (file, text) ->
      Printf.sprintf "SML/NJ did not finish loading %s; its output ends: %s"
        file (shown text)
  | Missing_answer (label, text) ->
      Printf.sprintf "SML/NJ gave no answer for case %s; its output ends: %s"
        label (shown text)
  | Broken_answer (label, what) ->
      Printf.sprintf "SML/NJ's answer for case %s is broken: %s" label what
  | Extra_answer -> "SML/NJ gave an answer after the last case"
  | Unmapped (label, text) ->
      Printf.sprintf "case %s raised %s, which no fault maps" label (shown text)
  | No_cases -> "there are no cases to compare"

(* The frame.  Frame.write in SML writes "BEGIN LABEL LENGTH\n", the
   answer of LENGTH bytes, then "FINISH LABEL STATUS\n"; read_answers
   reads exactly that.  Both come from the markers here. *)
let begin_marker = "@@smlnj-oracle-begin "
let finish_marker = "@@smlnj-oracle-finish "

let frame_structure =
  Printf.sprintf
    {|structure Frame = struct
  fun write (label, status, answer) =
    (TextIO.output (TextIO.stdOut,
       "%s" ^ label ^ " " ^ Int.toString (size answer) ^ "\n" ^ answer
       ^ "%s" ^ label ^ " " ^ status ^ "\n");
     TextIO.flushOut TextIO.stdOut)
end
|}
    begin_marker finish_marker

let frame label status answer =
  Printf.sprintf "%s%s %d\n%s%s%s %s\n" begin_marker label
    (String.length answer) answer finish_marker label status

let find_from text pattern from =
  let length = String.length pattern in
  let rec matches i j =
    j = length || (text.[i + j] = pattern.[j] && matches i (j + 1))
  in
  let rec at i =
    if i + length > String.length text then None
    else if matches i 0 then Some i
    else at (i + 1)
  in
  at (max from 0)

(* The digits of a length: at most 9, so the number cannot overflow. *)
let read_length text =
  if
    text <> ""
    && String.length text <= 9
    && String.for_all (fun c -> c >= '0' && c <= '9') text
  then Some (int_of_string text)
  else None

type expected = Load_mark of string | Case_answer of string

let label_of = function
  | Load_mark file -> "load/" ^ file
  | Case_answer label -> label

let read_answers ~expected output =
  (* The text outside the answers read so far, for the report. *)
  let outside = Buffer.create 256 in
  let rec read position expected answers =
    match expected with
    | [] -> (
        match find_from output begin_marker position with
        | Some _ -> Error Extra_answer
        | None -> Ok (List.rev answers))
    | first :: rest -> (
        let label = label_of first in
        match find_from output begin_marker position with
        | None -> (
            Buffer.add_string outside
              (String.sub output position (String.length output - position));
            let text = tail (Buffer.contents outside) in
            match first with
            | Load_mark file -> Error (Not_loaded (file, text))
            | Case_answer label -> Error (Missing_answer (label, text)))
        | Some start -> (
            Buffer.add_string outside
              (String.sub output position (start - position));
            let header = start + String.length begin_marker in
            let broken what = Error (Broken_answer (label, what)) in
            match String.index_from_opt output header '\n' with
            | None -> broken "its header is unterminated"
            | Some newline -> (
                let fields =
                  String.split_on_char ' '
                    (String.sub output header (newline - header))
                in
                match fields with
                | [ found; digits ] when found = label -> (
                    match read_length digits with
                    | None -> broken "its length does not read"
                    | Some length -> (
                        let body = newline + 1 in
                        if body + length > String.length output then
                          broken "it is shorter than its length"
                        else
                          let answer = String.sub output body length in
                          let trailer = finish_marker ^ label ^ " " in
                          let after = body + length in
                          let has text at =
                            at + String.length text <= String.length output
                            && String.sub output at (String.length text) = text
                          in
                          let status_at = after + String.length trailer in
                          if not (has trailer after) then
                            broken "it is not completed"
                          else if has "complete\n" status_at then
                            let answers =
                              match first with
                              | Load_mark _ -> answers
                              | Case_answer label -> (label, answer) :: answers
                            in
                            read
                              (status_at + String.length "complete\n")
                              rest answers
                          else if has "unmapped\n" status_at then
                            Error (Unmapped (label, answer))
                          else broken "its status does not read"))
                | [ found; _ ] -> (
                    (* A mark missing before a later answer: the file
                       did not load, whether or not SML/NJ went on. *)
                    match first with
                    | Load_mark file ->
                        Error (Not_loaded (file, tail (Buffer.contents outside)))
                    | Case_answer _ ->
                        broken
                          ("an answer for case " ^ shown found ^ " came instead"))
                | _ -> broken "its header does not read")))
  in
  read 0 expected []

(* The structure Primitive *)

let integer (at : Types.integer) =
  match at with
  | I8 -> "Shim.i8"
  | I16 -> "Shim.i16"
  | I32 -> "Shim.i32"
  | I64 -> "Shim.i64"
  | U8 -> "Shim.u8"
  | U16 -> "Shim.u16"
  | U32 -> "Shim.u32"
  | U64 -> "Shim.u64"

let rounding (r : Float_rounding.rounding) =
  match r with
  | Floor -> "IEEEReal.TO_NEGINF"
  | Ceiling -> "IEEEReal.TO_POSINF"
  | Truncate -> "IEEEReal.TO_ZERO"
  | Nearest -> "IEEEReal.TO_NEAREST"

(* The SML value of [named], at the type Initial.primitive_scheme gives
   it. *)
let primitive_value (named : Primitive.named) =
  let pair (from, into) = Printf.sprintf "(%s, %s)" (integer from) (integer into) in
  match named with
  | Quotient at -> "Shim.quot " ^ integer at
  | Remainder at -> "Shim.rem " ^ integer at
  | Bitwise { operation; at } ->
      let f =
        match operation with
        | And -> "IntInf.andb"
        | Or -> "IntInf.orb"
        | Xor -> "IntInf.xorb"
      in
      Printf.sprintf "Shim.bitwise %s %s" f (integer at)
  | Complement at -> "Shim.complement " ^ integer at
  | Shift { shift; at } ->
      let f =
        match shift with
        | Left -> "Shim.shiftLeft"
        | Right_logical -> "Shim.shiftRightLogical"
        | Right_arithmetic -> "Shim.shiftRightArithmetic"
      in
      f ^ " " ^ integer at
  | Convert { from; into; misfit = Fault_overflow } ->
      "Shim.convert " ^ pair (from, into)
  | Convert { from; into; misfit = None_option } ->
      "Shim.convertOption " ^ pair (from, into)
  | Convert { from; into; misfit = Keep_low_bits } ->
      "Shim.truncate " ^ pair (from, into)
  | Char_to_u8 -> "Shim.charToU8"
  | U8_to_char -> "Shim.u8ToChar"
  | Bounds_fault -> "Shim.boundsFault"
  | Overflow_fault -> "Shim.overflowFault"
  | Unreachable_fault -> "Shim.unreachableFault"
  | Deref -> "NJ.General.!"
  | Assign -> "NJ.General.:="
  | Array_make -> "NJ.Array.array"
  | Array_new_in | Array_try_new_in -> "Shim.regionOnly"
  | Array_from_list -> "NJ.Array.fromList"
  | Array_tabulate -> "NJ.Array.tabulate"
  | Array_sub -> "NJ.Array.sub"
  | Array_update -> "NJ.Array.update"
  | Array_length -> "NJ.Array.length"
  | Array_zeroed | Array_zeroed_in | Freeze | Bytes_reserve | Bytes_reserve_in | Bytes_copy
  | Bytes_put_u8 | Bytes_put_char | Bytes_put_last _ | Bytes_seal | Bytes_seal_in ->
      "Shim.bodyOnly"
  | Bytes_limit -> Printf.sprintf "fn () => %d" Image.element_payload_bytes
  | Object_too_large_fault -> "Shim.objectTooLargeFault"
  | Process_send | Process_receive _ | Process_self | Service_send
  | Service_whereis | Time_due | Process_sleep | Process_send_after | Process_send_every
  | Process_cancel | Reply_expect | Reply_send | Reply_cancel | Process_watch
  | Device_operation _ ->
      "Shim.processOnly"
  | Bytes_concat -> "NJ.Word8Vector.concat"
  | Bytes_concat_in -> "Shim.regionOnly"
  | Vector_from_list -> "NJ.Vector.fromList"
  | Vector_tabulate -> "NJ.Vector.tabulate"
  | Vector_concat -> "NJ.Vector.concat"
  | Vector_from_list_in | Vector_tabulate_in -> "Shim.regionOnly"
  | Vector_sub -> "NJ.Vector.sub"
  | Vector_length -> "NJ.Vector.length"
  | String_to_bytes -> "NJ.Byte.stringToBytes"
  | String_of_bytes -> "NJ.Byte.bytesToString"
  | Strings_to_bytes -> "NJ.List.map NJ.Byte.stringToBytes"
  | String_same_place -> "(fn (_ : string * string) => false)"
  | Bytes_length -> "NJ.Word8Vector.length"
  | Bytes_read into -> "Shim.bytesRead " ^ integer into
  | Bytes_slice -> "Shim.bytesSlice"
  | Bytes_concat_with -> "Shim.bytesConcatWith"
  | Bytes_from_list -> "NJ.Word8Vector.fromList"
  | Bytes_from_chars -> "NJ.Byte.stringToBytes o NJ.String.implode"
  | Bytes_from_words -> "Shim.bytesFromWords"
  | Bytes_copy_heap -> "fn b => b"
  | Bytes_copy_in -> "Shim.regionOnly"
  | Bytes_to_bits -> "fn (_ : NJ.Word8Vector.vector) => ()"
  | Bits_length -> "Shim.bitsOnly : unit -> i32"
  | Bits_sub -> "Shim.bitsOnly : unit * i32 -> bool"
  | Bits_read into ->
      Printf.sprintf "Shim.bitsOnly : unit * i32 -> %s" (Types.integer_name into)
  | Bits_slice -> "Shim.bitsOnly : unit * i32 * i32 -> unit"
  | String_append -> "NJ.String.^"
  | Float_equal F64 -> "Real.=="
  | Float_to_bits F64 -> "Shim.f64ToBits"
  | Float_of_bits F64 -> "Shim.f64FromBits"
  | Integer_to_float { from; into = F64 } -> "Shim.integerToReal " ^ integer from
  | Float_to_integer { from = F64; into; rounding = r } ->
      Printf.sprintf "Shim.realToInteger %s %s" (rounding r) (integer into)
  (* [f32] is the shim's stand-in, [real]: these only let the Basis load,
     so a pattern is read and written as zero, and every binding whose
     type holds [f32] is excluded. *)
  | Float_equal F32 -> "Real.=="
  | Float_to_bits F32 -> "(fn _ => 0w0) : f32 -> u32"
  | Float_of_bits F32 -> "(fn _ => 0.0) : u32 -> f32"
  | Float_convert _ -> "fn x => x"
  | Integer_to_float { from; into = F32 } -> "Shim.integerToReal " ^ integer from
  | Float_to_integer { from = F32; into; rounding = r } ->
      Printf.sprintf "Shim.realToInteger %s %s" (rounding r) (integer into)

(* The SML text of the structure [env] binds as [path], written from what
   the compiler binds there, so that every name the Basis reaches through
   it exists in SML/NJ.

   What is written: a named primitive as its SML value; a substructure as
   a structure; a datatype the compiler makes as an SML datatype with its
   constructors in the compiler's order; a type with no value a program
   can build, such as [writer], as [unit], which only lets the Basis load.
   [Env.bindings] gives every value before any type or structure, so a
   value's text names only structures outside [Primitive].

   What is left out: a build function, which is no value (SML/NJ has no
   builders, and the classification leaves it out too); a constructor,
   which its datatype writes.

   What stops the run: a binding of any other kind, which this text cannot
   express; the failure names the binding. *)
let rec structure_text path env =
  let indent = String.make (2 * List.length path) ' ' in
  let qualified name = String.concat "." (List.rev (name :: path)) in
  let cannot name what =
    failwith
      (Printf.sprintf "the SML/NJ oracle cannot write %s, %s"
         (qualified name) what)
  in
  let constructor_text ((con : Constructor.t), (scheme : Types.scheme)) =
    match Types.view scheme.body with
    | Function { domain; _ } -> con.name ^ " of " ^ String.concat "" (Types.describe [ domain ])
    | Variable _ | Constructed _ | Tuple _ | Record _ -> con.name
  in
  let binding (b : Env.binding) =
    match b with
    | Value_name { name; entry = Primitive (Named_reference named) } ->
        Printf.sprintf "%sval %s = %s\n" indent name (primitive_value named)
    | Value_name { entry = Primitive (Service_reference _); _ } ->
        failwith "the SML/NJ oracle cannot write a service, which only an app has"
    | Value_name
        { entry = Build _ | Constructor _ | Constructor_value _; _ } ->
        ""
    | Value_name { name; entry = Value _ } ->
        cannot name "a value declared in source, which has no SML text here"
    | Value_name { name; entry = Primitive (Overload_reference _) } ->
        cannot name "an overloaded operator"
    | Type_name { name; meaning = { definition; constructors = _ } } -> (
        match Types.view definition.body with
        | Constructed { tycon = Datatype datatype; args = [] }
          when List.is_empty definition.quantified -> (
            match Initial.made_constructors datatype with
            | [] -> Printf.sprintf "%stype %s = unit\n" indent name
            | constructors ->
                Printf.sprintf "%sdatatype %s = %s\n" indent name
                  (String.concat " | " (List.map constructor_text constructors)))
        | Constructed { tycon; _ }
          when List.exists
                 (fun builtin -> Types.same_tycon tycon (Builtin builtin))
                 [ Pid; Mailbox; Service; Reply_to; Device ] ->
            (* What only an app is handed or is answered: no program the oracle
               runs names one. *)
            Printf.sprintf "%stype 'a %s = unit\n" indent name
        | Constructed { tycon = Datatype _ | Builtin _ | Abstract _; _ }
        | Variable _ | Function _ | Tuple _ | Record _ ->
            cannot name "a type other than a datatype of no parameters")
    | Structure_name { name; structure } ->
        Printf.sprintf "%sstructure %s = struct\n%s%send\n" indent name
          (structure_text (name :: path) structure)
          indent
    | Opened _ ->
        failwith
          (Printf.sprintf
             "the SML/NJ oracle cannot write %s, which opens a structure"
             (String.concat "." (List.rev path)))
  in
  (* A constructor's argument can name a type that no program can build, also one
     of another structure. *)
  let rec names_types : Env.binding -> bool = function
    | Type_name { meaning = { definition; constructors = _ }; name = _ } -> (
        match Types.view definition.body with
        | Constructed { tycon = Datatype datatype; _ } ->
            List.exists
              (fun (con : Types.declared_constructor) -> con.has_argument)
              (Types.constructors datatype)
        | Constructed { tycon = Builtin _ | Abstract _; _ }
        | Variable _ | Function _ | Tuple _ | Record _ ->
            false)
    | Structure_name { structure; name = _ } -> List.exists names_types (Env.bindings structure)
    | Value_name _ | Opened _ -> false
  in
  let last, first = List.partition names_types (Env.bindings env) in
  String.concat "" (List.map binding (first @ last))

let primitive_structure () =
  match Env.find_structure Initial.basis_environment [ "Primitive" ] with
  | Some primitive ->
      "structure Primitive = struct\n"
      ^ structure_text [ "Primitive" ] primitive
      ^ "end\n"
  | None -> failwith "the compiler binds no structure Primitive for the Basis"

(* Running SML/NJ *)

let output_limit = 32 * 1024 * 1024

let read_file path = In_channel.with_open_bin path In_channel.input_all

let write_file path text =
  Out_channel.with_open_bin path (fun channel ->
      Out_channel.output_string channel text)

(* SML/NJ run on [files], each (name, text), written in that order into a
   fresh directory; its output, or the failure of the run itself, that
   of its files (a full disk) included. *)
let run installation files =
  let in_directory directory =
    let paths =
      List.map
        (fun (name, _) -> Filename.concat directory (Filename.basename name))
        files
    in
    let remove () =
      List.iter (fun path -> if Sys.file_exists path then Sys.remove path) paths;
      Sys.rmdir directory
    in
    Fun.protect ~finally:remove (fun () ->
        List.iter2 (fun path (_, text) -> write_file path text) paths files;
        Spawn.run ~program:installation.program ~arguments:paths
          ~environment:installation.environment ~output_limit
          ~seconds:installation.seconds)
  in
  match in_directory (Filename.temp_dir "smlnj-oracle" "") with
  | exception (Sys_error reason | Fun.Finally_raised (Sys_error reason)) ->
      Error (Cannot_start reason)
  | Error reason -> Error (Cannot_start reason)
  | Ok { ending = Timed_out; _ } -> Error Timed_out
  | Ok { ending = Signaled signal; _ } -> Error (Crashed signal)
  | Ok { truncated = true; _ } -> Error Output_past_bound
  | Ok { ending = Exited status; output; truncated = false } ->
      Ok (status, output)

(* The release in SML/NJ's banner, as its numbers: "[Version 2026.3; ...]"
   in the year-numbered releases, "v110.99.6 [...]" in the 110 series. *)
let version output =
  let numbers from =
    let stop = ref from in
    while
      !stop < String.length output
      && (match output.[!stop] with '0' .. '9' | '.' -> true | _ -> false)
    do
      incr stop
    done;
    let text = String.sub output from (!stop - from) in
    let parts = String.split_on_char '.' text in
    if
      List.for_all (fun p -> p <> "" && String.length p <= 6) parts
      && List.for_all
           (fun p -> String.for_all (fun c -> c >= '0' && c <= '9') p)
           parts
    then Some (text, List.map int_of_string parts)
    else None
  in
  let banner = "Standard ML of New Jersey" in
  match find_from output banner 0 with
  | None -> None
  | Some at -> (
      match find_from output "Version " at with
      | Some v when v < at + 80 -> numbers (v + String.length "Version ")
      | _ -> (
          match find_from output " v" at with
          | Some v when v < at + 80 -> numbers (v + 2)
          | _ -> None))

(* Each capability as an SML test that is true when it holds.  The probe
   loads before anything else, so a missing structure stops the load at
   that capability and the answers name it. *)
let capabilities =
  [
    ("Int32", "Int32.precision = SOME 32");
    ("Int64", "Int64.precision = SOME 64");
    ("Word8", "Word8.wordSize = 8");
    ("Word32", "Word32.wordSize = 32");
    ("Word64", "Word64.wordSize = 64");
    ( "a default int of at least 32 bits",
      "(case Int.precision of NONE => true | SOME p => p >= 32)" );
    ( "real as binary64",
      "Real.precision = 53 andalso Word8Vector.foldr (fn (b, l) => \
       Word8.toInt b :: l) [] (PackReal64Big.toBytes ~1.5) = [191, 248, 0, 0, \
       0, 0, 0, 0]" );
  ]

let probe_label name = "probe-" ^ String.map (fun c -> if c = ' ' then '-' else c) name

let probe_file =
  frame_structure
  ^ String.concat ""
      (List.map
         (fun (name, test) ->
           Printf.sprintf
             "val () = Frame.write (\"%s\", \"complete\", if %s then \"yes\" \
              else \"no\");\n"
             (probe_label name) test)
         capabilities)

type qualified = { installation : installation }

let qualify installation =
  match run installation [ ("probe.sml", probe_file) ] with
  | Error failure -> Error failure
  | Ok (status, output) -> (
      match version output with
      | None -> Error (No_version (String.sub output 0 (min 200 (String.length output))))
      | Some (text, numbers) when below_floor numbers ->
          Error (Below_floor text)
      | Some _ -> (
          (* The first capability whose probe did not answer "yes": its
             answer is absent, "no", or not of the frame the probe
             writes. *)
          let holds (name, _) =
            let expected = frame (probe_label name) "complete" "yes" in
            Option.is_some (find_from output expected 0)
          in
          match List.find_opt (fun c -> not (holds c)) capabilities with
          | Some (name, _) -> Error (Missing_capability (name, tail output))
          | None ->
              if status = 0 then Ok { installation }
              else Error (Exited (status, tail output))))

(* The comparison *)

type case = { binding : string; printer : string; arguments : string list }
type outcome = { case : case; basis : untrusted; smlnj : untrusted }

let same_answer (a : untrusted) (b : untrusted) = String.equal a b

type sources = { shim : string; oracle : string; basis : (string * string) list }

let sources ~directory ~basis =
  let read name = read_file (Filename.concat directory name) in
  { shim = read "shim.sml"; oracle = read "oracle.sml"; basis }

(* [text] as an SML string literal: a quote, a backslash and every byte
   outside printable ASCII escaped. *)
let sml_string text =
  let buffer = Buffer.create (String.length text + 2) in
  Buffer.add_char buffer '"';
  String.iter
    (fun c ->
      match c with
      | '"' | '\\' -> Buffer.add_char buffer '\\'; Buffer.add_char buffer c
      | ' ' .. '~' -> Buffer.add_char buffer c
      | _ -> Buffer.add_string buffer (Printf.sprintf "\\%03d" (Char.code c)))
    text;
  Buffer.add_char buffer '"';
  Buffer.contents buffer

(* The labels of the [n]th case's two answers: its stem, then /basis and
   /smlnj, as Oracle.both writes them. *)
let label_stem n (case : case) = Printf.sprintf "%s/%d" case.binding n
let labels_of n case = (label_stem n case ^ "/basis", label_stem n case ^ "/smlnj")

(* SML/NJ's own value for each unqualified name the classification
   names, shadowed by Oracle.Unbound before the Basis loads, so that only
   a Basis file can give the name a value of its type: a name the Basis
   leaves to SML/NJ fails the pairings' check. *)
let unbound_file (entries : entry list) =
  String.concat ""
    (List.filter_map
       (fun (e : entry) ->
         if String.contains e.binding '.' then None
         else Some (Printf.sprintf "val op %s = Oracle.Unbound\n" e.binding))
       entries)

let paired (entries : entry list) =
  List.filter_map
    (fun (e : entry) ->
      match e.verdict with
      | Pair { expression; _ } -> Some (e.binding, expression)
      | Same _ | Excluded _ -> None)
    entries

(* Each pairing bound as "pairingI" and checked against its binding by a
   list of the two, whose fresh instances SML/NJ must unify: the
   adaptation has the binding's type, up to instantiation. *)
let pairings_file entries =
  String.concat ""
    (List.mapi
       (fun i (binding, expression) ->
         Printf.sprintf "val pairing%d = %s\nval _ = [pairing%d, %s]\n" i
           expression i binding)
       (paired entries))

(* Each case observed on the Basis's binding and on its pairing, each
   side applying its own copy of the argument text, so that neither sees
   the values the other builds.  Consecutive cases of one binding share
   one declaration.  The semicolon after each declaration makes it a
   compilation unit of its own: without one SML/NJ compiles the file as a
   single unit, whose collections take longer with every case.  A case
   whose binding is not paired is the caller's error. *)
let cases_file entries cases =
  let paired = paired entries in
  let index binding =
    match List.find_index (fun (b, _) -> b = binding) paired with
    | Some i -> i
    | None -> invalid_arg ("Smlnj_oracle: unpaired binding " ^ binding)
  in
  let case_text n case =
    Printf.sprintf "Oracle.both %s show (%s, pairing%d) (fn f => %s)"
      (sml_string (label_stem n case))
      case.binding (index case.binding)
      (String.concat " " ("f" :: List.map (fun a -> "(" ^ a ^ ")") case.arguments))
  in
  let rec declarations n = function
    | [] -> []
    | (first : case) :: _ as cases ->
        let group =
          List.take_while
            (fun (c : case) -> c.binding = first.binding && c.printer = first.printer)
            cases
        in
        let count = List.length group in
        Printf.sprintf "val () = let val show = %s in\n  %s end;\n" first.printer
          (String.concat ";\n  " (List.mapi (fun i c -> case_text (n + i) c) group))
        :: declarations (n + count) (List.drop count cases)
  in
  String.concat "" (declarations 0 cases)

(* The files of a comparison, in the order SML/NJ loads them, and the
   answers they must give, in order.  Every file but the last ends with
   its load mark, which SML/NJ writes only once every declaration before
   it has loaded, since it stops at a file's first error; the last
   file's cases are answers of their own. *)
let comparison_files sources entries cases =
  let marked =
    [
      ("frame.sml", frame_structure);
      ("shim.sml", sources.shim);
      ("primitive.sml", primitive_structure ());
      ("oracle.sml", sources.oracle);
      ("unbound.sml", unbound_file entries);
    ]
    @ List.mapi
        (fun i (path, text) ->
          (Printf.sprintf "basis%02d-%s" i (Filename.basename path), text))
        sources.basis
    @ [ ("pairings.sml", pairings_file entries) ]
  in
  let mark (name, text) =
    ( name,
      text
      ^ Printf.sprintf "\nval () = Frame.write (%s, \"complete\", \"loaded\")\n"
          (sml_string (label_of (Load_mark name))) )
  in
  let expected =
    List.map (fun (name, _) -> Load_mark name) marked
    @ List.concat
        (List.mapi
           (fun n case ->
             let basis, smlnj = labels_of n case in
             [ Case_answer basis; Case_answer smlnj ])
           cases)
  in
  (List.map mark marked @ [ ("cases.sml", cases_file entries cases) ], expected)

(* The outcomes of [cases] from one run of SML/NJ on [files], which must
   give the answers [expected]. *)
let compare_cases installation (files, expected) cases =
  if cases = [] then Error No_cases
  else
    match run installation files with
    | Error failure -> Error failure
    | Ok (status, output) -> (
        match read_answers ~expected output with
        | Error failure -> Error failure
        | Ok _ when status <> 0 -> Error (Exited (status, tail output))
        | Ok answers ->
            (* Two answers per case, in the order of [expected]. *)
            let rec outcomes cases answers =
              match (cases, answers) with
              | case :: cases, (_, basis) :: (_, smlnj) :: answers ->
                  { case; basis; smlnj } :: outcomes cases answers
              | [], [] -> []
              | _ -> assert false
            in
            Ok (outcomes cases answers))

type part = { number : int; count : int; cases : case list }

let describe_part part =
  let range =
    match part.cases with
    | [] -> "no cases"
    | first :: _ ->
        let last = List.nth part.cases (List.length part.cases - 1) in
        Printf.sprintf "%d cases, %s to %s" (List.length part.cases)
          first.binding last.binding
  in
  Printf.sprintf "part %d of %d (%s)" part.number part.count range

(* [cases] in order in parts of [size], the last one shorter; no cases are
   one empty part, so that they fail and never pass unseen. *)
let parts_of ~size cases =
  let rec split cases =
    match List.drop size cases with
    | [] -> [ cases ]
    | rest -> List.take size cases :: split rest
  in
  let split = split cases in
  List.mapi
    (fun i cases -> { number = i + 1; count = List.length split; cases })
    split

(* The text of every part's files is made here, before any thread starts:
   a thread writes its part's files, runs SML/NJ and reads its answers. *)
let compare_parts ~size ~at_once { installation } sources entries cases =
  if size < 1 || at_once < 1 then
    invalid_arg "Smlnj_oracle.compare_parts: size and at_once are at least 1";
  parts_of ~size cases
  |> List.map (fun part -> (part, comparison_files sources entries part.cases))
  |> Jobs.map_at_once ~at_once (fun (part, files) ->
         (part, compare_cases installation files part.cases))
