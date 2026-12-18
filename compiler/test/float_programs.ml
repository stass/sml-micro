(* Float_programs: design 9's float vectors and bit-operation vectors as
   SMLMicro programs over the Basis, each with its expected result.

   A vector is a function, [fun step PARAMETERS = BODY], and the argument
   it is applied to.  A program applies each of its vectors twice, by a
   top-level [val] and in [main], so the result is computed once by the
   build's evaluation of top-level values, which the image carries as a
   constant, and once by the code at run time; the evaluator computes
   both when it runs the program.  Operands are written as patterns
   through [fromBits], a bit operation, so every operand reaches the
   operation whole, a NaN's payload included. *)

type result =
  | Pattern of Float_pattern.t
  | Truth of bool
  | Integer of Exact.t

type outcome = Gives of result | Overflows

type vector = {
  name : string;
  parameters : string;
  body : string;
  argument : string;
  result_ty : Program_gen.ty;
  outcome : outcome;
}

let f32_ty = Program_gen.Float F32

let real_ty = Program_gen.Float F64

let int_ty = Program_gen.Integer I32

let bits text = Int64.of_string ("0x" ^ text)

let pattern format text = Float_pattern.of_bits format (bits text)

(* The SMLMicro type and structure of a format. *)
let type_name : Float_pattern.format -> string = function
  | F32 -> "f32"
  | F64 -> "real"

let structure : Float_pattern.format -> string = function
  | F32 -> "F32"
  | F64 -> "Real"

let operand format text = Printf.sprintf "%s.fromBits 0wx%s" (structure format) text

(* An integer literal, [~] for a minus. *)
let literal n =
  let text = Exact.to_string n in
  if String.starts_with ~prefix:"-" text then
    "~" ^ String.sub text 1 (String.length text - 1)
  else text

let of_i32 text = Exact.of_int (Int32.to_int (Int64.to_int32 (bits text)))

let of_i64 text =
  let b = bits text in
  if Int64.compare b 0L >= 0 then Exact.of_unsigned_int64 b
  else Exact.negate (Exact.of_unsigned_int64 (Int64.neg b))

(* The vectors of spec/isa *)

(* [two format body]: an operation of two operands of [format]. *)
let two format body a b result_ty outcome name =
  let t = type_name format in
  { name;
    parameters = Printf.sprintf "(a : %s, b : %s)" t t;
    body;
    argument = Printf.sprintf "(%s, %s)" (operand format a) (operand format b);
    result_ty;
    outcome }

(* [one parameter_type body argument]: an operation of one operand. *)
let one parameter_type body argument result_ty outcome name =
  { name;
    parameters = Printf.sprintf "(b : %s)" parameter_type;
    body;
    argument = Printf.sprintf "(%s)" argument;
    result_ty;
    outcome }

(* The Basis's rounding into [int] for the last letter of a mnemonic. *)
let rounding = function
  | 'M' -> "floor"
  | 'P' -> "ceil"
  | 'Z' -> "trunc"
  | 'N' -> "round"
  | letter -> failwith (Printf.sprintf "float_vectors.txt: no rounding %c" letter)

(* The mnemonics whose operation the Basis does not name (tracker
   float_square_root_name, float_conversion_names). *)
let left_out mnemonic =
  List.mem mnemonic [ "FSQRT"; "FSQRT64"; "UL2F"; "UL2D" ]
  || String.starts_with ~prefix:"F2L" mnemonic
  || String.starts_with ~prefix:"D2L" mnemonic

let isa_vector line =
  let fail () = failwith ("float_vectors.txt: not a vector: " ^ line) in
  match String.split_on_char ' ' line with
  | [ mnemonic; a; b; r ] -> (
      let format, base =
        if String.ends_with ~suffix:"64" mnemonic then
          (Float_pattern.F64, String.sub mnemonic 0 (String.length mnemonic - 2))
        else (Float_pattern.F32, mnemonic)
      in
      let gives_pattern into = Gives (Pattern (pattern into r)) in
      let truth () =
        match r with "0" -> Gives (Truth false) | "1" -> Gives (Truth true) | _ -> fail ()
      in
      let float_ty = Program_gen.Float format in
      let arithmetic symbol =
        Some (two format ("a " ^ symbol ^ " b") a b float_ty (gives_pattern format) line)
      in
      let ordering body = Some (two format body a b Program_gen.Bool (truth ()) line) in
      let to_int from =
        let outcome = if r = "overflow" then Overflows else Gives (Integer (of_i32 r)) in
        let name = structure from ^ "." ^ rounding mnemonic.[3] in
        Some
          (one (type_name from) (name ^ " b") (operand from b) int_ty outcome line)
      in
      match (base, a) with
      | _ when left_out mnemonic -> None
      | "FADD", _ -> arithmetic "+"
      | "FSUB", _ -> arithmetic "-"
      | "FMUL", _ -> arithmetic "*"
      | "FDIV", _ -> arithmetic "/"
      | "FEQ", _ -> ordering (structure format ^ ".== (a, b)")
      | "FLT", _ -> ordering "a < b"
      | "FLE", _ -> ordering "a <= b"
      | "F2D", "-" ->
          Some (one "f32" "F32.toLarge b" (operand F32 b) real_ty (gives_pattern F64) line)
      | "D2F", "-" ->
          Some (one "real" "F32.fromReal b" (operand F64 b) f32_ty (gives_pattern F32) line)
      | ("I2F" | "I2D" | "L2F" | "L2D"), "-" ->
          let into : Float_pattern.format = if mnemonic.[2] = 'F' then F32 else F64 in
          let parameter, value, member =
            if mnemonic.[0] = 'I' then ("int", of_i32 b, "fromInt")
            else ("i64", of_i64 b, "fromLargeInt")
          in
          Some
            (one parameter
               (structure into ^ "." ^ member ^ " b")
               (literal value) (Program_gen.Float into) (gives_pattern into) line)
      | _, "-" when String.length mnemonic = 4 && String.sub mnemonic 0 3 = "F2I" ->
          to_int F32
      | _, "-" when String.length mnemonic = 4 && String.sub mnemonic 0 3 = "D2I" ->
          to_int F64
      | _ -> fail ())
  | _ -> fail ()

let isa_vectors text =
  let lines =
    String.split_on_char '\n' text
    |> List.map String.trim
    |> List.filter (fun line -> line <> "" && not (String.starts_with ~prefix:"#" line))
  in
  let vectors = List.filter_map isa_vector lines in
  let mnemonics =
    List.filter_map
      (fun line ->
        let mnemonic = List.hd (String.split_on_char ' ' line) in
        if left_out mnemonic then Some mnemonic else None)
      lines
    |> List.sort_uniq String.compare
  in
  (vectors, mnemonics)

(* Written vectors *)

(* [written name parameters body argument result_ty result]. *)
let written name parameters body argument result_ty result =
  { name; parameters; body; argument; result_ty; outcome = Gives result }

let f32 text = Pattern (pattern F32 text)

let real text = Pattern (pattern F64 text)

(* Design 9, test row "Bit operations on NaNs", and the same rule at
   signaling NaNs and zeros.  Copying a sign waits for its Basis name
   (tracker float_integral_and_copy_sign). *)
let bit_operations =
  [ written "F32.~ 7fc00042" "(x : f32)" "F32.~ x" (operand F32 "7fc00042") f32_ty
      (f32 "ffc00042");
    written "F32.abs ffc00042" "(x : f32)" "F32.abs x" (operand F32 "ffc00042") f32_ty
      (f32 "7fc00042");
    written "F32.~ 7f800001" "(x : f32)" "F32.~ x" (operand F32 "7f800001") f32_ty
      (f32 "ff800001");
    written "F32.abs 80000000" "(x : f32)" "F32.abs x" (operand F32 "80000000") f32_ty
      (f32 "00000000");
    written "Real.~ (0.0 / 0.0)" "(x : real)" "Real.~ x" "0.0 / 0.0" real_ty
      (real "fff8000000000000");
    written "Real.abs fff0000000000001" "(x : real)" "Real.abs x"
      (operand F64 "fff0000000000001") real_ty (real "7ff0000000000001");
    written "Real.~ 0000000000000000" "(x : real)" "Real.~ x"
      (operand F64 "0000000000000000") real_ty (real "8000000000000000") ]

let computed_twice =
  [ written "a negated NaN with a payload" "(x : f32)" "F32.~ x"
      (operand F32 "7fc00042") f32_ty (f32 "ffc00042");
    written "a subnormal sum" "(a : f32, b : f32)" "a + b"
      (Printf.sprintf "(%s, %s)" (operand F32 "00000001") (operand F32 "00000001"))
      f32_ty (f32 "00000002");
    written "a tie" "(a : f32, b : f32)" "a + b"
      (Printf.sprintf "(%s, %s)" (operand F32 "3f800000") (operand F32 "33800000"))
      f32_ty (f32 "3f800000") ]

let int n = Integer (Exact.of_int n)

let truth b = Truth b

(* The order [compareReal] gives, as an integer. *)
let order structure =
  Printf.sprintf
    "case %s.compareReal (a, b) of IEEEReal.LESS => 0 | IEEEReal.EQUAL => 1 \
     | IEEEReal.GREATER => 2 | IEEEReal.UNORDERED => 3"
    structure

(* Each expected result worked by hand from the member's definition in
   basis/real.sml and from IEEE 754. *)
let basis_members =
  let constant ty body result = written body "()" body "()" ty result in
  let pair format a b = Printf.sprintf "(%s, %s)" (operand format a) (operand format b) in
  let real_pair a b = pair F64 a b and f32_pair a b = pair F32 a b in
  let r1 = "(x : real)" and f1 = "(x : f32)" in
  let r2 = "(a : real, b : real)" and f2 = "(a : f32, b : f32)" in
  [ constant int_ty "Real.radix" (int 2);
    constant int_ty "Real.precision" (int 53);
    constant real_ty "Real.posInf" (real "7ff0000000000000");
    constant real_ty "Real.negInf" (real "fff0000000000000");
    constant real_ty "Real.nan" (real "7ff8000000000000");
    constant real_ty "Real.maxFinite" (real "7fefffffffffffff");
    constant real_ty "Real.minPos" (real "0000000000000001");
    constant real_ty "Real.minNormalPos" (real "0010000000000000");
    constant int_ty "F32.radix" (int 2);
    constant int_ty "F32.precision" (int 24);
    constant f32_ty "F32.posInf" (f32 "7f800000");
    constant f32_ty "F32.negInf" (f32 "ff800000");
    constant f32_ty "F32.nan" (f32 "7fc00000");
    constant f32_ty "F32.maxFinite" (f32 "7f7fffff");
    constant f32_ty "F32.minPos" (f32 "00000001");
    constant f32_ty "F32.minNormalPos" (f32 "00800000");
    written "Real.toBits fff0000000000001" r1 "Real.toBits x"
      (operand F64 "fff0000000000001") (Integer U64)
      (Integer (Exact.of_unsigned_int64 0xfff0000000000001L));
    written "F32.toBits ffc00042" f1 "F32.toBits x" (operand F32 "ffc00042")
      (Integer U32)
      (Integer (Exact.of_unsigned_int64 0xffc00042L));
    written "Real.!= of a NaN and itself" r2 "Real.!= (a, b)"
      (real_pair "7ff8000000000001" "7ff8000000000001") Bool (truth true);
    written "F32.!= of the zeros" f2 "F32.!= (a, b)" (f32_pair "80000000" "00000000")
      Bool (truth false);
    written "Real.isNan fff0000000000001" r1 "Real.isNan x"
      (operand F64 "fff0000000000001") Bool (truth true);
    written "Real.isNan 7ff0000000000000" r1 "Real.isNan x"
      (operand F64 "7ff0000000000000") Bool (truth false);
    written "F32.isNan 7f800001" f1 "F32.isNan x" (operand F32 "7f800001") Bool
      (truth true);
    written "Real.isFinite of the least finite" r1 "Real.isFinite x"
      (operand F64 "ffefffffffffffff") Bool (truth true);
    written "Real.isFinite a NaN" r1 "Real.isFinite x" (operand F64 "7ff8000000000000")
      Bool (truth false);
    written "F32.isFinite an infinity" f1 "F32.isFinite x" (operand F32 "ff800000")
      Bool (truth false);
    written "Real.signBit of minus zero" r1 "Real.signBit x"
      (operand F64 "8000000000000000") Bool (truth true);
    written "F32.signBit of a NaN" f1 "F32.signBit x" (operand F32 "7fc00001") Bool
      (truth false);
    written "F32.signBit of a negative NaN" f1 "F32.signBit x" (operand F32 "ffc00001")
      Bool (truth true);
    written "Real.compareReal of a NaN and 1" r2 (order "Real")
      (real_pair "7ff8000000000000" "3ff0000000000000") int_ty (int 3);
    written "Real.compareReal of the zeros" r2 (order "Real")
      (real_pair "8000000000000000" "0000000000000000") int_ty (int 1);
    written "Real.compareReal of 1 and 2" r2 (order "Real")
      (real_pair "3ff0000000000000" "4000000000000000") int_ty (int 0);
    written "F32.compareReal of 2 and 1" f2 (order "F32")
      (f32_pair "40000000" "3f800000") int_ty (int 2);
    written "F32.compareReal of 1 and a NaN" f2 (order "F32")
      (f32_pair "3f800000" "ffc00001") int_ty (int 3);
    written "Real.min of a NaN and 1" r2 "Real.min (a, b)"
      (real_pair "7ff0000000000abc" "3ff0000000000000") real_ty
      (real "3ff0000000000000");
    written "Real.max of 1 and a NaN" r2 "Real.max (a, b)"
      (real_pair "3ff0000000000000" "7ff0000000000abc") real_ty
      (real "3ff0000000000000");
    written "Real.max of two NaNs, the first moved whole" r2 "Real.max (a, b)"
      (real_pair "7ff0000000000abc" "fff8000000000001") real_ty
      (real "7ff0000000000abc");
    written "Real.max of the zeros" r2 "Real.max (a, b)"
      (real_pair "8000000000000000" "0000000000000000") real_ty
      (real "8000000000000000");
    written "Real.min of the zeros" r2 "Real.min (a, b)"
      (real_pair "0000000000000000" "8000000000000000") real_ty
      (real "0000000000000000");
    written "F32.min of 1 and a NaN" f2 "F32.min (a, b)" (f32_pair "3f800000" "7f800001")
      f32_ty (f32 "3f800000");
    written "F32.max of 2 and 1" f2 "F32.max (a, b)" (f32_pair "40000000" "3f800000")
      f32_ty (f32 "40000000");
    written "F32.min of two NaNs, the first moved whole" f2 "F32.min (a, b)"
      (f32_pair "ff800001" "7fc00000") f32_ty (f32 "ff800001");
    written "Real.toLarge of a signaling NaN" r1 "Real.toLarge x"
      (operand F64 "7ff0000000000001") real_ty (real "7ff0000000000001");
    written "real 3" "(n : int)" "real n" "3" real_ty (real "4008000000000000");
    written "floor ~0.5" r1 "floor x" (operand F64 "bfe0000000000000") int_ty (int (-1));
    written "ceil 0.25" r1 "ceil x" (operand F64 "3fd0000000000000") int_ty (int 1);
    written "trunc ~1.75" r1 "trunc x" (operand F64 "bffc000000000000") int_ty (int (-1));
    written "round 2.5" r1 "round x" (operand F64 "4004000000000000") int_ty (int 2) ]

(* The members whose Basis code calls the top-level [not], which is a
   function value ([val not = Bool.not]) that the build refuses until
   closures are compiled (plan M5.4; tracker basis_not_function_value). *)
let reaches_not vector =
  match String.index_opt vector.body '.' with
  | None -> false
  | Some dot -> (
      match String.index_from_opt vector.body dot ' ' with
      | None -> false
      | Some space ->
          List.mem
            (String.sub vector.body (dot + 1) (space - dot - 1))
            [ "!="; "isNan"; "min"; "max" ])

let awaiting_function_values, basis_members =
  List.partition reaches_not basis_members

(* Programs *)

type program = {
  program_name : string;
  names : string list;
  ty : Program_gen.ty;
  text : string;
  expected : result list;
}

let rec words : Program_gen.ty -> int = function
  | Integer (I64 | U64) | Float F64 -> 2
  | Integer (I8 | I16 | I32 | U8 | U16 | U32) | Float F32 | Bool -> 1
  | Tuple tys -> List.fold_left (fun sum ty -> sum + words ty) 0 tys
  | Data _ -> failwith "Float_programs: a datatype result"


let result_of vector =
  match vector.outcome with
  | Gives result -> result
  | Overflows -> invalid_arg ("Float_programs: " ^ vector.name ^ " overflows")

let step vector = Printf.sprintf "%s = %s" vector.parameters vector.body

let program_of = function
  | [] -> invalid_arg "Float_programs.program_of"
  | first :: _ as vectors ->
      let steps = List.sort_uniq String.compare (List.map step vectors) in
      let step_name vector =
        let rec index i = function
          | s :: rest -> if s = step vector then i else index (i + 1) rest
          | [] -> assert false
        in
        Printf.sprintf "step%d" (index 0 steps)
      in
      let apply vector = step_name vector ^ " (" ^ vector.argument ^ ")" in
      let functions =
        List.mapi (fun i s -> Printf.sprintf "fun step%d %s\n" i s) steps
      in
      let values =
        List.mapi (fun i vector -> Printf.sprintf "val v%d = %s\n" i (apply vector)) vectors
      in
      let returned =
        List.mapi (fun i vector -> Printf.sprintf "v%d, %s" i (apply vector)) vectors
      in
      let program_name =
        match vectors with
        | [ _ ] -> first.name
        | _ -> Printf.sprintf "%s and %d more" first.name (List.length vectors - 1)
      in
      { program_name;
        names = List.map (fun v -> v.name) vectors;
        ty = Tuple (List.concat_map (fun v -> [ v.result_ty; v.result_ty ]) vectors);
        text =
          String.concat "" functions ^ String.concat "" values ^ "fun main () =\n  ("
          ^ String.concat ",\n   " returned ^ ")\n";
        expected = List.concat_map (fun v -> [ result_of v; result_of v ]) vectors }

let programs vectors =
  let giving = List.filter (fun v -> v.outcome <> Overflows) vectors in
  let fits group vector =
    match group with
    | [] -> true
    | first :: _ ->
        first.result_ty = vector.result_ty
        && 2 * words vector.result_ty * (List.length group + 1) <= Call_limits.max_result_words
  in
  let groups, last =
    List.fold_left
      (fun (groups, group) vector ->
        if fits group vector then (groups, group @ [ vector ])
        else (group :: groups, [ vector ]))
      ([], []) giving
  in
  List.rev (if last = [] then groups else last :: groups) |> List.map program_of

let faulting vector =
  let declared = Printf.sprintf "fun step %s\n" (step vector) in
  let applied = "step (" ^ vector.argument ^ ")" in
  ( declared ^ "fun main () = " ^ applied ^ "\n",
    declared ^ "val v = " ^ applied ^ "\nfun main () = 0\n" )
