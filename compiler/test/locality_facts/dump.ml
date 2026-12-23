(* The locality dump: each program of a directory is compiled with the
   Basis to the validated core program, and Locality_facts prints it as
   spec/locality's facts, for check.rb to run the specification over.

     dump.exe OUTPUT DIRECTORY...

   reads every PROGRAM.sml of each DIRECTORY, in name order, entered at its
   `main`.  For the program NAME of a directory DIR it writes
   OUTPUT/DIR.NAME.facts.dl and the findings of Locality_check on those
   rows, one per line, to OUTPUT/DIR.NAME.findings; when the front end refuses the program (parse,
   typing, match check), the first line of the diagnostic to
   OUTPUT/DIR.NAME.skipped; when a later stage stops it, which for a program
   the front end accepted is a compiler defect or a missing entry, the first
   line to OUTPUT/DIR.NAME.failed.  check.rb decides which skips are
   allowed and reports them.  OUTPUT/labels lists the labels of the rules
   Locality_check reports. *)

let write path text =
  Out_channel.with_open_bin path (fun channel ->
      Out_channel.output_string channel text)

let first_line message = List.hd (String.split_on_char '\n' message)

(* The rows of the facts of the core program of [text], or the diagnostic of the
   stage that stopped it: tagged [`Refused] by the front end, or by lowering
   for an operation not offered yet, and [`Failed] by a later stage. *)
let facts ~path text =
  let ( let* ) = Result.bind in
  let* parsed =
    Result.map_error (fun e -> (`Refused, Parse.describe e)) (Parse.program ~path text)
  in
  let* closed =
    Result.map_error
      (fun e -> (`Refused, Type_error.describe e))
      (Basis_fixture.closed parsed)
  in
  let* checked =
    Result.map_error
      (fun errors ->
        (`Refused, String.concat "\n" (List.map Match_check.describe errors)))
      (Match_check.closed closed)
  in
  let later describe = Result.map_error (fun e -> (`Failed, describe e)) in
  let* written =
    later Eval.describe_stop (Write_back.program checked)
  in
  let* mono =
    later Mono.describe_error
      (Mono.program (fst (Core_name.program_names ())) written
         [ { qualifiers = []; name = "main" } ])
  in
  let* core =
    Result.map_error
      (fun (error : Lower.error) ->
        let tag =
          match error.reason with
          | Messages _ -> `Refused
          | Constant_too_large | Ref_pattern | Function_constant
          | Placement_without_object _ ->
              `Failed
        in
        (tag, Lower.describe_error error))
      (Lower.program (snd (Core_name.program_names ())) (Combinator_expansion.of_checked checked) mono)
  in
  match Core_check.check core with
  | Ok validated -> Ok (Locality_facts.rows (Mono.layout mono) validated)
  | Error failure ->
      Error (`Failed, "Core_check: " ^ Core_check.invariant_name failure.invariant)

(* The findings of Locality_check, one [text] per line. *)
let findings rows =
  (Locality_check.check rows).findings
  |> List.map (fun finding -> Locality_check.text finding ^ "\n")
  |> String.concat ""

let dump output directory =
  Sys.readdir directory |> Array.to_list
  |> List.filter (fun file -> Filename.check_suffix file ".sml")
  |> List.sort String.compare
  |> List.iter (fun file ->
         let path = Filename.concat directory file in
         let text = In_channel.with_open_bin path In_channel.input_all in
         let target =
           Filename.concat output
             (Filename.basename directory ^ "."
             ^ Filename.chop_suffix file ".sml")
         in
         match facts ~path:file text with
         | Ok rows ->
             write (target ^ ".facts.dl") (Locality_facts.text rows);
             write (target ^ ".findings") (findings rows)
         | Error (`Refused, message) ->
             write (target ^ ".skipped") (first_line message ^ "\n")
         | Error (`Failed, message) ->
             write (target ^ ".failed") (first_line message ^ "\n"))

let () =
  match Array.to_list Sys.argv with
  | _ :: output :: (_ :: _ as directories) ->
      write (Filename.concat output "labels")
        (String.concat "" (List.map (fun label -> label ^ "\n") Locality_check.labels));
      List.iter (dump output) directories
  | _ ->
      prerr_endline "usage: dump.exe OUTPUT DIRECTORY...";
      exit 2
