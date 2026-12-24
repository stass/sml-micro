(* The builds of programs that tools/avoidable-work traces.

     traced_build.exe build SOURCE IMAGE

   writes the image that smlmc build writes, and to IMAGE.places a line for
   each instruction in the order of the PC: the PC, then its place in the
   source and the calls it was inlined at, innermost first, in words.

     traced_build.exe build-computing-again SOURCE IMAGE

   does the same with the pass off that reuses values the program has. *)

let fail what =
  prerr_endline ("traced_build: " ^ what);
  exit 2

let accepted = function
  | Ok built -> built
  | Error (Driver.Refused lines) -> fail (String.concat "\n" lines)
  | Error (Driver.Internal what) -> fail what

(* The PC of each instruction of [code] from [pc] on. *)
let rec starts code pc =
  if pc = String.length code then []
  else
    match Instruction.decode code ~pc with
    | Ok instruction -> pc :: starts code (pc + Instruction.length instruction)
    | Error _ -> fail (Printf.sprintf "no instruction at PC %d" pc)

let place built pc =
  Driver.stop built ~pc ~continuations:[] |> List.map Place.describe |> String.concat ", inlined at "

let build options source image =
  let text = In_channel.with_open_bin source In_channel.input_all in
  let built = accepted (Driver.program options ~path:(Filename.basename source) text) in
  let lines = List.map (fun pc -> Printf.sprintf "%d %s\n" pc (place built pc)) (starts (Driver.sections built).code_section 0) in
  let write path contents = Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel contents) in
  write (image ^ ".places") (String.concat "" lines);
  write image (accepted (Driver.image built))

let () =
  match Array.to_list Sys.argv with
  | [ _; "build"; source; image ] -> build Driver.chosen source image
  | [ _; "build-computing-again"; source; image ] ->
    build { Driver.chosen with repeats = Value_numbering.Compute_again } source image
  | _ -> fail "usage: traced_build.exe build|build-computing-again SOURCE IMAGE"
