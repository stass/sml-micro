(* The layout dump: each program of a directory is compiled with the Basis
   to the core program, and the layouts of its datatype instances and the
   shapes of every object type it names (Leaf_uses) are written as
   spec/layout's facts, NAME.declarations.dl and NAME.results.dl in the
   output directory, for check.rb to compare with what the specification
   derives from the declarations.

     dump.exe OUTPUT DIRECTORY

   reads every PROGRAM.sml in DIRECTORY, in name order.  A program that
   does not compile stops the run with its diagnostic. *)

let fail path message =
  prerr_endline (path ^ ": " ^ message);
  exit 1

let layout_of path =
  let text = In_channel.with_open_bin path In_channel.input_all in
  let ( let* ) = Result.bind in
  let result =
    let* parsed =
      Result.map_error Parse.describe (Parse.program ~path text)
    in
    let* closed =
      Result.map_error Type_error.describe (Basis_fixture.closed parsed)
    in
    let* checked =
      Result.map_error
        (fun errors -> String.concat "\n" (List.map Match_check.describe errors))
        (Match_check.closed closed)
    in
    let* written =
      Result.map_error Eval.describe_stop (Write_back.program checked)
    in
    let* mono =
      Result.map_error Mono.describe_error
        (Mono.program (Core_name.supply ()) written
           [ { qualifiers = []; name = "main" } ])
    in
    let* core = Result.map_error Lower.describe_error (Lower.program mono) in
    let layout = Mono.layout mono in
    Result.map
      (fun shapes -> (layout, shapes))
      (Result.map_error
         (fun (cell : Layout.too_large_cell) ->
           Printf.sprintf "a ref of %d payload words" cell.words)
         (Layout.shapes layout core))
  in
  match result with
  | Ok laid_out -> laid_out
  | Error message -> fail path message

let write path text =
  Out_channel.with_open_bin path (fun channel ->
      Out_channel.output_string channel text)

let () =
  match Array.to_list Sys.argv with
  | [ _; output; directory ] ->
      let programs =
        Sys.readdir directory |> Array.to_list
        |> List.filter (fun file -> Filename.check_suffix file ".sml")
        |> List.sort String.compare
        |> List.map (Filename.concat directory)
      in
      List.iter
        (fun path ->
          let layout, shapes = layout_of path in
          let name =
            Filename.concat output
              (Filename.remove_extension (Filename.basename path))
          in
          write (name ^ ".declarations.dl") (Layout_facts.declarations layout shapes);
          write (name ^ ".results.dl") (Layout_facts.results layout shapes))
        programs
  | _ -> fail "dump" "usage: dump.exe OUTPUT DIRECTORY"
