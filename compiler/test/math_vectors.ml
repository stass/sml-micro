type format = {
  type_name : string;
  math : string;
  bits_structure : string;
  pattern_format : Float_pattern.format;
  sign : int64;
}

let real =
  { type_name = "real"; math = "Math"; bits_structure = "Real"; pattern_format = F64;
    sign = Int64.min_int }

let f32 =
  { type_name = "f32"; math = "F32.Math"; bits_structure = "F32"; pattern_format = F32;
    sign = 0x80000000L }

let from_bits format = format.bits_structure ^ ".fromBits 0wx"

type vector = {
  line : string;
  name : string;
  arguments : int64 list;
  low : int64;
  high : int64;
}

let known_type ty = ty = real.type_name || ty = f32.type_name

(* The vector of a line of FORMAT's type, or None for a line of the other
   type: FUNCTION TYPE ARG... RESULT LOW HIGH. *)
let vector_of format line =
  let fields = List.filter (fun field -> field <> "") (String.split_on_char ' ' line) in
  let bits hex = Int64.of_string ("0x" ^ hex) in
  let vector name arguments low high =
    Some { line; name; arguments = List.map bits arguments; low = bits low; high = bits high }
  in
  match fields with
  | [ name; ty; x; _; low; high ] when ty = format.type_name -> vector name [ x ] low high
  | [ name; ty; y; x; _; low; high ] when ty = format.type_name -> vector name [ y; x ] low high
  | ([ _; ty; _; _; _; _ ] | [ _; ty; _; _; _; _; _ ]) when known_type ty -> None
  | _ -> failwith (Printf.sprintf "math.txt: cannot read %S" line)

let vectors format text =
  String.split_on_char '\n' text
  |> List.filter (fun line -> line <> "" && line.[0] <> '#')
  |> List.filter_map (vector_of format)

let operand format bits = Printf.sprintf "%s%Lx" (from_bits format) bits

let call format vector =
  Printf.sprintf "%s.%s (%s)" format.math vector.name
    (String.concat ", " (List.map (operand format) vector.arguments))

let accepted format vector got =
  let sign_bit bits = Int64.logand bits format.sign <> 0L in
  let magnitude bits = Int64.logand bits (Int64.pred format.sign) in
  sign_bit got = sign_bit vector.low
  && sign_bit got = sign_bit vector.high
  && magnitude vector.low <= magnitude got
  && magnitude got <= magnitude vector.high

let evaluate format vectors =
  let text =
    String.concat "\n"
      (List.mapi (fun index vector -> Printf.sprintf "val v%d = %s" index (call format vector))
         vectors)
  in
  let program =
    match Parse.program ~path:"math.sml" text with
    | Ok program -> program
    | Error error -> failwith (Parse.describe error)
  in
  let typed =
    match Basis_fixture.infer program with
    | Ok typed -> typed
    | Error error -> failwith (Type_error.describe error)
  in
  let outcome = Eval.program typed in
  (match outcome.stopped with
  | None -> ()
  | Some stopped -> failwith (Eval.describe_stop stopped));
  let prefix = from_bits format in
  List.map
    (fun (binding : Eval.binding) ->
      let text = Value_text.describe binding.value in
      if String.starts_with ~prefix text then
        Int64.of_string
          ("0x" ^ String.sub text (String.length prefix) (String.length text - String.length prefix))
      else failwith (Printf.sprintf "a Math result is not of type %s: %s" format.type_name text))
    (Basis_fixture.program_bindings outcome.bindings)
