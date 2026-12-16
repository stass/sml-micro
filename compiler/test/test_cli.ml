(* Tests of Cli, the answer smlmc gives an argument list.

   A stub names the plan item that provides it and fails.  As a property
   over random argument lists, the answer to an unknown command does not
   depend on its words, so no part of an argument reaches standard error.
   The property's random state has a fixed seed.  The executable's output
   and exit statuses are pinned by the cram test smlmc.t. *)

let command_names = [ "build"; "asm"; "dis"; "plan" ]

let stub_names_its_item () =
  let outcome = Cli.run [ "asm"; "program.s" ] in
  Alcotest.(check int) "exit status" 2 outcome.status;
  Alcotest.(check string)
    "standard error"
    "smlmc asm: not implemented yet: provided by plan item M1.3\n"
    outcome.stderr

let unknown_command_lists =
  QCheck2.Gen.(pair string_small (list_small string_small))

let unknown_answer_ignores_words =
  QCheck2.Test.make
    ~name:"the answer to an unknown command ignores its words"
    ~count:1000
    ~print:QCheck2.Print.(pair string (list string))
    unknown_command_lists
    (fun (word, rest) ->
      QCheck2.assume
        (not (List.exists (String.equal word) command_names));
      let answer = Cli.run (word :: rest) in
      let reference = Cli.run [ "" ] in
      Int.equal answer.status reference.status
      && String.equal answer.stderr reference.stderr)

let () =
  Alcotest.run
    "smlmc"
    [ ( "cli",
        [ Alcotest.test_case "stub names its item" `Quick stub_names_its_item;
          QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 3 |])
            unknown_answer_ignores_words ] ) ]
