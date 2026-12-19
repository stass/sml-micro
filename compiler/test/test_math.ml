(* Tests of the Basis's Math and F32.Math against the reference values of
   float_reference/math.txt (Math_vectors): every vector of one type, run
   by the reference evaluator as one program of top-level values, each
   result accepted when it lies within the vector's bound. *)

let vectors_file = "float_reference/math.txt"

let check_vectors (format : Math_vectors.format) () =
  match
    let vectors =
      Math_vectors.vectors format (In_channel.with_open_bin vectors_file In_channel.input_all)
    in
    (vectors, Math_vectors.evaluate format vectors)
  with
  | exception Failure why -> Alcotest.fail why
  | vectors, results ->
      let failures =
        List.filter_map
          (fun ((vector : Math_vectors.vector), got) ->
            if Math_vectors.accepted format vector got then None
            else Some (Printf.sprintf "%s: got %Lx" vector.line got))
          (List.combine vectors results)
      in
      Alcotest.(check (list string)) "results outside the bound" [] failures;
      Alcotest.(check bool) "every function has vectors" true (List.length vectors > 400)

let () =
  Alcotest.run "math"
    [ ( "Math",
        [ Alcotest.test_case "real vectors by the evaluator" `Quick
            (check_vectors Math_vectors.real);
          Alcotest.test_case "f32 vectors by the evaluator" `Quick
            (check_vectors Math_vectors.f32) ] ) ]
