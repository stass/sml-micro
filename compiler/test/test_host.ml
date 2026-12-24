(* Tests of the host library: Spawn runs the stub program spawn_stub.exe
   (beside this test in the build) from an argument vector, never a shell
   (an argument with blanks, a semicolon and a dollar sign arrives as
   written), with standard input from the null device, standard output and
   standard error captured together, output past the bound dropped and
   reported, the exit status or signal, a run past its time killed, a
   program that closes its output and lingers killed at the deadline too,
   and a missing program reported as the system's reason.  Verifier.judge
   reads exactly the verifier's three answers and refuses everything
   else; Verifier.run, given the stub as the verifier, reads its refusal. *)

let stub = "./spawn_stub.exe"

(* The default time only ends a stub that hangs: a loaded host may take tens
   of seconds to start an executable it has not run before. *)
let run ?(output_limit = 4096) ?(seconds = 120.0) arguments =
  match
    Spawn.run ~program:stub ~arguments ~environment:[] ~output_limit ~seconds
  with
  | Ok finished -> finished
  | Error reason -> Alcotest.fail ("cannot run the stub: " ^ reason)

let ending_text (ending : Spawn.ending) =
  match ending with
  | Exited code -> Printf.sprintf "exited %d" code
  | Signaled signal -> Printf.sprintf "signal %d" signal
  | Timed_out -> "timed out"

let expect ~ending ~output ~truncated (finished : Spawn.finished) =
  Alcotest.(check string) "ending" (ending_text ending)
    (ending_text finished.ending);
  Alcotest.(check string) "output" output finished.output;
  Alcotest.(check bool) "truncated" truncated finished.truncated

let arguments_arrive_as_written () =
  let words = [ "a b; echo x"; "$HOME"; "*"; "" ] in
  expect ~ending:(Exited 0)
    ~output:(String.concat "" (List.map (fun word -> word ^ "\n") words))
    ~truncated:false
    (run ("arguments" :: words))

let standard_input_is_empty () =
  expect ~ending:(Exited 0) ~output:"0" ~truncated:false (run [ "stdin" ])

let both_streams_and_the_status () =
  expect ~ending:(Exited 7) ~output:"outerr" ~truncated:false (run [ "both" ])

let output_past_the_bound_is_dropped () =
  expect ~ending:(Exited 0) ~output:(String.make 100 'x') ~truncated:true
    (run ~output_limit:100 [ "flood" ])

let a_signal_is_reported () =
  expect ~ending:(Signaled Sys.sigkill) ~output:"" ~truncated:false
    (run [ "kill" ])

let a_long_run_is_killed () =
  expect ~ending:Timed_out ~output:"" ~truncated:false
    (run ~seconds:0.3 [ "sleep" ]);
  expect ~ending:Timed_out ~output:"" ~truncated:false
    (run ~seconds:0.3 [ "linger" ])

let a_missing_program_is_an_error () =
  match
    Spawn.run ~program:"./no-such-program" ~arguments:[] ~environment:[]
      ~output_limit:10
      ~seconds:1.0
  with
  | Ok _ -> Alcotest.fail "a missing program ran"
  | Error reason ->
      Alcotest.(check string) "reason" "No such file or directory" reason

let verdict_text (verdict : Verifier.verdict) =
  match verdict with
  | Admitted -> "admitted"
  | Refused refusal -> "refused " ^ refusal
  | No_verdict reason -> "none " ^ reason

let judged ?(truncated = false) ending output expected () =
  Alcotest.(check string) "verdict" expected
    (verdict_text (Verifier.judge { ending; output; truncated }))

let judgements =
  [ ("admitted", judged (Exited 0) "admitted\n" "admitted");
    ( "refused",
      judged (Exited 1) "refused: branch_target, function 0, pc 2\n"
        "refused branch_target, function 0, pc 2" );
    ( "no verdict",
      judged (Exited 2) "smlm-verify: cannot read\n"
        "none the verifier gave no verdict: smlm-verify: cannot read" );
    ( "admitted, misspelled",
      judged (Exited 0) "admitted"
        "none the verifier exited 0 without \"admitted\"" );
    ( "refused, two lines",
      judged (Exited 1) "refused: a\nrefused: b\n"
        "none the verifier's refusal is not one line" );
    ( "refused, a control byte",
      judged (Exited 1) "refused: a\027[2J\n"
        "none the verifier's refusal is not one line" );
    ( "refused, no rule",
      judged (Exited 1) "refused: \n"
        "none the verifier's refusal is not one line" );
    ( "no verdict, a control byte",
      judged (Exited 2) "\027]0;x\007\n"
        "none the verifier gave no verdict and no printable reason" );
    ( "another status",
      judged (Exited 5) "" "none the verifier exited with status 5" );
    ( "a signal",
      judged (Signaled Sys.sigsegv) ""
        (Printf.sprintf
           "none the verifier was ended by signal %d (OCaml's number)"
           Sys.sigsegv) );
    ( "timed out",
      judged Timed_out "" "none the verifier ran past 60 seconds and was killed"
    );
    ( "too much output",
      judged ~truncated:true (Exited 0) "admitted\n"
        "none the verifier wrote more than 4096 bytes" ) ]

let run_reads_the_refusal () =
  Alcotest.(check string) "verdict" "refused branch_target, function 0, pc 2"
    (verdict_text (Verifier.run ~verifier:stub ~kinds:None ~image:"i"))

let () =
  Alcotest.run "host"
    [ ( "spawn",
        [ Alcotest.test_case "arguments arrive as written" `Quick
            arguments_arrive_as_written;
          Alcotest.test_case "standard input is empty" `Quick
            standard_input_is_empty;
          Alcotest.test_case "both streams and the status" `Quick
            both_streams_and_the_status;
          Alcotest.test_case "output past the bound is dropped" `Quick
            output_past_the_bound_is_dropped;
          Alcotest.test_case "a signal is reported" `Quick a_signal_is_reported;
          Alcotest.test_case "a long run is killed" `Quick a_long_run_is_killed;
          Alcotest.test_case "a missing program is an error" `Quick
            a_missing_program_is_an_error ] );
      ( "verifier",
        Alcotest.test_case "run reads the refusal" `Quick run_reads_the_refusal
        :: List.map
             (fun (name, test) -> Alcotest.test_case name `Quick test)
             judgements ) ]
