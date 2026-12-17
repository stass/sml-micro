(* Spawn_stub: a program for the tests of Spawn and Verifier to run, and,
   copied beside smlmc as smlm-verify, for the cram test (smlmc.t).  What
   it does is named by its first argument:

     app F C      answers as a verifier that refuses: "refused:
                  branch_target, function 0, pc 2", status 1
     arguments    prints each further argument on a line of its own
     stdin        prints the count of bytes on its standard input
     both         writes "out" to standard output and "err" to standard
                  error, status 7
     flood        writes 1 MiB to standard output
     linger       closes its output, then sleeps 30 seconds
     sleep        sleeps 30 seconds
     kill         kills itself with SIGKILL *)

let flood () =
  let block = String.make 65536 'x' in
  for _ = 1 to 16 do
    print_string block
  done

let linger () =
  Unix.close Unix.stdout;
  Unix.close Unix.stderr;
  Unix.sleepf 30.0

let () =
  let request =
    match Array.to_list Sys.argv with [] -> [] | _program :: rest -> rest
  in
  match request with
  | [ "app"; _; _ ] ->
      print_string "refused: branch_target, function 0, pc 2\n";
      exit 1
  | "arguments" :: rest -> List.iter print_endline rest
  | [ "stdin" ] -> print_int (String.length (In_channel.input_all stdin))
  | [ "both" ] ->
      print_string "out";
      flush stdout;
      prerr_string "err";
      exit 7
  | [ "flood" ] -> flood ()
  | [ "linger" ] -> linger ()
  | [ "sleep" ] -> Unix.sleepf 30.0
  | [ "kill" ] -> Unix.kill (Unix.getpid ()) Sys.sigkill
  | _ ->
      prerr_string "spawn_stub: unknown request\n";
      exit 2
