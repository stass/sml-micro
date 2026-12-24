(* kind_samples DIRECTORY COUNT SEED: writes COUNT random declarations of kinds,
   DIRECTORY/N.toml, each one that Kind.read admits, for the check that compiles
   what smlmc kinds writes of each. *)

let admitted text = Result.is_ok (Kind.read ~path:"k.toml" text)

let () =
  let directory = Sys.argv.(1) in
  let count = int_of_string Sys.argv.(2) in
  let rand = Random.State.make [| int_of_string Sys.argv.(3) |] in
  let texts = QCheck2.Gen.(Kind_gen.structure_gen >>= Kind_gen.structure_text) in
  let rec sample () =
    let text = QCheck2.Gen.generate1 ~rand texts in
    if admitted text then text else sample ()
  in
  for number = 0 to count - 1 do
    Out_channel.with_open_bin
      (Filename.concat directory (string_of_int number ^ ".toml"))
      (fun channel -> Out_channel.output_string channel (sample ()))
  done
