(* Tests of Cli, the answer smlmc gives an argument list.

   Files are a list of (path, contents) that a fake [read] serves, so no
   test touches the file system.  A stub names the plan item that provides
   it and fails.  asm answers with the file to write, dis with the text to
   print, and each refuses an unreadable, oversized or malformed input
   with status 1 and a message that quotes nothing from it.  As a property
   over random argument lists, the answer to an unknown command does not
   depend on its words and reads no file.  The property's random state has
   a fixed seed.  The executable's output and exit statuses are pinned by
   the cram test smlmc.t. *)

let command_names = [ "build"; "asm"; "dis"; "plan" ]

(* Reads from [files] as the executable reads the file system, and records
   the limit of the last read. *)
let reader files =
  let last_limit = ref None in
  let read ~path ~limit : Cli.input =
    last_limit := Some limit;
    match List.assoc_opt path files with
    | None -> Unreadable "No such file or directory"
    | Some contents when String.length contents > limit -> Too_large
    | Some contents -> Contents contents
  in
  (read, last_limit)

let run files args = Cli.run ~read:(fst (reader files)) args

let check_outcome ~status ~stdout ~stderr (outcome : Cli.outcome) =
  Alcotest.(check int) "exit status" status outcome.status;
  Alcotest.(check string) "standard output" stdout outcome.stdout;
  Alcotest.(check string) "standard error" stderr outcome.stderr

let check_no_write (outcome : Cli.outcome) =
  Alcotest.(check bool) "no file written" true (Option.is_none outcome.write)

let stub_names_its_item () =
  let outcome = run [] [ "build"; "app.toml" ] in
  check_outcome
    ~status:2
    ~stdout:""
    ~stderr:"smlmc build: not implemented yet: provided by plan item M4.6\n"
    outcome

(* LI r0,3 and HALT r0: units 0100 0003 0700, little-endian. *)
let small_text = "LI r0,3\nHALT r0\n"

let small_code = "\x00\x01\x03\x00\x00\x07"

let asm_writes_the_code () =
  let read, last_limit = reader [ ("p.s", small_text) ] in
  let outcome = Cli.run ~read [ "asm"; "p.s"; "p.bin" ] in
  check_outcome ~status:0 ~stdout:"" ~stderr:"" outcome;
  Alcotest.(check (option int))
    "read limit"
    (Some Asm.max_source_bytes)
    !last_limit;
  match outcome.write with
  | None -> Alcotest.fail "no file to write"
  | Some file ->
    Alcotest.(check string) "path" "p.bin" file.path;
    Alcotest.(check string) "code" small_code file.contents

let asm_refuses_bad_text () =
  let outcome = run [ ("p.s", "LI r0,3\nFROB r1\n") ] [ "asm"; "p.s"; "o" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:
      "smlmc asm: line 2, column 1: expected a mnemonic of the instruction \
       table\n"
    outcome;
  check_no_write outcome

let asm_refuses_unreadable_source () =
  let outcome = run [] [ "asm"; "missing.s"; "o" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:"smlmc asm: cannot read the source: No such file or directory\n"
    outcome;
  check_no_write outcome

let asm_refuses_a_source_too_large () =
  let read ~path:_ ~limit:_ : Cli.input = Too_large in
  let outcome = Cli.run ~read [ "asm"; "big.s"; "o" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:
      (Printf.sprintf
         "smlmc asm: the source is larger than %d bytes\n"
         Asm.max_source_bytes)
    outcome;
  check_no_write outcome

let dis_prints_the_text () =
  let read, last_limit = reader [ ("p.bin", small_code) ] in
  let outcome = Cli.run ~read [ "dis"; "p.bin" ] in
  check_outcome ~status:0 ~stdout:small_text ~stderr:"" outcome;
  check_no_write outcome;
  Alcotest.(check (option int))
    "read limit"
    (Some Code_units.max_bytes)
    !last_limit

let dis_refuses_bad_code () =
  let outcome = run [ ("p.bin", "\x00\xFF\x00\x07") ] [ "dis"; "p.bin" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:"smlmc dis: redundant_prefix at PC 0\n"
    outcome

let dis_refuses_code_too_large () =
  let read ~path:_ ~limit:_ : Cli.input = Too_large in
  let outcome = Cli.run ~read [ "dis"; "big.bin" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:("smlmc dis: " ^ Dis.describe Code_section_size ^ "\n")
    outcome

let wrong_argument_counts_get_usage () =
  let usage_of args expected =
    check_outcome ~status:2 ~stdout:"" ~stderr:expected (run [] args)
  in
  usage_of [ "asm"; "p.s" ] "usage: smlmc asm SOURCE CODE\n";
  usage_of [ "asm"; "p.s"; "o"; "x" ] "usage: smlmc asm SOURCE CODE\n";
  usage_of [ "dis" ] "usage: smlmc dis CODE\n";
  usage_of [ "dis"; "a"; "b" ] "usage: smlmc dis CODE\n"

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
      let read, last_limit = reader [] in
      let answer = Cli.run ~read (word :: rest) in
      let reference = run [] [ "" ] in
      Int.equal answer.status reference.status
      && String.equal answer.stderr reference.stderr
      && Option.is_none !last_limit)

let () =
  Alcotest.run
    "smlmc"
    [ ( "cli",
        [ Alcotest.test_case "stub names its item" `Quick stub_names_its_item;
          Alcotest.test_case "asm writes the code" `Quick asm_writes_the_code;
          Alcotest.test_case "asm refuses bad text" `Quick asm_refuses_bad_text;
          Alcotest.test_case
            "asm refuses an unreadable source"
            `Quick
            asm_refuses_unreadable_source;
          Alcotest.test_case
            "asm refuses a source too large"
            `Quick
            asm_refuses_a_source_too_large;
          Alcotest.test_case "dis prints the text" `Quick dis_prints_the_text;
          Alcotest.test_case "dis refuses bad code" `Quick dis_refuses_bad_code;
          Alcotest.test_case
            "dis refuses code too large"
            `Quick
            dis_refuses_code_too_large;
          Alcotest.test_case
            "wrong argument counts get the usage"
            `Quick
            wrong_argument_counts_get_usage;
          QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 3 |])
            unknown_answer_ignores_words ] ) ]
