(* The layout dump: each program of a directory is compiled with the Basis
   to the core program, and the layouts of its datatype instances and the
   shapes of every object type it names (Leaf_uses) are written as
   spec/layout's facts, NAME.declarations.dl and NAME.results.dl in the
   output directory, for check.rb to compare with what the specification
   derives from the declarations.

     dump.exe OUTPUT DIRECTORY

   reads every PROGRAM.sml in DIRECTORY, in name order.  A program that
   does not compile stops the run with its diagnostic. *)

let write path text =
  Out_channel.with_open_bin path (fun channel ->
      Out_channel.output_string channel text)

let () =
  match Array.to_list Sys.argv with
  | [ _; output; directory ] ->
      let programs = Program_shapes.programs directory in
      List.iter
        (fun path ->
          let layout, shapes, checked = Program_shapes.of_file path in
          let name =
            Filename.concat output
              (Filename.remove_extension (Filename.basename path))
          in
          write
            (name ^ ".declarations.dl")
            (Layout_facts.declarations layout shapes checked);
          write (name ^ ".results.dl") (Layout_facts.results layout shapes))
        programs
  | _ -> Program_shapes.fail "dump" "usage: dump.exe OUTPUT DIRECTORY"
