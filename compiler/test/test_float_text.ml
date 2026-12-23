(* Tests of the texts of floats by the evaluator (Float_texts): the shortest
   digits of every vector of float_reference/shortest.txt and of the wider
   set its generator writes for the build, and every form at its edges. *)

(* What [text]'s main gives, as SMLMicro writes it. *)
let result_of text =
  let program =
    match Parse.program ~path:"float_text.sml" (text ^ "val result = main ()\n") with
    | Ok program -> program
    | Error error -> Alcotest.fail (Parse.describe error)
  in
  let typed =
    match Basis_fixture.infer program with
    | Ok typed -> typed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  let outcome = Eval.program ~step_bound:max_int typed in
  match (outcome.stopped, List.rev (Basis_fixture.program_bindings outcome.bindings)) with
  | Some stopped, _ -> Alcotest.fail (Eval.describe_stop stopped)
  | None, result :: _ -> Value_text.describe result.value
  | None, [] -> Alcotest.fail "the program binds nothing"

let shortest_digits ~least path () =
  let vectors = Float_texts.vectors (In_channel.with_open_bin path In_channel.input_all) in
  List.iter
    (fun chunk ->
      match int_of_string_opt (result_of (Float_texts.exact_program chunk)) with
      | Some i -> Alcotest.fail ("the digits differ: " ^ Float_texts.line (List.nth chunk i))
      | None -> ())
    (Float_texts.chunks 500 vectors);
  Alcotest.(check bool) "enough vectors" true (List.length vectors >= least)

let layout (name, text) =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check string) "no text differs" "~1" (result_of text))

let () =
  Alcotest.run "float text"
    [
      ( "shortest digits",
        [
          Alcotest.test_case "the reference vectors" `Quick
            (shortest_digits ~least:400 "float_reference/shortest.txt");
          Alcotest.test_case "powers of two and ten, their neighbors and random floats" `Quick
            (shortest_digits ~least:10000 "wide_shortest.txt");
        ] );
      ("forms", List.map layout Float_texts.layout_programs);
    ]
