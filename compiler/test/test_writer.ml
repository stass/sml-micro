(* Test_writer: builds into a writer on the evaluator, each run of
   Writer_programs with the answer and the bytes stated there; and the
   appends of the bit-syntax specification's writers, each with the outcome
   it states. *)

let entry_of ~name (closed : Infer.closed) =
  match Env.find closed.environment "main" with
  | Some (Value { var; scheme = _ }) -> var
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
      Alcotest.failf "%s: no value main" name

let closed_of ~name text =
  match Parse.program ~path:"writer.sml" text with
  | Error error -> Alcotest.failf "%s: %s" name (Parse.describe error)
  | Ok ast -> (
      match Basis_fixture.closed ast with
      | Error error -> Alcotest.failf "%s: %s" name (Type_error.describe error)
      | Ok closed -> closed)

let answer_of ~name (outcome : Eval.outcome) : Writer_programs.answer =
  match[@warning "-fragile-match"] (outcome.stopped, outcome.entry) with
  | None, Some (Ok (Integer value)) -> (
      match Exact.to_small_int value with
      | Some value -> Value value
      | None -> Alcotest.failf "%s: a wide answer" name)
  | None, Some (Error { stop = Fault fault; _ }) -> Fault fault
  | Some stopped, _ | None, Some (Error stopped) ->
      Alcotest.failf "%s: %s" name (Eval.describe_stop stopped)
  | None, (Some (Ok _) | None) -> Alcotest.failf "%s: no int" name

let answer_text : Writer_programs.answer -> string = function
  | Value value -> string_of_int value
  | Fault fault -> "fault " ^ (Isa.fault_info fault).name

let runs_of ({ name; text; runs } : Writer_programs.program) () =
  let closed = closed_of ~name text in
  let entry = entry_of ~name closed in
  List.iter
    (fun ({ capacity; answer; contents } : Writer_programs.run) ->
      let writer = Writer.make ~capacity in
      let outcome = Eval.program ~entry ~writer closed.typed in
      let said what = Printf.sprintf "%s in %d bytes: %s" name capacity what in
      Alcotest.(check string)
        (said "answer") (answer_text answer)
        (answer_text (answer_of ~name outcome));
      Alcotest.(check string)
        (said "bytes") (String.escaped contents)
        (String.escaped (Writer.contents writer)))
    runs

(* The appends of one writer, up to a truncation, which no program makes. *)
let rec replay ~id writer = function
  | "append" :: n :: outcome :: rest ->
      let bytes = int_of_string n in
      let gave =
        match Writer.room writer ~bytes with
        | Error Too_large -> "too_large"
        | Error Full -> "full"
        | Ok () ->
            Writer.append writer (Bit_string.of_bytes (String.make bytes 'x'));
            "ok"
      in
      Alcotest.(check string) (Printf.sprintf "%s: append %d" id bytes) outcome gave;
      1 + replay ~id writer rest
  | "truncate" :: _ | [] -> 0
  | other -> Alcotest.failf "%s: %s" id (String.concat " " other)

let spec_appends () =
  let replayed line =
    match String.split_on_char ' ' line with
    | id :: capacity :: actions ->
        replay ~id (Writer.make ~capacity:(int_of_string capacity)) actions
    | [] | [ _ ] -> Alcotest.failf "a line without a writer: %S" line
  in
  let lines =
    In_channel.with_open_text "bit_writers.txt" In_channel.input_lines
  in
  let appends = List.fold_left (fun sum line -> sum + replayed line) 0 lines in
  Alcotest.(check bool) "appends are read" true (appends > 0)

let () =
  Alcotest.run "writer"
    [ ( "appends",
        List.map
          (fun (program : Writer_programs.program) ->
            Alcotest.test_case program.name `Quick (runs_of program))
          Writer_programs.programs );
      ( "the specification",
        [ Alcotest.test_case "appends of its writers" `Quick spec_appends ] ) ]
