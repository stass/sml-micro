(* Test_writer: builds into a writer on the evaluator, each run of
   Writer_programs with the answer and the bytes stated there. *)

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

let runs_of ({ name; text; runs; capacities = _ } : Writer_programs.program) () =
  let closed = closed_of ~name text in
  let entry = entry_of ~name closed in
  List.iter
    (fun ({ capacity; answer; contents } : Writer_programs.run) ->
      let writer = Writer.make ~capacity in
      let outcome = Eval.program ~entry ~argument:(Writer writer) closed.typed in
      let said what = Printf.sprintf "%s in %d bytes: %s" name capacity what in
      Alcotest.(check string)
        (said "answer") (answer_text answer)
        (answer_text (answer_of ~name outcome));
      Alcotest.(check string)
        (said "bytes") (String.escaped contents)
        (String.escaped (Writer.contents writer)))
    runs

let () =
  Alcotest.run "writer"
    [ ( "appends",
        List.map
          (fun (program : Writer_programs.program) ->
            Alcotest.test_case program.name `Quick (runs_of program))
          Writer_programs.programs ) ]
