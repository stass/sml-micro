(* Evaluate: the value of one program's [main], by the reference evaluator.

     evaluate.exe PROGRAM.sml

   Prints [main ()] as SML writes it (~1 for -1) and exits 0; exits 1 with
   the reasons on standard error when the program cannot be read, is refused
   or stops.
   The benchmark check (bench/check.rb) compares the value with the compiled
   program's and the C version's.  The evaluator's step bound guards a
   build, so it is lifted here: the caller sets a deadline. *)

let fail message =
  prerr_endline message;
  exit 1

let checked ~describe = function
  | Ok value -> value
  | Error error -> fail (describe error)

let main_of environment =
  match Env.find environment "main" with
  | Some (Value { var; scheme = _ }) -> var
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
      fail "no value main"

let () =
  let path =
    match Array.to_list Sys.argv with
    | [ _; path ] -> path
    | _ -> fail "usage: evaluate.exe PROGRAM.sml"
  in
  let text =
    match In_channel.with_open_bin path In_channel.input_all with
    | exception Sys_error _ -> fail "cannot read the program"
    | text -> text
  in
  let basis = Basis.declarations () in
  let program = checked ~describe:Parse.describe (Parse.program ~path text) in
  let closed =
    checked ~describe:Type_error.describe (Infer.program ~basis program)
  in
  let describe_all errors =
    String.concat "\n" (List.map Match_check.describe errors)
  in
  let closed =
    Match_check.closed_program
      (checked ~describe:describe_all (Match_check.closed closed))
  in
  let outcome =
    Eval.program ~step_bound:max_int
      ~entry:(main_of closed.environment)
      closed.typed
  in
  match (outcome.stopped, outcome.entry) with
  | None, Some (Ok value) -> print_endline (Value_text.describe value)
  | Some stopped, _ | None, Some (Error stopped) ->
      fail (Eval.describe_stop stopped)
  | None, None -> fail "the evaluator did not apply main"
