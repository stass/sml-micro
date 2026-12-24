(* Smlnj_inputs: the cases of level 1, generated
   from each paired binding's type.  Every argument of a type gets that
   type's samples: its edges first, then values a generator seeded from
   [seed] and the binding's name draws, so a run is the same on every
   host.  A function argument is a callback that records its arguments
   and answers from its type's samples by a hash of the argument, so the
   order and the arguments of callbacks are part of what is compared.
   Type variables stand at [i32].  Each case's printer is chosen from its
   result type, so every [i32] a case observes goes through Oracle.int
   and its 32-bit range check; every [i32]
   argument is written within that range. *)

let seed = 0x5eed14

(* The most cases a binding gets, and the most rows a tuple's samples
   hold. *)
let cap = 32
let tuple_cap = 64

type context = {
  rng : Random.State.t;
  inputs : Smlnj_oracle.inputs;
  constructors : (string * Types.t) list;
}

(* A type the generator has no samples or no printer for; caught in
   [cases], which names the binding. *)
exception Unsupported of string

let unsupported ty =
  raise (Unsupported (String.concat "" (Types.describe [ ty ])))

let i32 = Types.constructed (Builtin (Integer I32)) []

(* An integer as an SML literal. *)
let sml_int n = if n < 0 then "~" ^ string_of_int (-n) else string_of_int n
let sml_int64 n =
  if Int64.compare n 0L < 0 then
    "~" ^ String.sub (Int64.to_string n) 1 (String.length (Int64.to_string n) - 1)
  else Int64.to_string n

let i32_samples cx =
  match cx.inputs with
  | Smlnj_oracle.Small_ints ->
      (* An int that is a count the call allocates: the maximum would
         build a list of 2^31 elements. *)
      List.map sml_int [ 0; 1; -1; 2; 3; 5; -2; 1 + Random.State.int cx.rng 12 ]
  | Crossed_counts -> List.map sml_int [ -1; 0; 1; 2; 5; 20 ]
  | All | No_nan ->
      List.map sml_int
        [
          0; 1; -1; 2; 3; 5; -2147483648; 2147483647;
          Random.State.int cx.rng 0x3fffffff - 0x1fffffff;
          Int32.to_int (Random.State.bits32 cx.rng);
        ]

let i64_samples cx =
  List.map
    (fun n -> "(" ^ sml_int64 n ^ " : i64)")
    [ 0L; 1L; -1L; Int64.min_int; Int64.max_int; Random.State.bits64 cx.rng ]

(* Words of [bits] bits: the edges, the shift counts around 8, 32 and 64,
   and one drawn value. *)
let word_samples cx ~bits ~ty =
  let mask = if bits = 64 then -1L else Int64.pred (Int64.shift_left 1L bits) in
  List.map
    (fun w -> Printf.sprintf "(0wx%Lx : %s)" (Int64.logand w mask) ty)
    ([ 0L; 1L; 2L; 7L; 8L; 31L; 32L; 63L; 64L; Int64.shift_left 1L (bits - 1); -1L;
       Random.State.bits64 cx.rng ])
  |> List.sort_uniq compare

(* Reals by encoding: signed zeros, the smallest and largest subnormals,
   the smallest normal, the largest finite, infinities, NaNs with their
   payloads and signs, halves that round either way, the limits of i32
   and just past them, decimals whose texts round at a 5, carry into a new
   digit or change their notation, and two drawn patterns. *)
let real_patterns =
  [
    "0000000000000000"; "8000000000000000"; "3ff0000000000000"; "bff0000000000000";
    "3fe0000000000000"; "3ff8000000000000"; "4004000000000000"; "c004000000000000";
    "0000000000000001"; "800fffffffffffff"; "0010000000000000"; "7fefffffffffffff";
    "ffefffffffffffff"; "7ff0000000000000"; "fff0000000000000"; "41dfffffffc00000";
    "41dfffffffe00000"; "41e0000000000000"; "c1e0000000000000"; "c1e0000000100000";
    "3fb999999999999a"; "3f53a92a30553261"; "bf8475a31a4bdba1"; "3fd8000000000000";
    "3ff4000000000000"; "400c000000000000"; "4023000000000000"; "4058fd70a3d70a3d";
    "3fa999999999999a"; "3e7ad7f29abcaf48"; "444b1ae4d6e2ef50"; "423cbe991a148000";
    "3f50624dd2f1a9fd";
  ]

let nan_patterns =
  [ "7ff8000000000000"; "fff8000000000000"; "7ff0000000000001"; "7ff8000000000001" ]

let is_nan pattern =
  let bits = Int64.of_string ("0x" ^ pattern) in
  Float.is_nan (Int64.float_of_bits bits)

let real_samples cx =
  let drawn =
    List.init 2 (fun _ -> Printf.sprintf "%016Lx" (Random.State.bits64 cx.rng))
  in
  let patterns =
    match cx.inputs with
    | Smlnj_oracle.No_nan ->
        List.filter (fun p -> not (is_nan p)) (real_patterns @ drawn)
    | All | Small_ints | Crossed_counts -> real_patterns @ nan_patterns @ drawn
  in
  List.map (fun p -> "(Oracle.bits \"" ^ p ^ "\")") patterns

let char_samples =
  [ "#\"\\000\""; "#\"a\""; "#\"Z\""; "#\"5\""; "#\" \""; "#\"\\n\""; "#\"~\"";
    "#\"\\127\""; "#\"\\128\""; "#\"\\255\"" ]

(* Rows that take one sample from each column: every combination when
   there are at most [cap], else each sample of every column at least
   once and the rest drawn. *)
let combine ?(cap = cap) cx columns =
  let columns = List.map Array.of_list columns in
  let total =
    List.fold_left (fun n c -> min (cap + 1) (n * Array.length c)) 1 columns
  in
  if total <= cap then
    List.fold_right
      (fun column rows ->
        List.concat_map
          (fun x -> List.map (fun row -> x :: row) rows)
          (Array.to_list column))
      columns [ [] ]
  else
    let longest = List.fold_left (fun n c -> max n (Array.length c)) 0 columns in
    let at i = List.map (fun c -> c.(i mod Array.length c)) columns in
    let drawn () =
      List.map (fun c -> c.(Random.State.int cx.rng (Array.length c))) columns
    in
    List.init longest at @ List.init (max 0 (cap - longest)) (fun _ -> drawn ())

let pick cx samples = List.nth samples (Random.State.int cx.rng (List.length samples))

(* The qualified names of a datatype's constructors, each by the
   shortest path the Basis gives it, and the type of the argument of one that
   takes one. *)
let constructors_of cx ty datatype =
  List.map
    (fun (c : Types.declared_constructor) ->
      let last name =
        match List.rev (String.split_on_char '.' name) with
        | last :: _ -> last
        | [] -> name
      in
      let candidates =
        List.filter_map
          (fun (name, body) ->
            let argument, result =
              match Types.view body with
              | Function { domain; range } -> (Some domain, range)
              | Constructed _ | Variable _ | Tuple _ | Record _ -> (None, body)
            in
            match Types.view result with
            | Constructed { tycon; _ }
              when Types.same_tycon tycon (Datatype datatype)
                   && last name = c.constructor_name ->
                Some (name, argument)
            | Constructed _ | Variable _ | Function _ | Tuple _ | Record _ -> None)
          cx.constructors
      in
      match
        List.sort (fun (a, _) (b, _) -> compare (String.length a) (String.length b)) candidates
      with
      | constructor :: _ -> constructor
      | [] -> unsupported ty)
    (Types.constructors datatype)

let rec samples cx ty =
  match Types.view ty with
  | Variable _ -> samples cx i32
  | Tuple [] -> [ "()" ]
  | Tuple components ->
      List.map
        (fun row -> "(" ^ String.concat ", " row ^ ")")
        (combine ~cap:tuple_cap cx (List.map (samples cx) components))
  | Record fields ->
      List.map
        (fun row ->
          "{"
          ^ String.concat ", "
              (List.map2 (fun (f : Types.field) s -> f.label ^ " = " ^ s) fields row)
          ^ "}")
        (combine ~cap:tuple_cap cx
           (List.map (fun (f : Types.field) -> samples cx f.field_ty) fields))
  | Function { domain; range } -> callbacks cx domain range
  | Constructed { tycon = Datatype datatype; args = [] }
    when not (List.is_empty (Types.constructors datatype)) ->
      List.concat_map
        (fun (name, argument) ->
          match argument with
          | None -> [ name ]
          | Some domain ->
              List.map
                (fun s -> name ^ " (" ^ s ^ ")")
                (samples cx domain))
        (constructors_of cx ty datatype)
  (* A datatype with no constructors, such as [writer], has no value to
     sample. *)
  | Constructed { tycon = Datatype _ | Abstract _; _ } -> unsupported ty
  | Constructed { tycon = Builtin builtin; args } -> (
      match (builtin, args) with
      | Integer I32, _ -> i32_samples cx
      | Integer I64, _ -> i64_samples cx
      | Integer U8, _ -> word_samples cx ~bits:8 ~ty:"u8"
      | Integer U32, _ -> word_samples cx ~bits:32 ~ty:"u32"
      | Integer U64, _ -> word_samples cx ~bits:64 ~ty:"u64"
      | Float F64, _ -> real_samples cx
      | Bool, _ -> [ "true"; "false" ]
      | Char, _ -> char_samples
      | String, _ ->
          (* No byte from 128 to 191, which continues a character: a text is
             cut before one here with a fault, and in SML with none. *)
          [ "\"\""; "\"a\""; "\"Hello, world\""; "\"\\000\\255\""; "\"Hello, worle\"";
            "\"Hell\""; "\"Hell\\127\""; "\"Hell\\200\""; "\" ~42x\""; "\"2147483648\"";
            "\"0wxFg\""; "\"-0x1F\"" ]
      | List, [ element ] ->
          let s = samples cx element in
          let list n = "[" ^ String.concat ", " (List.init n (fun _ -> pick cx s)) ^ "]" in
          let first = List.hd s in
          [ "[]"; "[" ^ first ^ "]"; list 1; list 3; "[" ^ String.concat ", " [ first; pick cx s; first ] ^ "]"; list 6 ]
      | Option, [ element ] ->
          let s = samples cx element in
          let held = if cx.inputs = Crossed_counts then s else [ List.hd s; pick cx s ] in
          "NONE" :: List.map (fun s -> "SOME " ^ s) held
      | Ref, [ contents ] ->
          List.map
            (fun s -> "Oracle.ref' (" ^ printer cx contents ^ ") (ref (" ^ s ^ "))")
            (samples cx contents)
      | Array, [ element ] ->
          List.map
            (fun s ->
              "Oracle.array' (" ^ printer cx element ^ ") (NJ.Array.fromList " ^ s ^ ")")
            (samples cx (Initial.list element))
      | Vector, [ element ] ->
          List.map
            (fun s -> "NJ.Vector.fromList " ^ s)
            (samples cx (Initial.list element))
      | Bytes, _ ->
          List.map
            (fun s -> "NJ.Word8Vector.fromList " ^ s)
            (samples cx (Initial.list (Types.constructed (Builtin (Integer U8)) [])))
      | ( Integer (I8 | I16 | U16) | Float F32 | List | Option | Result | Ref
        | Array | Vector | Bits | Pid | Mailbox | Service | Reply_to
        | Device | Kind _ ), _ ->
          unsupported ty)

(* Three callbacks from [domain] to [range]: two that answer from
   [range]'s samples by different hashes, and one that may also raise
   Div, so a fault inside a callback is compared too. *)
and callbacks cx domain range =
  let show = printer cx domain in
  let choices = List.filteri (fun i _ -> i < 8) (samples cx range) in
  let callback key extra =
    Printf.sprintf "Oracle.cb \"%s\" (%s) [%s]"
      key show
      (String.concat ", "
         (List.map (fun c -> "(fn () => " ^ c ^ ")") choices @ extra))
  in
  [ callback "a" []; callback "b" []; callback "c" [ "(fn () => raise Div)" ] ]

and printer cx ty =
  match Types.view ty with
  | Variable _ -> "Oracle.int"
  | Tuple [] -> "Oracle.unit"
  | Tuple components ->
      let names = List.mapi (fun i _ -> Printf.sprintf "x%d" i) components in
      Printf.sprintf "fn (%s) => \"(\" ^ %s ^ \")\"" (String.concat ", " names)
        (String.concat " ^ \",\" ^ "
           (List.map2 (fun n c -> "(" ^ printer cx c ^ ") " ^ n) names components))
  | Constructed { tycon = Datatype datatype; args = [] } ->
      "fn x => case x of "
      ^ String.concat " | "
          (List.map
             (fun (name, argument) ->
               if Option.is_some argument then unsupported ty;
               name ^ " => \"" ^ name ^ "\"")
             (constructors_of cx ty datatype))
  | Constructed { tycon = Builtin builtin; args } -> (
      match (builtin, args) with
      | Integer I32, _ -> "Oracle.int"
      | Integer I64, _ -> "Oracle.i64"
      | Integer U8, _ -> "Oracle.word8"
      | Integer U32, _ -> "Oracle.word32"
      | Integer U64, _ -> "Oracle.word64"
      | Float F64, _ -> "Oracle.real"
      | Bool, _ -> "Oracle.bool"
      | Char, _ -> "Oracle.char"
      | String, _ -> "Oracle.string"
      | Bytes, _ -> "Oracle.bytes"
      | List, [ element ] -> "Oracle.list (" ^ printer cx element ^ ")"
      | Option, [ element ] -> "Oracle.option (" ^ printer cx element ^ ")"
      | Array, [ element ] -> "Oracle.array (" ^ printer cx element ^ ")"
      | Vector, [ element ] -> "Oracle.vector (" ^ printer cx element ^ ")"
      | ( Integer (I8 | I16 | U16) | Float F32 | List | Option | Result | Ref
        | Array | Vector | Bits | Pid | Mailbox | Service | Reply_to
        | Device | Kind _ ), _ ->
          unsupported ty)
  | Constructed { tycon = Datatype _ | Abstract _; _ } | Record _ | Function _ ->
      unsupported ty

(* A binding's curried arguments and its final result. *)
let rec curried ty =
  match Types.view ty with
  | Function { domain; range } ->
      let arguments, result = curried range in
      (domain :: arguments, result)
  | Variable _ | Constructed _ | Tuple _ | Record _ -> ([], ty)

let binding_cases (typed : Smlnj_oracle.typed) name inputs =
  let cx =
    {
      rng = Random.State.make [| seed; Hashtbl.hash name |];
      inputs;
      constructors = typed.constructors;
    }
  in
  match List.assoc_opt name typed.values with
  | None | Some None -> Error (name ^ ": no type of its own")
  | Some (Some ty) -> (
      try
        let arguments, result = curried ty in
        let show = printer cx result in
        let cap = if inputs = Smlnj_oracle.Crossed_counts then max_int - 1 else cap in
        let rows = combine ~cap cx (List.map (samples cx) arguments) in
        Ok
          (List.map
             (fun arguments -> { Smlnj_oracle.binding = name; printer = show; arguments })
             rows)
      with Unsupported what -> Error (name ^ ": no inputs or printer for " ^ what))

let cases basis entries =
  match Smlnj_oracle.typed_bindings basis with
  | Error reason -> Error [ "the Basis does not elaborate: " ^ reason ]
  | Ok typed ->
      let results =
        List.filter_map
          (fun (e : Smlnj_oracle.entry) ->
            match e.verdict with
            | Pair { inputs; _ } -> Some (binding_cases typed e.binding inputs)
            | Same _ | Excluded _ -> None)
          entries
      in
      let errors = List.filter_map (function Error e -> Some e | Ok _ -> None) results in
      if errors <> [] then Error errors
      else Ok (List.concat_map (function Ok c -> c | Error _ -> []) results)
