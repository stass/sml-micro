(* Program_shapes: each program of a test directory compiled with the
   Basis to the core program, as the layout dump and the shape images
   read it: through lowering, without the stages after it. *)

let fail path message =
  prerr_endline (path ^ ": " ^ message);
  exit 1

(* The program validated, as the driver has it before laying out shapes. *)
let validated core =
  match Core_check.check core with
  | Ok checked -> checked
  | Error failure -> failwith ("Core_check: " ^ failure.what)

let of_file path =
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
        (Mono.program (fst (Core_name.program_names ())) written
           [ { qualifiers = []; name = "main" } ])
    in
    let* core = Result.map_error Lower.describe_error (Lower.program (snd (Core_name.program_names ()))
          (Combinator_expansion.of_checked checked)
          mono) in
    let layout = Mono.layout mono in
    let checked = validated core in
    Result.map
      (fun shapes -> (layout, shapes, checked))
      (Result.map_error Layout.describe_too_large_object
         (Layout.shapes layout ~messages:[] checked))
  in
  match result with
  | Ok laid_out -> laid_out
  | Error message -> fail path message

let programs directory =
  Sys.readdir directory |> Array.to_list
  |> List.filter (fun file -> Filename.check_suffix file ".sml")
  |> List.sort String.compare
  |> List.map (Filename.concat directory)
