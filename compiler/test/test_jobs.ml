(* Jobs: a worker's report is read whole or not at all, so that no share of
   a check is lost unseen. *)

let finished ?(ending = Spawn.Exited 0) ?(truncated = false) output =
  Ok { Spawn.ending; output; truncated }

let tallies = [ ("agreed value", 3); ("a \"quoted\"\nkey", 0) ]

let whole = "first\ntally of no count\n" ^ Jobs.closing ~name:"floats" tallies

let test_whole () =
  match Jobs.read ~name:"floats" (finished whole) with
  | Error (why, _) -> Alcotest.fail why
  | Ok report ->
      Alcotest.(check string) "its text" "first\ntally of no count\n" report.text;
      Alcotest.(check (list (pair string int))) "its counts" tallies report.tallies;
      Alcotest.(check (list (pair string int))) "counts add up"
        [ ("a \"quoted\"\nkey", 0); ("agreed value", 6) ]
        (Jobs.sum [ report; report ])

let test_refused () =
  let refused what want finished =
    match Jobs.read ~name:"floats" finished with
    | Ok _ -> Alcotest.failf "%s was taken for a report" what
    | Error (why, _) -> Alcotest.(check string) what want why
  in
  let short = "ended before its report did" in
  refused "no output" short (finished "");
  refused "a report cut off" short (finished (String.sub whole 0 (String.length whole - 1)));
  refused "another job's report" short (finished (Jobs.closing ~name:"others" tallies));
  refused "text that ends within a line" short
    (finished ("no newline" ^ Jobs.closing ~name:"floats" tallies));
  refused "text after the end" short (finished (whole ^ "more\n"));
  refused "a failed worker" "exited 1" (finished ~ending:(Exited 1) whole);
  refused "a killed worker" "ended by signal -7" (finished ~ending:(Signaled (-7)) whole);
  refused "a worker that hangs" "ran past its deadline" (finished ~ending:Timed_out whole);
  refused "too much output" "wrote too much" (finished ~truncated:true whole);
  refused "no worker" "cannot start: why" (Error "why")

let test_order () =
  Alcotest.(check (list int)) "the inputs' order" [ 5; 4; 3; 2; 1 ]
    (Jobs.map_at_once ~at_once:3
       (fun i -> Thread.delay (0.002 *. float_of_int i); i)
       [ 5; 4; 3; 2; 1 ]);
  Alcotest.(check (list int)) "workers by cores" [ 1; 1; 2; 8; 8 ]
    (List.map (fun cores -> Jobs.default_workers ~cores) [ 1; 4; 8; 32; 128 ])

let () =
  Alcotest.run "jobs"
    [ ( "reports",
        [ Alcotest.test_case "a whole report is read" `Quick test_whole;
          Alcotest.test_case "a report that is not whole is refused" `Quick test_refused;
          Alcotest.test_case "results keep their order" `Quick test_order ] ) ]
